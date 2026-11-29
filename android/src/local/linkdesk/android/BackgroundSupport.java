package local.linkdesk.android;

import android.app.*;
import android.content.*;
import android.net.*;
import android.os.*;
import android.provider.Settings;
import android.widget.Toast;
import java.util.*;

final class BackgroundSupport {
    static volatile boolean activityVisible=false;
    static boolean wanted(Context c){return c.getSharedPreferences("linkdesk-private",0).getBoolean("connection-wanted",false);}
    static void wanted(Context c,boolean value){c.getSharedPreferences("linkdesk-private",0).edit().putBoolean("connection-wanted",value).commit();}
    static boolean batteryAllowed(Context c){return c.getSystemService(PowerManager.class).isIgnoringBatteryOptimizations(c.getPackageName());}
    static boolean notificationsAllowed(Context c){return c.getSystemService(NotificationManager.class).areNotificationsEnabled();}
    static void event(Context c,String value){c.getSharedPreferences("linkdesk-private",0).edit().putString("last-connection-event",value).putLong("last-connection-event-time",System.currentTimeMillis()).apply();}
    static String summary(Context c){
        return "后台连接："+(wanted(c)?"已开启":"已停止")+" · "+(batteryAllowed(c)?"电池保护已允许":"请允许后台电池运行")+(notificationsAllowed(c)?"":"\n请允许连接通知，方便随时停止");
    }
    static String lastExit(Context c){
        try{
            List<ApplicationExitInfo> exits=c.getSystemService(ActivityManager.class).getHistoricalProcessExitReasons(c.getPackageName(),0,1);
            if(!exits.isEmpty()){
                int reason=exits.get(0).getReason();
                if(reason==ApplicationExitInfo.REASON_CRASH||reason==ApplicationExitInfo.REASON_CRASH_NATIVE)return "上次连接进程异常退出";
                if(reason==ApplicationExitInfo.REASON_LOW_MEMORY)return "上次连接被系统因内存不足终止";
                if(reason==ApplicationExitInfo.REASON_USER_REQUESTED)return "上次进程由系统或用户停止";
            }
        }catch(Exception ignored){}
        return "";
    }
    static void configure(Activity activity){
        String extra=("HONOR".equalsIgnoreCase(Build.MANUFACTURER)||"HUAWEI".equalsIgnoreCase(Build.MANUFACTURER))?
            "\n\n荣耀 / 华为还需在“应用启动管理”找到 LinkDesk，关闭自动管理，允许自启动、关联启动和后台活动。":"";
        new AlertDialog.Builder(activity).setTitle("保持后台连接")
            .setMessage(summary(activity)+"\n\n允许后台电池运行后，返回桌面或切换应用也能继续连接。保持连接会增加一些耗电，可从通知栏随时停止。"+extra)
            .setPositiveButton(batteryAllowed(activity)?"已允许 · 查看应用设置":"允许后台电池运行",(d,w)->{
                if(batteryAllowed(activity)){details(activity);return;}
                try{activity.startActivity(new Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,Uri.parse("package:"+activity.getPackageName())));}catch(Exception e){details(activity);}
            })
            .setNeutralButton(notificationsAllowed(activity)?"应用设置":"允许通知",(d,w)->{
                if(notificationsAllowed(activity)){details(activity);return;}
                try{activity.startActivity(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE,activity.getPackageName()));}catch(Exception e){details(activity);}
            }).setNegativeButton("返回",null).show();
    }
    private static void details(Activity activity){try{activity.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,Uri.parse("package:"+activity.getPackageName())));}catch(Exception ignored){Toast.makeText(activity,"请在系统设置中找到 LinkDesk 的后台运行设置",Toast.LENGTH_LONG).show();}}
}
