package local.linkdesk.android;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import org.json.JSONObject;

final class ProtocolChannel {
    interface Transport {void text(String value);void binary(byte[] value);void close();boolean congested();}
    interface Listener {void ready(ProtocolChannel channel);void message(ProtocolChannel channel,JSONObject message);void closed(ProtocolChannel channel);}
    final String kind;
    private final String pair;
    private final byte[] key;
    private final Transport transport;
    private final Listener listener;
    private WireCrypto crypto;
    volatile boolean authenticated=false;
    private boolean closing=false;
    ProtocolChannel(String kind,JSONObject config,Transport transport,Listener listener) throws Exception {
        this.kind=kind;this.pair=config.getString("id");this.key=WireCrypto.unb64(config.getString("key"));this.transport=transport;this.listener=listener;
    }
    synchronized void text(String value){
        try{
            if(value.length()>4096)throw new Exception();
            JSONObject hello=new JSONObject(value);
            if(!"hello".equals(hello.optString("type"))||!"mac".equals(hello.optString("role")))return;
            String mac=hello.getString("nonce");byte[] macBytes=WireCrypto.unb64(mac);
            if(macBytes.length!=32||!WireCrypto.equalProof(hello.getString("proof"),WireCrypto.macProof(key,pair,mac)))throw new Exception();
            byte[] phone=WireCrypto.random();String phoneText=WireCrypto.b64(phone);
            authenticated=false;crypto=new WireCrypto(key,pair,macBytes,phone,false);
            transport.text(new JSONObject().put("type","hello_reply").put("echo",mac).put("nonce",phoneText).put("proof",WireCrypto.phoneProof(key,pair,mac,phoneText)).toString());
        }catch(Exception e){close();}
    }
    synchronized void binary(byte[] value){
        try{
            if(crypto==null)throw new Exception();byte[] plain=crypto.open(value);
            if(plain.length<2||plain[0]!=1)throw new Exception();
            JSONObject message=new JSONObject(new String(plain,1,plain.length-1,StandardCharsets.UTF_8));
            String type=message.optString("type");
            if(!authenticated){
                if(!"ready".equals(type))throw new Exception();
                authenticated=true;send(new JSONObject().put("type","ready_ack"));listener.ready(this);return;
            }
            if("ping".equals(type)){send(new JSONObject().put("type","pong").put("id",message.optString("id")));return;}
            listener.message(this,message);
        }catch(Exception e){close();}
    }
    synchronized void send(JSONObject object){
        if(!authenticated||crypto==null||closing)return;
        try{byte[] text=object.toString().getBytes(StandardCharsets.UTF_8),plain=new byte[text.length+1];plain[0]=1;System.arraycopy(text,0,plain,1,text.length);transport.binary(crypto.seal(plain));}
        catch(Exception e){close();}
    }
    synchronized void jpeg(byte[] bytes){
        if(!authenticated||crypto==null||closing||transport.congested())return;
        try{byte[] plain=new byte[bytes.length+1];plain[0]=2;System.arraycopy(bytes,0,plain,1,bytes.length);transport.binary(crypto.seal(plain));}
        catch(Exception e){close();}
    }
    synchronized void reset(){authenticated=false;crypto=null;listener.closed(this);}
    synchronized void close(){if(closing)return;closing=true;authenticated=false;crypto=null;transport.close();listener.closed(this);}
}
