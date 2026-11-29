package local.linkdesk.android;

import android.Manifest;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.provider.Settings;
import android.view.View;
import android.widget.*;
import org.json.JSONObject;

public class MainActivity extends Activity {
    private LinearLayout content;private TextView status,details,permissions,background;private Button start,scanButton,pasteButton;
    private boolean pairing=false;private String pairingError="";
    private final Handler handler=new Handler();
    private final Runnable refresh=new Runnable(){public void run(){update();handler.postDelayed(this,1000);}};
    private int dp(int x){return (int)(getResources().getDisplayMetrics().density*x+0.5f);}
    private TextView text(String value,int size,int color){TextView v=new TextView(this);v.setText(value);v.setTextSize(size);v.setTextColor(color);return v;}
    private void gap(int height){Space s=new Space(this);content.addView(s,new LinearLayout.LayoutParams(1,dp(height)));}
    private Button button(String title,Runnable action){
        Button v=new Button(this);v.setText(title);v.setAllCaps(false);v.setTextColor(Color.WHITE);v.setTextSize(15);
        GradientDrawable bg=new GradientDrawable();bg.setColor(Color.rgb(8,123,107));bg.setCornerRadius(dp(13));v.setBackground(bg);
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,dp(52));lp.topMargin=dp(12);content.addView(v,lp);v.setOnClickListener(x->action.run());return v;
    }
    @Override public void onCreate(Bundle saved){
        super.onCreate(saved);getWindow().setStatusBarColor(Color.rgb(244,249,246));getWindow().setNavigationBarColor(Color.rgb(244,249,246));
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR);
        ScrollView scroll=new ScrollView(this);scroll.setBackgroundColor(Color.rgb(244,249,246));
        content=new LinearLayout(this);content.setOrientation(1);content.setPadding(dp(26),dp(38),dp(26),dp(28));scroll.addView(content);setContentView(scroll);
        TextView title=text("LinkDesk",32,Color.rgb(25,48,48));title.setTypeface(null,Typeface.BOLD);content.addView(title);
        gap(7);content.addView(text("手机与电脑，随时连接",15,Color.GRAY));gap(30);
        status=text("尚未连接",23,Color.rgb(8,123,107));content.addView(status);gap(9);
        details=text("在 Mac 的 LinkDesk 中打开「远程 / 自动」，用这里的扫码按钮配对。",14,Color.DKGRAY);content.addView(details);gap(20);
        start=button("开始连接",()->{
            if(RemoteService.running){BackgroundSupport.wanted(this,false);stopService(new Intent(this,RemoteService.class));update();return;}
            startConnection();
        });
        gap(12);
        scanButton=button("扫描电脑连接码",()->scan());pasteButton=button("粘贴连接码",()->paste());
        gap(22);permissions=text("",14,Color.DKGRAY);content.addView(permissions);
        button("设置手机远程操作权限",()->startActivity(new Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)));
        button("选择可供电脑下载的文件",()->{
            Intent i=new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE);
            i.putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true);i.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION|Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION);startActivityForResult(i,30);
        });
        gap(10);background=text("",13,Color.DKGRAY);content.addView(background);
        button("后台长连接设置",()->BackgroundSupport.configure(this));
        gap(16);content.addView(text("同一局域网优先直连，离开 Wi-Fi 后自动使用服务器。只有已配对电脑可连接；连接期间有常驻提示，可随时停止。\n\n远程画面采用省流预览，USB / 无线调试的流畅投屏仍可继续使用。",12,Color.GRAY));
        button("取消配对",()->new AlertDialog.Builder(this).setTitle("取消这台电脑的连接？").setMessage("会停止当前连接，已有文件会保留。").setNegativeButton("返回",null).setPositiveButton("取消配对",(d,w)->{
            BackgroundSupport.wanted(this,false);stopService(new Intent(this,RemoteService.class));
            new Thread(()->{boolean revoked=true;try{JSONObject p=AppConfig.pair(this);if(p!=null)Api.request(p.getString("server"),"/v1/pairs/"+p.getString("id"),"DELETE",null,p.getString("token"));}catch(Exception e){revoked=false;}try{AppConfig.savePair(this,null);}catch(Exception e){}final boolean ok=revoked;runOnUiThread(()->{if(!ok)toast("本机连接已移除；服务器暂未连通，可稍后在电脑端取消配对");update();});}).start();
        }).show());
    }
    private void scan(){if(checkSelfPermission(Manifest.permission.CAMERA)!=PackageManager.PERMISSION_GRANTED){requestPermissions(new String[]{Manifest.permission.CAMERA},20);return;}startActivityForResult(new Intent(this,ScanActivity.class),10);}
    private void paste(){EditText field=new EditText(this);field.setHint("粘贴 linkdesk-remote:// 开头的连接码");field.setMinLines(3);new AlertDialog.Builder(this).setTitle("连接码").setView(field).setNegativeButton("返回",null).setPositiveButton("配对",(d,w)->pair(field.getText().toString().trim())).show();}
    private void startConnection(){
        try{if(AppConfig.pair(this)==null){toast("请先扫描电脑上的配对二维码");return;}}catch(Exception e){toast("请重新配对");return;}
        pairingError="";
        if(Build.VERSION.SDK_INT>=33&&checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED){requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS},21);return;}
        performStart();
    }
    private void performStart(){
        try{BackgroundSupport.wanted(this,true);startForegroundService(new Intent(this,RemoteService.class));}
        catch(Exception e){pairingError="系统未允许后台连接，请打开“后台长连接设置”";}
        update();
    }
    private void pair(String code){
        if(pairing)return;
        try{
            if(code==null||code.length()>8192)throw new Exception();
            Uri uri=Uri.parse(code);if(!"linkdesk-remote".equals(uri.getScheme())||!"pair".equals(uri.getHost()))throw new Exception();
            JSONObject invite=new JSONObject(new String(WireCrypto.unb64(uri.getQueryParameter("payload")),java.nio.charset.StandardCharsets.UTF_8));
            String server=Api.server(invite.getString("server")),key=invite.getString("key"),expectedID=invite.getString("id");
            if(invite.optInt("v")!=1||WireCrypto.unb64(key).length!=32||!expectedID.matches("[a-f0-9-]{36}"))throw new Exception();
            JSONObject prior=AppConfig.pair(this);
            if(prior!=null&&expectedID.equals(prior.optString("id"))&&key.equals(prior.optString("key"))){startConnection();return;}
            pairing=true;pairingError="";update();
            new Thread(()->{
                try{
                    JSONObject input=new JSONObject().put("ticket",invite.getString("ticket")).put("name","安卓手机");
                    JSONObject response=Api.request(server,"/v1/claim","POST",input,null);
                    if(!expectedID.equals(response.getString("id")))throw new Exception("连接标识不一致");
                    AppConfig.savePair(this,new JSONObject().put("server",server).put("id",expectedID).put("key",key).put("token",response.getString("phoneToken")).put("macName",response.optString("macName","Mac")));
                    runOnUiThread(()->{
                        pairing=false;BackgroundSupport.wanted(this,false);stopService(new Intent(this,RemoteService.class));
                        handler.postDelayed(()->{toast("配对成功，正在连接电脑");startConnection();},300);
                    });
                }catch(Exception e){runOnUiThread(()->{pairing=false;pairingError=e instanceof java.net.SocketTimeoutException?"连接服务器超时，请确认手机可上网后重试":e.getMessage()==null?"配对未完成，请重试":e.getMessage();update();});}
            }).start();
        }catch(Exception e){pairingError="这不是有效的配对码。请扫描 Mac 上“配对手机”的二维码，或粘贴完整连接码。";update();}
    }
    private void update(){
        if(status==null)return;
        background.setText(BackgroundSupport.summary(this)+(!RemoteService.running&&!BackgroundSupport.lastExit(this).isEmpty()?"\n"+BackgroundSupport.lastExit(this):""));
        scanButton.setEnabled(!pairing);pasteButton.setEnabled(!pairing);start.setEnabled(!pairing);
        status.setTextColor(pairingError.isEmpty()?Color.rgb(8,123,107):Color.rgb(173,69,25));
        status.setText(pairing?"正在配对，请稍候…":!pairingError.isEmpty()?pairingError:RemoteService.running?RemoteService.status:"连接已停止");
        try{JSONObject p=AppConfig.pair(this);details.setText(p==null?"在电脑的「远程 / 自动」页面生成连接码，再使用这里的扫码按钮。":"已配对："+p.optString("macName","Mac")+"\n"+p.getString("server"));}catch(Exception e){details.setText("请重新配对电脑");}
        permissions.setText((ControlService.instance!=null?"✓ 远程操作已启用":"○ 尚未启用远程操作，可先使用文件传输")+"\n已共享文件："+AppConfig.shared(this).length());
        start.setText(RemoteService.running?"停止连接":"开始连接");
    }
    private void toast(String value){Toast.makeText(this,value,Toast.LENGTH_LONG).show();}
    @Override protected void onResume(){super.onResume();BackgroundSupport.activityVisible=true;RemoteService.refreshState();handler.post(refresh);
        if(BackgroundSupport.wanted(this)&&!RemoteService.running)performStart();
    }
    @Override protected void onPause(){BackgroundSupport.activityVisible=false;RemoteService.refreshState();handler.removeCallbacks(refresh);super.onPause();}
    @Override public void onRequestPermissionsResult(int request,String[] p,int[] r){super.onRequestPermissionsResult(request,p,r);if(request==20&&r.length>0&&r[0]==PackageManager.PERMISSION_GRANTED)scan();if(request==21)performStart();}
    @Override protected void onActivityResult(int request,int result,Intent data){
        super.onActivityResult(request,result,data);if(result!=RESULT_OK||data==null)return;
        if(request==10){pair(data.getStringExtra("code"));return;}
        if(request==30){java.util.List<Uri> uris=new java.util.ArrayList<>();
            if(data.getClipData()!=null)for(int i=0;i<data.getClipData().getItemCount();i++)uris.add(data.getClipData().getItemAt(i).getUri());
            else if(data.getData()!=null)uris.add(data.getData());
            for(Uri uri:uris){try{getContentResolver().takePersistableUriPermission(uri,Intent.FLAG_GRANT_READ_URI_PERMISSION);}catch(Exception e){}AppConfig.addShared(this,uri);}
            update();
        }
    }
}
