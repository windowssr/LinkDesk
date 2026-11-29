package local.linkdesk.android;

import android.app.*;
import android.content.*;
import android.content.pm.ServiceInfo;
import android.net.*;
import android.net.nsd.*;
import android.os.*;
import java.net.*;
import java.nio.ByteBuffer;
import java.util.*;
import java.util.concurrent.*;
import javax.net.ssl.SSLParameters;
import org.java_websocket.WebSocket;
import org.java_websocket.client.WebSocketClient;
import org.java_websocket.handshake.*;
import org.java_websocket.server.WebSocketServer;
import org.java_websocket.drafts.Draft_6455;
import org.json.JSONObject;

public class RemoteService extends Service implements ProtocolChannel.Listener {
    static volatile boolean running=false;
    static volatile String status="正在连接…";
    private static volatile RemoteService instance;
    private final ScheduledExecutorService protocol=Executors.newSingleThreadScheduledExecutor();
    private final ExecutorService screenshots=Executors.newSingleThreadExecutor();
    private JSONObject config;private WebSocketClient relay;private ProtocolChannel relayChannel;
    private WebSocketServer lan;private String lanIP;private int lanPort;
    private NsdManager.RegistrationListener registration;
    private final Map<WebSocket,ProtocolChannel> locals=new HashMap<>();
    private volatile ProtocolChannel active;
    private volatile boolean streaming=false,frameBusy=false;
    private RemoteFiles files;private ConnectivityManager.NetworkCallback networkCallback,wifiCallback;
    private Network defaultNetwork;private PowerManager.WakeLock connectionWakeLock;
    private final long serviceStarted=SystemClock.elapsedRealtime();private long wifiLastSeen=0;
    private final LinkedHashMap<String,JSONObject> controls=new LinkedHashMap<>();
    private boolean started=false,reconnectScheduled=false;
    private int reconnectAttempt=0;private long lastFrame=0;
    static void refreshState(){RemoteService s=instance;if(s!=null)s.execute(()->s.sendState());}
    private void execute(Runnable task){if(!protocol.isShutdown())try{protocol.execute(task);}catch(RejectedExecutionException ignored){}}
    @Override public void onCreate(){super.onCreate();instance=this;running=true;status="正在连接…";
        NotificationManager manager=getSystemService(NotificationManager.class);
        manager.createNotificationChannel(new NotificationChannel("linkdesk-connection","LinkDesk 远程连接",NotificationManager.IMPORTANCE_LOW));
        PendingIntent open=PendingIntent.getActivity(this,0,new Intent(this,MainActivity.class),PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
        PendingIntent stop=PendingIntent.getService(this,1,new Intent(this,RemoteService.class).setAction("stop"),PendingIntent.FLAG_IMMUTABLE|PendingIntent.FLAG_UPDATE_CURRENT);
        Notification.Builder builder=new Notification.Builder(this,"linkdesk-connection").setCategory(Notification.CATEGORY_SERVICE).setOnlyAlertOnce(true).setSmallIcon(R.drawable.ic_linkdesk).setContentTitle("LinkDesk 手机连接正在运行")
            .setContentText("后台保持连接 · 点这里查看或停止").setContentIntent(open).setOngoing(true).addAction(new Notification.Action.Builder(null,"停止连接",stop).build());
        if(Build.VERSION.SDK_INT>=31)builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE);
        startForeground(3001,builder.build(),ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE);
        connectionWakeLock=getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"LinkDesk:connection");connectionWakeLock.setReferenceCounted(false);
        BackgroundSupport.event(this,"前台连接服务已创建");
    }
    @Override public int onStartCommand(Intent intent,int flags,int startId){
        if(intent!=null&&"stop".equals(intent.getAction())){BackgroundSupport.wanted(this,false);stopSelf();return START_NOT_STICKY;}
        if(!BackgroundSupport.wanted(this)){stopSelf();return START_NOT_STICKY;}
        if(started)return START_STICKY;started=true;
        try{config=AppConfig.pair(this);if(config==null)throw new Exception();Api.server(config.getString("server"));}
        catch(Exception e){BackgroundSupport.wanted(this,false);status="请重新配对";stopSelf();return START_NOT_STICKY;}
        connectionWakeLock.acquire(300000);
        protocol.scheduleWithFixedDelay(()->{if(running)connectionWakeLock.acquire(300000);},120,120,TimeUnit.SECONDS);
        files=new RemoteFiles(this,this::send);
        ConnectivityManager connectivity=getSystemService(ConnectivityManager.class);
        networkCallback=new ConnectivityManager.NetworkCallback(){
            @Override public void onAvailable(Network n){execute(()->networkChanged());}
            @Override public void onLost(Network n){execute(()->networkChanged());}
            @Override public void onCapabilitiesChanged(Network n,NetworkCapabilities c){execute(()->networkChanged());}
            @Override public void onLinkPropertiesChanged(Network n,LinkProperties p){execute(()->updateLAN());}
        };
        connectivity.registerDefaultNetworkCallback(networkCallback);
        wifiCallback=new ConnectivityManager.NetworkCallback(){
            @Override public void onAvailable(Network n){execute(()->updateLAN());}
            @Override public void onLost(Network n){execute(()->updateLAN());}
            @Override public void onLinkPropertiesChanged(Network n,LinkProperties p){execute(()->updateLAN());}
        };
        connectivity.registerNetworkCallback(new NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),wifiCallback);
        execute(()->networkChanged());
        protocol.scheduleWithFixedDelay(()->{try{capture();}catch(Exception ignored){}},500,500,TimeUnit.MILLISECONDS);
        protocol.scheduleWithFixedDelay(this::sendState,15,15,TimeUnit.SECONDS);
        return START_STICKY;
    }
    private void networkChanged(){
        if(!running||instance!=this||protocol.isShutdown())return;
        Network current=getSystemService(ConnectivityManager.class).getActiveNetwork();
        if(!Objects.equals(defaultNetwork,current)){
            defaultNetwork=current;BackgroundSupport.event(this,"网络切换，正在重建连接");reconnectAttempt=0;
            WebSocketClient old=relay;relay=null;if(relayChannel!=null)relayChannel.reset();relayChannel=null;
            if(old!=null)old.closeConnection(1001,"Network changed");
        }
        updateLAN();if(defaultNetwork!=null&&(relay==null||relay.isClosed()))connectRelay();
    }
    private void reconnect(){
        if(!running||reconnectScheduled)return;reconnectScheduled=true;
        long delay=Math.min(30,1L<<Math.min(5,reconnectAttempt++));
        protocol.schedule(()->{reconnectScheduled=false;connectRelay();},delay,TimeUnit.SECONDS);
    }
    private void connectRelay(){
        if(!running||instance!=this||protocol.isShutdown()||defaultNetwork==null||config==null||relay!=null&&(!relay.isClosed()&&!relay.isClosing()))return;
        try{
            String server=Api.server(config.getString("server"));
            URI endpoint=new URI(server.replaceFirst("^https:","wss:")+"/v1/connect/"+config.getString("id")+"/phone");
            Map<String,String> headers=new HashMap<>();headers.put("Authorization","Bearer "+config.getString("token"));
            WebSocketClient socket=new WebSocketClient(endpoint,new Draft_6455(Collections.emptyList(),1048576),headers,10000){
                private ProtocolChannel channel;
                @Override protected void onSetSSLParameters(SSLParameters parameters){super.onSetSSLParameters(parameters);parameters.setEndpointIdentificationAlgorithm("HTTPS");}
                @Override public void onOpen(ServerHandshake handshake){execute(()->{
                    if(relay!=this)return;reconnectAttempt=0;
                    final WebSocketClient owner=this;
                    try{channel=new ProtocolChannel("relay",config,new ProtocolChannel.Transport(){
                        public void text(String s){owner.send(s);}public void binary(byte[] b){owner.send(b);}
                        public void close(){owner.close();}
                        public boolean congested(){return !owner.isOpen()||owner.hasBufferedData();}
                    },RemoteService.this);relayChannel=channel;updateStatus();}catch(Exception e){this.close();}
                });}
                @Override public void onMessage(String text){execute(()->{
                    if(channel==null||relay!=this)return;
                    try{JSONObject value=new JSONObject(text);if("relay.status".equals(value.optString("type"))){if(!value.optBoolean("online"))channel.reset();updateStatus();return;}}catch(Exception ignored){}
                    channel.text(text);
                });}
                @Override public void onMessage(ByteBuffer bytes){byte[] b=new byte[bytes.remaining()];bytes.get(b);execute(()->{if(channel!=null&&relay==this)channel.binary(b);});}
                @Override public void onClose(int code,String reason,boolean remote){execute(()->{
                    if(relay!=this)return;if(channel!=null)channel.reset();relayChannel=null;relay=null;updateStatus();
                    BackgroundSupport.event(RemoteService.this,"服务器连接关闭，代码 "+code);
                    if(code==4003||code==4001){BackgroundSupport.wanted(RemoteService.this,false);status="配对已撤销或连接已被替换";stopSelf();}else reconnect();
                });}
                @Override public void onError(Exception error){execute(()->{updateStatus();});}
            };
            relay=socket;socket.setConnectionLostTimeout(20);socket.connect();updateStatus();
        }catch(Exception error){relay=null;updateStatus();reconnect();}
    }
    private void closeRelay(){if(relay!=null)relay.close();}
    private void updateStatus(){
        if(active!=null&&active.authenticated)status="lan".equals(active.kind)?"局域网直连":"服务器转接";
        else status=relay!=null&&relay.isOpen()?"已连接服务器，等待电脑接入":"正在连接服务器…";
    }
    private void updateLAN(){
        if(!running||instance!=this||protocol.isShutdown())return;
        try{
            String address=null;Network wifi=null;ConnectivityManager cm=getSystemService(ConnectivityManager.class);
            for(Network n:cm.getAllNetworks()){
                NetworkCapabilities c=cm.getNetworkCapabilities(n);LinkProperties properties=cm.getLinkProperties(n);
                if(c==null||!c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)||c.hasTransport(NetworkCapabilities.TRANSPORT_VPN)||properties==null)continue;
                for(LinkAddress a:properties.getLinkAddresses())if(a.getAddress() instanceof Inet4Address){address=a.getAddress().getHostAddress();wifi=n;break;}
                if(address!=null)break;
            }
            if(address!=null)wifiLastSeen=SystemClock.elapsedRealtime();
            if(address==null&&lanIP!=null&&SystemClock.elapsedRealtime()-wifiLastSeen<3000){protocol.schedule(this::updateLAN,1,TimeUnit.SECONDS);return;}
            if(Objects.equals(address,lanIP))return;stopLAN();lanIP=address;if(address==null)return;
            final Network selected=wifi;
            WebSocketServer server=new WebSocketServer(new InetSocketAddress(InetAddress.getByName(address),0),1,Collections.singletonList(new Draft_6455(Collections.emptyList(),1048576))){
                @Override public void onOpen(WebSocket socket,ClientHandshake request){execute(()->{
                    if(lan!=this||locals.size()>=3){socket.close();return;}
                    try{
                        ProtocolChannel channel=new ProtocolChannel("lan",config,new ProtocolChannel.Transport(){
                            public void text(String s){socket.send(s);}public void binary(byte[] b){socket.send(b);}public void close(){socket.close();}public boolean congested(){return socket.hasBufferedData();}
                        },RemoteService.this);locals.put(socket,channel);
                        protocol.schedule(()->{if(!channel.authenticated)socket.close();},8,TimeUnit.SECONDS);
                    }catch(Exception e){socket.close();}
                });}
                @Override public void onMessage(WebSocket socket,String text){execute(()->{ProtocolChannel c=locals.get(socket);if(c!=null)c.text(text);});}
                @Override public void onMessage(WebSocket socket,ByteBuffer bytes){byte[] b=new byte[bytes.remaining()];bytes.get(b);execute(()->{ProtocolChannel c=locals.get(socket);if(c!=null)c.binary(b);});}
                @Override public void onClose(WebSocket socket,int code,String reason,boolean remote){execute(()->{ProtocolChannel c=locals.remove(socket);if(c!=null)c.reset();});}
                @Override public void onError(WebSocket socket,Exception error){}
                @Override public void onStart(){execute(()->{if(lan==this){lanPort=getPort();advertise(lanPort,selected);sendState();}});}
            };
            lan=server;server.setTcpNoDelay(true);server.setConnectionLostTimeout(20);server.start();
        }catch(Exception ignored){lanIP=null;}
    }
    private void advertise(int port,Network network){
        try{
            NsdServiceInfo info=new NsdServiceInfo();info.setServiceName("LinkDesk-"+config.getString("id").substring(0,8));info.setServiceType("_linkdesk._tcp.");info.setPort(port);info.setAttribute("pair",config.getString("id"));info.setAttribute("v","1");
            if(Build.VERSION.SDK_INT>=33)info.setNetwork(network);
            registration=new NsdManager.RegistrationListener(){public void onServiceRegistered(NsdServiceInfo i){}public void onRegistrationFailed(NsdServiceInfo i,int e){}public void onServiceUnregistered(NsdServiceInfo i){}public void onUnregistrationFailed(NsdServiceInfo i,int e){}};
            getSystemService(NsdManager.class).registerService(info,NsdManager.PROTOCOL_DNS_SD,registration);
        }catch(Exception ignored){}
    }
    private void stopLAN(){
        if(registration!=null){try{getSystemService(NsdManager.class).unregisterService(registration);}catch(Exception ignored){}registration=null;}
        if(lan!=null){WebSocketServer old=lan;lan=null;new Thread(()->{try{old.stop(500);}catch(Exception ignored){}}).start();}
        for(ProtocolChannel c:new ArrayList<>(locals.values()))c.reset();locals.clear();lanIP=null;lanPort=0;
    }
    private JSONObject stateMessage()throws Exception{
        JSONObject value=new JSONObject().put("type","status").put("name",Build.MODEL).put("accessibility",ControlService.instance!=null).put("lanAvailable",lanIP!=null&&lanPort>0).put("uiForeground",BackgroundSupport.activityVisible).put("batteryExempt",BackgroundSupport.batteryAllowed(this)).put("notificationAllowed",BackgroundSupport.notificationsAllowed(this)).put("serviceAge",(SystemClock.elapsedRealtime()-serviceStarted)/1000);
        if(lanIP!=null&&lanPort>0)value.put("lanHost",lanIP).put("lanPort",lanPort);
        return value;
    }
    @Override public void ready(ProtocolChannel channel){try{channel.send(stateMessage());}catch(Exception ignored){}}
    @Override public void closed(ProtocolChannel channel){if(active==channel){active=null;streaming=false;}updateStatus();}
    private void sendState(){if(active!=null)try{active.send(stateMessage());}catch(Exception ignored){}}
    private void send(JSONObject message){ProtocolChannel channel=active;if(channel!=null&&channel.authenticated)channel.send(message);}
    @Override public void message(ProtocolChannel channel,JSONObject value){
        try{
            String type=value.getString("type");
            if("route".equals(type)){
                active=channel;updateStatus();sendState();files.resume();return;
            }
            if("stream".equals(type)){if(channel==active){streaming=value.optBoolean("enabled");lastFrame=0;sendState();}return;}
            if(type.startsWith("file")||"files.list".equals(type)){if(channel==active)files.receive(value);return;}
            if("control".equals(type)&&channel==active){
                String id=value.optString("id");if(id.length()>64||id.isEmpty())return;
                if(controls.containsKey(id)){JSONObject done=controls.get(id);if(done!=null)channel.send(done);return;}
                controls.put(id,null);while(controls.size()>256)controls.remove(controls.keySet().iterator().next());
                ControlService service=ControlService.instance;
                ControlService.Result callback=(ok,message)->execute(()->{try{JSONObject done=new JSONObject().put("type","control.result").put("id",id).put("ok",ok).put("message",message);controls.put(id,done);send(done);}catch(Exception ignored){}});
                if(service==null)callback.done(false,"请在手机启用 LinkDesk 远程操作权限");else service.command(value,callback);
            }
        }catch(Exception ignored){}
    }
    private void capture(){
        ProtocolChannel channel=active;ControlService service=ControlService.instance;
        if(!streaming||channel==null||!channel.authenticated||service==null||frameBusy||SystemClock.elapsedRealtime()-lastFrame<500)return;
        frameBusy=true;lastFrame=SystemClock.elapsedRealtime();
        service.frame(screenshots,"lan".equals(channel.kind)?1600:1280,"lan".equals(channel.kind)?62:50,(jpeg,error)->{
            frameBusy=false;if(!running||!streaming)return;
            ProtocolChannel current=active;
            if(current!=null&&current.authenticated){if(jpeg!=null)current.jpeg(jpeg);else try{current.send(new JSONObject().put("type","screen.error").put("message",error));}catch(Exception ignored){}}
        });
    }
    @Override public void onTaskRemoved(Intent rootIntent){BackgroundSupport.event(this,"界面任务已移除，连接服务继续运行");super.onTaskRemoved(rootIntent);}
    @Override public IBinder onBind(Intent intent){return null;}
    @Override public void onDestroy(){
        running=false;streaming=false;status="连接已停止";instance=null;BackgroundSupport.event(this,"连接服务已停止");
        if(networkCallback!=null)try{getSystemService(ConnectivityManager.class).unregisterNetworkCallback(networkCallback);}catch(Exception ignored){}
        if(wifiCallback!=null)try{getSystemService(ConnectivityManager.class).unregisterNetworkCallback(wifiCallback);}catch(Exception ignored){}
        execute(()->{stopLAN();closeRelay();if(files!=null)files.close();if(connectionWakeLock!=null&&connectionWakeLock.isHeld())connectionWakeLock.release();});screenshots.shutdownNow();protocol.shutdown();stopForeground(STOP_FOREGROUND_REMOVE);super.onDestroy();
    }
}
