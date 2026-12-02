package org.mmga.displayprobe;

import android.app.NativeActivity;
import android.os.Bundle;
import android.util.Log;
import android.view.Display;
import android.view.WindowManager;

public final class DisplayProbeActivity extends NativeActivity {
    @Override
    protected void onCreate(Bundle savedState) {
        super.onCreate(savedState);
        int requestedHz = getIntent().getIntExtra("preferred_display_hz", 0);
        if (requestedHz <= 0) {
            return;
        }

        Display display = getDisplay();
        Display.Mode currentMode = display.getMode();
        for (Display.Mode mode : display.getSupportedModes()) {
            if (mode.getPhysicalWidth() != currentMode.getPhysicalWidth()
                    || mode.getPhysicalHeight() != currentMode.getPhysicalHeight()
                    || Math.abs(mode.getRefreshRate() - requestedHz) > 0.05f) {
                continue;
            }
            WindowManager.LayoutParams attributes = getWindow().getAttributes();
            attributes.preferredDisplayModeId = mode.getModeId();
            getWindow().setAttributes(attributes);
            Log.i("vkcube", "MMGA window mode requested_hz=" + requestedHz
                    + " mode_id=" + mode.getModeId());
            return;
        }
        Log.w("vkcube", "MMGA window mode unavailable requested_hz=" + requestedHz);
    }
}
