package com.englishpod.qr;

import android.Manifest;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;

import com.google.zxing.client.android.Intents;
import com.journeyapps.barcodescanner.ScanIntentResult;
import com.journeyapps.barcodescanner.ScanOptions;

import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.common.PluginRegistry;

/**
 * The scanner belongs to the app, including builds made with a generated
 * Flutter activity. Only an explicit Scan action may request camera access.
 */
public final class PairingScannerPlugin implements FlutterPlugin, ActivityAware,
        MethodChannel.MethodCallHandler, PluginRegistry.ActivityResultListener,
        PluginRegistry.RequestPermissionsResultListener {
    private static final String CHANNEL = "com.englishpod.trancy/qr_scanner";
    private static final int REQUEST_CAMERA = 0x4512;
    private static final int REQUEST_QR = 0x4513;
    private MethodChannel channel;
    private ActivityPluginBinding binding;
    private MethodChannel.Result pending;
    private boolean scanning;

    @Override public void onAttachedToEngine(FlutterPluginBinding engine) {
        channel = new MethodChannel(engine.getBinaryMessenger(), CHANNEL);
        channel.setMethodCallHandler(this);
    }

    @Override public void onDetachedFromEngine(FlutterPluginBinding engine) {
        releaseActivity();
        cancel();
        channel.setMethodCallHandler(null);
        channel = null;
    }

    @Override public void onAttachedToActivity(ActivityPluginBinding activity) {
        binding = activity;
        binding.addActivityResultListener(this);
        binding.addRequestPermissionsResultListener(this);
    }

    @Override public void onReattachedToActivityForConfigChanges(ActivityPluginBinding activity) {
        onAttachedToActivity(activity);
    }

    @Override public void onDetachedFromActivityForConfigChanges() {
        // The system delivers the outstanding result to the recreated activity.
        releaseActivity();
    }

    @Override public void onDetachedFromActivity() {
        releaseActivity();
        cancel();
    }

    private void releaseActivity() {
        if (binding == null) return;
        binding.removeRequestPermissionsResultListener(this);
        binding.removeActivityResultListener(this);
        binding = null;
    }

    private void cancel() {
        if (pending != null) takeResult().success(null);
    }

    private MethodChannel.Result takeResult() {
        MethodChannel.Result result = pending;
        pending = null;
        scanning = false;
        return result;
    }

    private boolean hasCamera() {
        return binding != null && binding.getActivity().getPackageManager()
                .hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY);
    }

    @Override public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        switch (call.method) {
            case "supportsQrScan":
                result.success(hasCamera());
                break;
            case "deviceDisplayName":
                result.success(DeviceDisplayName.from(Build.BRAND, Build.MANUFACTURER, Build.MODEL));
                break;
            case "scanQrCode":
                if (pending != null) {
                    result.error("SCAN_IN_PROGRESS", "Scan already active", null);
                } else if (!hasCamera()) {
                    result.error("CAMERA_UNAVAILABLE", "Camera unavailable", null);
                } else {
                    pending = result;
                    Activity activity = binding.getActivity();
                    if (activity.checkSelfPermission(Manifest.permission.CAMERA)
                            == PackageManager.PERMISSION_GRANTED) {
                        openCamera();
                    } else {
                        try {
                            activity.requestPermissions(new String[] {Manifest.permission.CAMERA}, REQUEST_CAMERA);
                        } catch (RuntimeException ex) {
                            takeResult().error("SCAN_LAUNCH_FAILED", "Camera permission unavailable", null);
                        }
                    }
                }
                break;
            default:
                result.notImplemented();
        }
    }

    private void openCamera() {
        Activity activity = binding.getActivity();
        scanning = true;
        try {
            ScanOptions options = new ScanOptions()
                    .setCaptureActivity(PairingCaptureActivity.class)
                    .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                    .setPrompt("Scan the pairing QR code on your other device")
                    .setBeepEnabled(false)
                    .setBarcodeImageEnabled(false)
                    .setOrientationLocked(false);
            activity.startActivityForResult(options.createScanIntent(activity), REQUEST_QR);
        } catch (RuntimeException ex) {
            takeResult().error("SCAN_LAUNCH_FAILED", "Could not start scanner", null);
        }
    }

    @Override public boolean onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        if (code != REQUEST_CAMERA || pending == null || scanning) return false;
        if (grants.length == 0) {
            // Android interrupted the prompt without a user decision.
            cancel();
        } else if (permissions.length == 1 && Manifest.permission.CAMERA.equals(permissions[0])
                && grants.length == 1 && grants[0] == PackageManager.PERMISSION_GRANTED) {
            openCamera();
        } else {
            takeResult().error("CAMERA_PERMISSION_DENIED", "Camera access denied", null);
        }
        return true;
    }

    @Override public boolean onActivityResult(int code, int status, Intent data) {
        if (code != REQUEST_QR || pending == null || !scanning) return false;
        if (status == Activity.RESULT_CANCELED) {
            if (data != null && data.getBooleanExtra(Intents.Scan.MISSING_CAMERA_PERMISSION, false)) {
                takeResult().error("CAMERA_PERMISSION_DENIED", "Camera access denied", null);
            } else if (data != null && data.getBooleanExtra(Intents.Scan.TIMEOUT, false)) {
                takeResult().error("SCAN_TIMEOUT", "Scan timed out", null);
            } else {
                cancel();
            }
        } else if (status == Activity.RESULT_OK && data != null) {
            ScanIntentResult scan = ScanIntentResult.parseActivityResult(status, data);
            if (scan != null && scan.getContents() != null && ScanOptions.QR_CODE.equals(scan.getFormatName())) {
                takeResult().success(scan.getContents());
            } else {
                takeResult().error("INVALID_SCAN", "Missing QR result", null);
            }
        } else {
            takeResult().error("SCAN_FAILED", "Camera unavailable", null);
        }
        return true;
    }
}
