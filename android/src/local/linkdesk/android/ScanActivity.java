package local.linkdesk.android;

import android.app.Activity;
import android.content.Intent;
import android.graphics.*;
import android.hardware.camera2.*;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.os.*;
import android.util.Size;
import android.view.*;
import android.widget.*;
import com.google.zxing.*;
import com.google.zxing.common.HybridBinarizer;
import com.google.zxing.qrcode.QRCodeReader;
import java.nio.ByteBuffer;
import java.util.*;

public class ScanActivity extends Activity implements TextureView.SurfaceTextureListener {
    private TextureView preview;private TextView tip;private CameraDevice camera;private CameraCaptureSession session;
    private ImageReader reader;private Surface output;private HandlerThread worker;private Handler handler;
    private volatile boolean finished=false;private long lastDecode;private Size size;private int sensorOrientation=90;
    private int rotation=-1;private final Handler main=new Handler(Looper.getMainLooper());
    private final Runnable watchRotation=new Runnable(){public void run(){int r=getWindowManager().getDefaultDisplay().getRotation();if(r!=rotation){rotation=r;transform();}main.postDelayed(this,250);}};
    @Override public void onCreate(Bundle saved){
        super.onCreate(saved);FrameLayout root=new FrameLayout(this);root.setBackgroundColor(Color.BLACK);
        preview=new TextureView(this);preview.setSurfaceTextureListener(this);root.addView(preview,new FrameLayout.LayoutParams(-1,-1));
        tip=new TextView(this);tip.setText("对准电脑上的“配对二维码”\n不是 APK 安装二维码");tip.setTextColor(Color.WHITE);tip.setTextSize(16);tip.setGravity(Gravity.CENTER);tip.setPadding(24,48,24,24);tip.setBackgroundColor(0xB3000000);root.addView(tip,new FrameLayout.LayoutParams(-1,-2,Gravity.TOP));
        Button back=new Button(this);back.setText("返回");back.setOnClickListener(v->finish());FrameLayout.LayoutParams button=new FrameLayout.LayoutParams(-2,-2,Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL);button.bottomMargin=48;root.addView(back,button);setContentView(root);
        worker=new HandlerThread("LinkDesk QR");worker.start();handler=new Handler(worker.getLooper());
    }
    private Size chooseSize(StreamConfigurationMap map){
        Size[] textures=map.getOutputSizes(SurfaceTexture.class),images=map.getOutputSizes(ImageFormat.YUV_420_888);Size best=null;double score=Double.MAX_VALUE;
        for(Size candidate:images){boolean shared=false;for(Size texture:textures)if(texture.equals(candidate)){shared=true;break;}
            if(!shared||candidate.getWidth()>1920||candidate.getHeight()>1440)continue;
            double next=Math.abs(Math.log(((double)candidate.getWidth()/candidate.getHeight())/(4d/3)))*4+Math.abs(Math.log((double)candidate.getWidth()*candidate.getHeight()/(1280*960d)));
            if(next<score){score=next;best=candidate;}
        }
        if(best==null)throw new IllegalStateException("No matching camera outputs");return best;
    }
    private void transform(){
        if(size==null||preview.getWidth()==0||preview.getHeight()==0)return;
        int degrees=getWindowManager().getDefaultDisplay().getRotation()*90;float cx=preview.getWidth()/2f,cy=preview.getHeight()/2f;
        float[] geometry=PreviewGeometry.transform(sensorOrientation,degrees,size.getWidth(),size.getHeight(),preview.getWidth(),preview.getHeight());
        Matrix matrix=new Matrix();matrix.setTranslate(-cx,-cy);matrix.postScale(geometry[0],geometry[1]);matrix.postRotate(geometry[3]);matrix.postScale(geometry[2],geometry[2]);matrix.postTranslate(cx,cy);preview.setTransform(matrix);
    }
    @Override public void onSurfaceTextureAvailable(SurfaceTexture texture,int width,int height){open(texture);}
    private void open(SurfaceTexture texture){
        try{
            CameraManager manager=(CameraManager)getSystemService(CAMERA_SERVICE);String chosen=null;CameraCharacteristics characteristics=null;
            for(String id:manager.getCameraIdList()){CameraCharacteristics c=manager.getCameraCharacteristics(id);if(Objects.equals(c.get(CameraCharacteristics.LENS_FACING),CameraCharacteristics.LENS_FACING_BACK)){chosen=id;characteristics=c;break;}}
            if(chosen==null)throw new Exception();size=chooseSize(characteristics.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP));Integer sensor=characteristics.get(CameraCharacteristics.SENSOR_ORIENTATION);sensorOrientation=sensor==null?0:sensor;
            texture.setDefaultBufferSize(size.getWidth(),size.getHeight());transform();
            reader=ImageReader.newInstance(size.getWidth(),size.getHeight(),ImageFormat.YUV_420_888,2);reader.setOnImageAvailableListener(this::decode,handler);
            manager.openCamera(chosen,new CameraDevice.StateCallback(){
                @Override public void onOpened(CameraDevice value){
                    if(finished){value.close();return;}camera=value;
                    try{
                        output=new Surface(texture);CaptureRequest.Builder request=camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);request.addTarget(output);request.addTarget(reader.getSurface());request.set(CaptureRequest.CONTROL_AF_MODE,CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE);
                        camera.createCaptureSession(Arrays.asList(output,reader.getSurface()),new CameraCaptureSession.StateCallback(){
                            @Override public void onConfigured(CameraCaptureSession value){if(finished){value.close();return;}session=value;try{session.setRepeatingRequest(request.build(),null,handler);}catch(Exception e){unavailable();}}
                            @Override public void onConfigureFailed(CameraCaptureSession value){unavailable();}
                        },handler);
                    }catch(Exception e){unavailable();}
                }
                @Override public void onDisconnected(CameraDevice value){value.close();unavailable();}
                @Override public void onError(CameraDevice value,int error){value.close();unavailable();}
            },handler);
        }catch(Exception e){unavailable();}
    }
    private void decode(ImageReader source){
        try(Image image=source.acquireLatestImage()){
            if(image==null||finished||SystemClock.elapsedRealtime()-lastDecode<250)return;lastDecode=SystemClock.elapsedRealtime();
            int w=image.getWidth(),h=image.getHeight(),stride=image.getPlanes()[0].getRowStride(),pixel=image.getPlanes()[0].getPixelStride();ByteBuffer buffer=image.getPlanes()[0].getBuffer();byte[] gray=new byte[w*h];
            for(int y=0;y<h;y++){int start=y*stride;for(int x=0;x<w;x++)gray[y*w+x]=buffer.get(start+x*pixel);}
            Map<DecodeHintType,Object> hints=new EnumMap<>(DecodeHintType.class);hints.put(DecodeHintType.TRY_HARDER,true);
            String text=new QRCodeReader().decode(new BinaryBitmap(new HybridBinarizer(new PlanarYUVLuminanceSource(gray,w,h,0,0,w,h,false))),hints).getText();
            if(text.startsWith("linkdesk-remote://pair?")){finished=true;runOnUiThread(()->{setResult(RESULT_OK,new Intent().putExtra("code",text));finish();});}
            else runOnUiThread(()->tip.setText("这是其他二维码\n请扫描 Mac 上“配对手机”生成的二维码"));
        }catch(Exception ignored){}
    }
    private void unavailable(){runOnUiThread(()->{if(!isFinishing()){Toast.makeText(this,"摄像头暂不可用，也可以粘贴连接码",Toast.LENGTH_LONG).show();finish();}});}
    @Override protected void onResume(){super.onResume();main.post(watchRotation);}
    @Override protected void onPause(){main.removeCallbacks(watchRotation);super.onPause();if(!isFinishing())finish();}
    @Override public void onSurfaceTextureSizeChanged(SurfaceTexture s,int w,int h){transform();}
    @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture s){return true;}
    @Override public void onSurfaceTextureUpdated(SurfaceTexture s){}
    @Override protected void onDestroy(){finished=true;main.removeCallbacks(watchRotation);if(session!=null)session.close();if(camera!=null)camera.close();if(reader!=null)reader.close();if(output!=null)output.release();if(worker!=null)worker.quitSafely();super.onDestroy();}
}
