package org.mmga.inputprobe;

import android.app.Activity;
import android.graphics.Canvas;
import android.os.Bundle;
import android.util.Log;
import android.view.MotionEvent;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.WindowInsets;
import android.view.WindowInsetsController;

public final class InputProbeActivity extends Activity implements SurfaceHolder.Callback {
    private static final String TAG = "MMGAInputProbe";
    private int sequence;
    private SurfaceHolder target;

    @Override
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        SurfaceView view = new SurfaceView(this);
        view.getHolder().addCallback(this);
        setContentView(view);
        WindowInsetsController insets = getWindow().getInsetsController();
        insets.hide(WindowInsets.Type.systemBars());
        insets.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
    }

    @Override
    public boolean dispatchTouchEvent(MotionEvent event) {
        if (event.getActionMasked() == MotionEvent.ACTION_DOWN && target != null) {
            long receivedNs = System.nanoTime();
            long commitNs = render(++sequence);
            Log.i(TAG, "tap\t" + sequence + "\t" + event.getEventTime() + "\t"
                    + receivedNs + "\t" + commitNs);
        }
        return true;
    }

    private long render(int number) {
        Canvas canvas = target.lockHardwareCanvas();
        canvas.drawColor((number & 1) == 0 ? 0xff204060 : 0xff70c040);
        long beforePost = System.nanoTime();
        target.unlockCanvasAndPost(canvas);
        return beforePost;
    }

    @Override
    public void surfaceCreated(SurfaceHolder holder) {
        target = holder;
        render(sequence);
        Log.i(TAG, "ready");
    }

    @Override
    public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
    }

    @Override
    public void surfaceDestroyed(SurfaceHolder holder) {
        target = null;
    }
}
