package local.linkdesk.android;

import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.provider.MediaStore;
import android.provider.OpenableColumns;
import java.io.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import org.json.JSONArray;
import org.json.JSONObject;

final class RemoteFiles {
    interface Sender {void send(JSONObject message);}
    private final Context context;private final Sender sender;
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private final Map<String,Incoming> incoming=new HashMap<>();
    private final Map<String,Outgoing> outgoing=new HashMap<>();
    private final LinkedHashMap<String,JSONObject> completed=new LinkedHashMap<>();
    private static final long LIMIT=2L*1024*1024*1024;
    private static class Incoming {String id,name,hash,target;long size;File file;RandomAccessFile stream;}
    private static class Outgoing {String id,name,hash;long size,offset,next;Uri uri;InputStream stream;}
    RemoteFiles(Context context,Sender sender){this.context=context;this.sender=sender;}
    private static String hex(byte[] value){StringBuilder s=new StringBuilder();for(byte b:value)s.append(String.format(Locale.ROOT,"%02x",b&255));return s.toString();}
    private static String identity(Uri uri)throws Exception{return hex(MessageDigest.getInstance("SHA-256").digest(uri.toString().getBytes("UTF-8")));}
    private static String id(JSONObject message)throws Exception{String id=message.getString("id");if(!id.matches("[a-fA-F0-9-]{36}"))throw new Exception();return id;}
    private JSONObject message(String type,String id)throws Exception{return new JSONObject().put("type",type).put("id",id);}
    private void send(JSONObject value){sender.send(value);}
    private void fail(String id,String reason){try{send(message("file.error",id).put("message",reason));}catch(Exception ignored){}}
    private Map<String,Uri> shared()throws Exception{
        Map<String,Uri> result=new LinkedHashMap<>();JSONArray values=AppConfig.shared(context);
        for(int i=0;i<values.length();i++){Uri uri=Uri.parse(values.getString(i));if("content".equals(uri.getScheme()))result.put(identity(uri),uri);}return result;
    }
    private JSONObject metadata(String id,Uri uri)throws Exception{
        String name="手机文件";long size=-1;
        try(Cursor cursor=context.getContentResolver().query(uri,new String[]{OpenableColumns.DISPLAY_NAME,OpenableColumns.SIZE},null,null,null)){
            if(cursor!=null&&cursor.moveToFirst()){name=cursor.getString(0);if(!cursor.isNull(1))size=cursor.getLong(1);}
        }
        return new JSONObject().put("id",id).put("name",name).put("size",size);
    }
    void receive(JSONObject value){if(worker.isShutdown())return;worker.execute(()->{
        String transfer=value.optString("id","");
        try{
            switch(value.getString("type")){
                case "files.list":{
                    JSONArray list=new JSONArray();for(Map.Entry<String,Uri> item:shared().entrySet()){try{list.put(metadata(item.getKey(),item.getValue()));}catch(Exception ignored){}}
                    send(new JSONObject().put("type","files.list").put("files",list));return;
                }
                case "file.offer":offer(value);return;
                case "file.chunk":chunk(value);return;
                case "file.complete":finish(id(value));return;
                case "file.status":status(id(value));return;
                case "file.get":prepare(value);return;
                case "file.accept":accept(value);return;
                case "file.ack":{
                    Outgoing file=outgoing.get(id(value));if(file==null)return;long offset=value.getLong("offset");
                    if(offset<=file.next&&offset>file.offset){file.offset=offset;next(file);}return;
                }
                case "file.done":{Outgoing file=outgoing.remove(id(value));if(file!=null&&file.stream!=null)file.stream.close();return;}
                case "file.missing":{Outgoing file=outgoing.get(id(value));if(file!=null)sendOffer(file);return;}
                case "file.error":{String id=id(value);Outgoing file=outgoing.remove(id);if(file!=null&&file.stream!=null)file.stream.close();Incoming in=incoming.remove(id);if(in!=null){in.stream.close();in.file.delete();}return;}
            }
        }catch(Exception error){fail(transfer,"文件处理未完成，请确认空间充足且共享文件仍可访问");}
    });}
    private void offer(JSONObject value)throws Exception{
        String id=id(value);if(completed.containsKey(id)){send(completed.get(id));return;}
        long size=value.getLong("size");String hash=value.getString("sha256");
        if(size<0||size>LIMIT||!hash.matches("[a-f0-9]{64}"))throw new Exception();
        Incoming existing=incoming.get(id);
        if(existing!=null){if(existing.size!=size||!existing.hash.equals(hash))throw new Exception();status(id);return;}
        if(incoming.size()>=2)throw new Exception();
        if(context.getCacheDir().getUsableSpace()<size*2+10*1024*1024)throw new IOException("Not enough space");
        Incoming file=new Incoming();file.id=id;file.size=size;file.hash=hash;file.target=value.optString("target","downloads");
        file.name=value.getString("name").replaceAll("[\\\\/\\p{Cntrl}]","_");if(file.name.length()>200)file.name=file.name.substring(0,200);
        if(file.name.isEmpty()||file.name.equals(".")||file.name.equals(".."))file.name="LinkDesk 文件";
        file.file=new File(context.getCacheDir(),"linkdesk-incoming-"+id+".partial");
        file.stream=new RandomAccessFile(file.file,"rw");file.stream.setLength(0);incoming.put(id,file);status(id);
    }
    private void status(String id)throws Exception{
        if(completed.containsKey(id)){send(completed.get(id));return;}
        Incoming file=incoming.get(id);
        send(message(file==null?"file.missing":"file.accept",id).put("offset",file==null?0:file.stream.length()));
    }
    private void chunk(JSONObject value)throws Exception{
        String id=id(value);Incoming file=incoming.get(id);if(file==null){status(id);return;}
        long offset=value.getLong("offset");String encoded=value.getString("data");if(encoded.length()>100000)throw new Exception();
        byte[] bytes=android.util.Base64.decode(encoded,android.util.Base64.DEFAULT);if(bytes.length>65536||offset<0||offset+bytes.length>file.size)throw new Exception();
        long present=file.stream.length();
        if(offset==present){file.stream.seek(offset);file.stream.write(bytes);}
        else if(offset+bytes.length>present)throw new Exception();
        send(message("file.ack",id).put("offset",file.stream.length()));
    }
    private void finish(String id)throws Exception{
        if(completed.containsKey(id)){send(completed.get(id));return;}
        Incoming file=incoming.get(id);if(file==null){status(id);return;}if(file.stream.length()!=file.size)throw new Exception();
        file.stream.getFD().sync();MessageDigest digest=MessageDigest.getInstance("SHA-256");
        try(InputStream in=new FileInputStream(file.file)){byte[] bytes=new byte[65536];int n;while((n=in.read(bytes))!=-1)digest.update(bytes,0,n);}
        if(!hex(digest.digest()).equals(file.hash))throw new IOException("Checksum mismatch");
        boolean image="pictures".equals(file.target)&&file.name.toLowerCase(Locale.ROOT).endsWith(".png");
        ContentValues values=new ContentValues();values.put(MediaStore.MediaColumns.DISPLAY_NAME,file.name);values.put(MediaStore.MediaColumns.IS_PENDING,1);
        values.put(MediaStore.MediaColumns.RELATIVE_PATH,image?"Pictures/LinkDesk":"Download/LinkDesk");
        if(image)values.put(MediaStore.MediaColumns.MIME_TYPE,"image/png");
        Uri uri=context.getContentResolver().insert(image?MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY):MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY),values);
        if(uri==null)throw new IOException("Cannot create download");
        try{
            try(InputStream in=new FileInputStream(file.file);OutputStream out=context.getContentResolver().openOutputStream(uri,"w")){
                if(out==null)throw new IOException();byte[] bytes=new byte[65536];int n;while((n=in.read(bytes))!=-1)out.write(bytes,0,n);
            }
            ContentValues visible=new ContentValues();visible.put(MediaStore.MediaColumns.IS_PENDING,0);context.getContentResolver().update(uri,visible,null,null);
        }catch(Exception error){context.getContentResolver().delete(uri,null,null);throw error;}
        AppConfig.addShared(context,uri);file.stream.close();file.file.delete();incoming.remove(id);
        JSONObject done=message("file.done",id).put("name",file.name).put("location",image?"Pictures/LinkDesk":"Download/LinkDesk");
        completed.put(id,done);while(completed.size()>100)completed.remove(completed.keySet().iterator().next());send(done);
    }
    private void prepare(JSONObject value)throws Exception{
        String id=id(value);Outgoing prior=outgoing.get(id);if(prior!=null){sendOffer(prior);return;}
        if(outgoing.size()>=2)throw new Exception();Uri uri=shared().get(value.getString("file"));if(uri==null)throw new IOException();
        JSONObject meta=metadata(value.getString("file"),uri);MessageDigest digest=MessageDigest.getInstance("SHA-256");long size=0;
        try(InputStream input=context.getContentResolver().openInputStream(uri)){if(input==null)throw new IOException();byte[] bytes=new byte[65536];int n;while((n=input.read(bytes))!=-1){size+=n;if(size>LIMIT)throw new IOException();digest.update(bytes,0,n);}}
        Outgoing file=new Outgoing();file.id=id;file.uri=uri;file.name=meta.getString("name");file.size=size;file.hash=hex(digest.digest());outgoing.put(id,file);sendOffer(file);
    }
    private void sendOffer(Outgoing file)throws Exception{send(message("file.offer",file.id).put("name",file.name).put("size",file.size).put("sha256",file.hash));}
    private void accept(JSONObject value)throws Exception{
        Outgoing file=outgoing.get(id(value));if(file==null)return;long offset=value.getLong("offset");if(offset<0||offset>file.size)throw new Exception();
        if(file.stream!=null)file.stream.close();file.stream=context.getContentResolver().openInputStream(file.uri);if(file.stream==null)throw new IOException();
        long skipped=0;while(skipped<offset){long step=file.stream.skip(offset-skipped);if(step==0){if(file.stream.read()==-1)throw new IOException();step=1;}skipped+=step;}
        file.offset=offset;file.next=offset;next(file);
    }
    private void next(Outgoing file)throws Exception{
        if(file.offset==file.size){send(message("file.complete",file.id));return;}
        long ceiling=Math.min(file.size,file.offset+4*65536);
        while(file.next<ceiling){
            byte[] bytes=new byte[(int)Math.min(65536,ceiling-file.next)];int n=file.stream.read(bytes);if(n<=0)throw new IOException();
            long start=file.next;file.next+=n;
            send(message("file.chunk",file.id).put("offset",start).put("data",android.util.Base64.encodeToString(Arrays.copyOf(bytes,n),android.util.Base64.NO_WRAP)));
        }
    }
    void resume(){if(!worker.isShutdown())worker.execute(()->{for(Outgoing file:outgoing.values())try{sendOffer(file);}catch(Exception ignored){}});}
    void close(){if(worker.isShutdown())return;worker.execute(()->{
        for(Incoming file:incoming.values()){try{file.stream.close();}catch(Exception ignored){}file.file.delete();}
        for(Outgoing file:outgoing.values())try{if(file.stream!=null)file.stream.close();}catch(Exception ignored){}
    });worker.shutdown();}
}
