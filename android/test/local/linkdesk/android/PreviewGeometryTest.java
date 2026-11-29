package local.linkdesk.android;

public final class PreviewGeometryTest {
    public static void main(String[] args){
        for(int sensor:new int[]{0,90,180,270})for(int rotation:new int[]{0,90,180,270})for(int[] view:new int[][]{{1080,2400},{2400,1080},{800,800}}){
            float[] g=PreviewGeometry.transform(sensor,rotation,1280,960,view[0],view[1]);
            double originalX=(sensor%180==0?1280:960)/(double)view[0],originalY=(sensor%180==0?960:1280)/(double)view[1];
            // A square in camera pixels must remain square after removing the
            // view's unequal default scaling, regardless of screen rotation.
            double x=g[0]*g[2]/originalX,y=g[1]*g[2]/originalY;
            if(Math.abs(x-y)>0.0001||g[3]!=-rotation)throw new AssertionError("Distorted camera preview");
        }
        System.out.println("PASS: camera preview preserves square pixels in portrait, landscape and square windows for four sensor orientations");
    }
}
