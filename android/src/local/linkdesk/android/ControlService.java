package local.linkdesk.android;

import android.accessibilityservice.AccessibilityService;
import android.accessibilityservice.GestureDescription;
import android.graphics.Bitmap;
import android.graphics.Path;
import android.hardware.display.DisplayManager;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.util.DisplayMetrics;
import android.view.Display;
import android.view.accessibility.AccessibilityEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import java.io.ByteArrayOutputStream;
import java.util.concurrent.Executor;
import org.json.JSONObject;

public class ControlService extends AccessibilityService {
    static volatile ControlService instance;
    private final Handler main=new Handler(Looper.getMainLooper());
    interface Result {void done(boolean ok,String message);}
    interface Frame {void done(byte[] jpeg,String error);}
    @Override protected void onServiceConnected(){instance=this;RemoteService.refreshState();}
    @Override public void onDestroy(){if(instance==this)instance=null;RemoteService.refreshState();super.onDestroy();}
    @Override public void onAccessibilityEvent(AccessibilityEvent event){}
    @Override public void onInterrupt(){}
    private DisplayMetrics metrics(){DisplayMetrics m=new DisplayMetrics();((DisplayManager)getSystemService(DISPLAY_SERVICE)).getDisplay(Display.DEFAULT_DISPLAY).getRealMetrics(m);return m;}
    private float coordinate(JSONObject message,String key,int dimension)throws Exception{
        double v=message.getDouble(key);if(Double.isNaN(v)||Double.isInfinite(v)||v<0||v>1)throw new IllegalArgumentException();return (float)(v*(dimension-1));
    }
    void command(JSONObject message,Result result){main.post(()->{
        try{
            String action=message.getString("action");
            int global="back".equals(action)?GLOBAL_ACTION_BACK:"home".equals(action)?GLOBAL_ACTION_HOME:"recent".equals(action)?GLOBAL_ACTION_RECENTS:0;
            if(global!=0){boolean ok=performGlobalAction(global);result.done(ok,ok?"操作完成":"手机未接受这次操作");return;}
            if("text".equals(action)){
                String text=message.optString("value","");if(text.length()>8192)throw new Exception();
                AccessibilityNodeInfo root=getRootInActiveWindow(),focus=root==null?null:root.findFocus(AccessibilityNodeInfo.FOCUS_INPUT);
                Bundle arguments=new Bundle();arguments.putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE,text);
                boolean ok=focus!=null&&focus.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT,arguments);result.done(ok,ok?"文字已发送":"请先点选手机中的输入框");return;
            }
            if(!"tap".equals(action)&&!"swipe".equals(action))throw new Exception();
            DisplayMetrics size=metrics();Path path=new Path();path.moveTo(coordinate(message,"x",size.widthPixels),coordinate(message,"y",size.heightPixels));
            long duration=60;
            if("swipe".equals(action)){path.lineTo(coordinate(message,"toX",size.widthPixels),coordinate(message,"toY",size.heightPixels));duration=Math.max(100,Math.min(1000,message.optLong("duration",300)));}
            GestureDescription gesture=new GestureDescription.Builder().addStroke(new GestureDescription.StrokeDescription(path,0,duration)).build();
            boolean accepted=dispatchGesture(gesture,new GestureResultCallback(){
                @Override public void onCompleted(GestureDescription g){result.done(true,"操作完成");}
                @Override public void onCancelled(GestureDescription g){result.done(false,"这次操作被手机取消");}
            },main);
            if(!accepted)result.done(false,"手机暂时无法执行手势");
        }catch(Exception e){result.done(false,"不支持的操作或无效坐标");}
    });}
    void frame(Executor executor,int longSide,int quality,Frame callback){
        takeScreenshot(Display.DEFAULT_DISPLAY,executor,new TakeScreenshotCallback(){
            @Override public void onSuccess(ScreenshotResult screenshot){
                android.hardware.HardwareBuffer hardware=screenshot.getHardwareBuffer();Bitmap wrapped=null,copy=null,scaled=null;
                try{
                    wrapped=Bitmap.wrapHardwareBuffer(hardware,screenshot.getColorSpace());if(wrapped==null)throw new Exception();
                    copy=wrapped.copy(Bitmap.Config.ARGB_8888,false);float ratio=Math.min(1f,(float)longSide/Math.max(copy.getWidth(),copy.getHeight()));
                    scaled=Bitmap.createScaledBitmap(copy,Math.max(1,(int)(copy.getWidth()*ratio)),Math.max(1,(int)(copy.getHeight()*ratio)),true);
                    ByteArrayOutputStream out=new ByteArrayOutputStream();scaled.compress(Bitmap.CompressFormat.JPEG,quality,out);
                    if(out.size()>800000)throw new Exception();callback.done(out.toByteArray(),null);
                }catch(Exception e){callback.done(null,"暂时无法读取手机画面");}
                finally{if(scaled!=null&&scaled!=copy)scaled.recycle();if(copy!=null)copy.recycle();if(wrapped!=null)wrapped.recycle();hardware.close();}
            }
            @Override public void onFailure(int error){callback.done(null,error==ERROR_TAKE_SCREENSHOT_SECURE_WINDOW?"当前画面受系统保护":"暂时无法读取画面，请确认手机已解锁");}
        });
    }
}
