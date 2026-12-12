package com.englishpod.qr;

import android.app.Activity;
import android.graphics.Insets;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.WindowInsets;
import android.widget.TextView;

import com.google.zxing.client.android.R;
import com.journeyapps.barcodescanner.CaptureManager;
import com.journeyapps.barcodescanner.DecoratedBarcodeView;

/** JourneyApps' native viewfinder. Android owns Back and the activity transition. */
public final class PairingCaptureActivity extends Activity {
    private DecoratedBarcodeView scanner;
    private CaptureManager capture;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        setContentView(R.layout.zxing_capture);
        scanner = findViewById(R.id.zxing_barcode_scanner);
        positionPrompt(scanner.getStatusView());
        capture = new CaptureManager(this, scanner) {
            @Override protected void displayFrameworkBugMessageAndExit(String message) {
                // Let the existing Connect control present camera failures once.
                if (!isFinishing() && !isDestroyed()) {
                    setResult(RESULT_FIRST_USER);
                    finish();
                }
            }
        };
        capture.initializeFromIntent(getIntent(), state);
        capture.setShowMissingCameraPermissionDialog(false);
        capture.decode();
    }

    private void positionPrompt(TextView prompt) {
        // Keep the camera surface and the decoder's crop rectangle aligned.
        // Only the instruction needs to clear the navigation bar and cutout.
        int gap = Math.round(16 * getResources().getDisplayMetrics().density);
        prompt.setGravity(Gravity.CENTER);
        prompt.setPadding(gap, 0, gap, gap);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            prompt.setOnApplyWindowInsetsListener((view, insets) -> {
                Insets safe = insets.getInsets(
                        WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                view.setPadding(gap + safe.left, 0, gap + safe.right, gap + safe.bottom);
                return insets;
            });
        }
    }

    @Override protected void onResume() {
        super.onResume();
        capture.onResume();
    }

    @Override protected void onPause() {
        capture.onPause();
        super.onPause();
    }

    @Override protected void onDestroy() {
        capture.onDestroy();
        super.onDestroy();
    }

    @Override protected void onSaveInstanceState(Bundle state) {
        super.onSaveInstanceState(state);
        capture.onSaveInstanceState(state);
    }

    @Override public void onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        super.onRequestPermissionsResult(code, permissions, grants);
        capture.onRequestPermissionsResult(code, permissions, grants);
    }

    @Override public boolean onKeyDown(int code, KeyEvent event) {
        return scanner.onKeyDown(code, event) || super.onKeyDown(code, event);
    }
}
