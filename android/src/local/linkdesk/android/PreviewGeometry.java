package local.linkdesk.android;

/** Geometry independent of Android: undo TextureView stretching, rotate, then scale uniformly. */
final class PreviewGeometry {
    static float[] transform(int sensorDegrees,int displayDegrees,int bufferWidth,int bufferHeight,int viewWidth,int viewHeight) {
        boolean sensorSwaps=sensorDegrees%180!=0;
        float naturalWidth=sensorSwaps?bufferHeight:bufferWidth,naturalHeight=sensorSwaps?bufferWidth:bufferHeight;
        boolean displaySwaps=displayDegrees%180!=0;
        float outputWidth=displaySwaps?naturalHeight:naturalWidth,outputHeight=displaySwaps?naturalWidth:naturalHeight;
        float uniform=Math.max(viewWidth/outputWidth,viewHeight/outputHeight);
        return new float[]{naturalWidth/viewWidth,naturalHeight/viewHeight,uniform,-displayDegrees};
    }
}
