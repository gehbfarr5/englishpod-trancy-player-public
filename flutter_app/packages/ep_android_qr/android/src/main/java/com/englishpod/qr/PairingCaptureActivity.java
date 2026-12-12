package com.englishpod.qr;

import android.app.Activity;
import android.graphics.Insets;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.os.Bundle;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.ViewGroup;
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
        float density = getResources().getDisplayMetrics().density;
        int gap = Math.round(12 * density);
        int vertical = Math.round(4 * density);
        prompt.setGravity(Gravity.CENTER);
        // In landscape the white prompt can cross the unshaded viewfinder.
        GradientDrawable backdrop = new GradientDrawable();
        backdrop.setColor(0xA6000000);
        backdrop.setCornerRadius(8 * density);
        prompt.setBackground(backdrop);
        prompt.setPadding(gap, vertical, gap, vertical);
        setPromptMargins(prompt, gap, gap);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            prompt.setOnApplyWindowInsetsListener((view, insets) -> {
                Insets safe = insets.getInsets(
                        WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                setPromptMargins(prompt, gap + Math.max(safe.left, safe.right), gap + safe.bottom);
                return insets;
            });
        }
    }

    private static void setPromptMargins(TextView prompt, int side, int bottom) {
        ViewGroup.MarginLayoutParams params = (ViewGroup.MarginLayoutParams) prompt.getLayoutParams();
        if (params.leftMargin == side && params.rightMargin == side && params.bottomMargin == bottom) return;
        params.setMargins(side, 0, side, bottom);
        prompt.setLayoutParams(params);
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
