package org.mmga.inputprobe;

import android.os.SystemClock;
import android.view.InputDevice;
import android.view.InputEvent;
import android.view.MotionEvent;
import java.lang.reflect.Method;

public final class InjectTap {
    public static void main(String[] args) throws Exception {
        if (args.length != 2) {
            throw new IllegalArgumentException("Usage: InjectTap X Y");
        }
        float x = Float.parseFloat(args[0]);
        float y = Float.parseFloat(args[1]);
        Class<?> inputManager = Class.forName("android.hardware.input.InputManagerGlobal");
        Object manager = inputManager.getMethod("getInstance").invoke(null);
        Method inject = inputManager.getMethod("injectInputEvent", InputEvent.class, int.class);

        long downMs = SystemClock.uptimeMillis();
        long downNs = send(inject, manager, MotionEvent.ACTION_DOWN, downMs, downMs, x, y);
        long upMs = SystemClock.uptimeMillis();
        long upNs = send(inject, manager, MotionEvent.ACTION_UP, downMs, upMs, x, y);
        System.out.printf("%d\t%d\t%d\t%d%n", downNs, downMs, upNs, upMs);
    }

    private static long send(Method inject, Object manager, int action, long downMs,
            long eventMs, float x, float y) throws Exception {
        MotionEvent event = MotionEvent.obtain(downMs, eventMs, action, x, y, 0);
        try {
            event.setSource(InputDevice.SOURCE_TOUCHSCREEN);
            long startNs = System.nanoTime();
            // INJECT_INPUT_EVENT_MODE_WAIT_FOR_FINISH, matching the shell tap path.
            if (!Boolean.TRUE.equals(inject.invoke(manager, event, 2))) {
                throw new IllegalStateException("InputManager refused action " + action);
            }
            return startNs;
        } finally {
            event.recycle();
        }
    }
}
