package local.linkdesk.android;

import android.content.*;

public final class PackageUpdateReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context c,Intent intent){
        if(!Intent.ACTION_MY_PACKAGE_REPLACED.equals(intent.getAction())||!BackgroundSupport.wanted(c))return;
        try{if(AppConfig.pair(c)!=null)c.startForegroundService(new Intent(c,RemoteService.class));}
        catch(Exception e){BackgroundSupport.event(c,"更新后等待用户恢复连接");}
    }
}
