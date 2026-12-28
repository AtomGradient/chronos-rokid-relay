// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;

import com.rokid.security.glass3.open.sdk.GlassSdk;
import com.rokid.security.glass3.open.sdk.camera.CameraShareHelper;
import com.rokid.security.glass3.open.sdk.client.IServiceConnectionCallback;
import com.rokid.security.glass3.sdk.base.data.media.CameraShareConfig;
import com.rokid.security.system.server.IClientCallback;
import kotlin.Triple;

/** One owner for the vendor's process-global binding. Camera callbacks have a shorter lifetime. */
final class RokidCamera {
    interface Listener {
        void frame(byte[] bytes, int width, int height);
        void error(String reason);
    }

    private static final Handler main = new Handler(Looper.getMainLooper());
    static final RokidCamera instance = new RokidCamera();
    private Listener listener;
    private CameraShareHelper helper;
    private boolean binding, connected;
    private int connectionId;
    private volatile int streamId;

    void start(Context context, Listener target) {
        if (listener == target) return;
        if (listener != null) stop(listener);
        listener = target;
        if (binding) return;
        final int id = ++connectionId;
        binding = true;
        try {
            GlassSdk.bindSecurityService(context.getApplicationContext(), new IServiceConnectionCallback() {
                public void onServiceConnected() {
                    main.post(() -> {
                        if (id != connectionId) return;
                        binding = false;
                        connected = true;
                        if (listener == null) { release(); return; }
                        try {
                            GlassSdk.registerClient("FieldVision", new IClientCallback.Stub() {
                                public void onReady() {
                                    main.post(() -> {
                                        if (id == connectionId && listener != null && helper == null) openCamera();
                                    });
                                }
                            });
                        } catch (RuntimeException e) { fail("无法注册眼镜相机"); }
                    });
                }
                public void onServiceDisconnected() { disconnected(id); }
                public void onBindingDied() { disconnected(id); }
            });
        } catch (RuntimeException e) {
            binding = false;
            fail("无法连接眼镜服务");
        }
    }

    private void disconnected(int id) {
        main.post(() -> {
            if (id != connectionId) return;
            binding = false;
            fail("相机服务已断开");
        });
    }

    private void openCamera() {
        final int token = ++streamId;
        final Listener target = listener;
        try {
            helper = new CameraShareHelper();
            int width = 0, height = 0, nearest = Integer.MAX_VALUE;
            for (Triple<Integer, Integer, Boolean> size : helper.getSupportedPreviewSizes()) {
                int w = size.getFirst(), h = size.getSecond();
                if (w < 2 || h < 2 || (w & 1) != 0 || (h & 1) != 0 || w > 4096 || h > 4096) continue;
                int delta = Math.abs(w - 640) + Math.abs(h - 480);
                if (delta < nearest) { nearest = delta; width = w; height = h; }
            }
            if (width == 0) { fail("相机未提供可用尺寸"); return; }
            helper.initNv21ExportWithConfig(false, new CameraShareConfig(width, height, 15, false, 1, true),
                new CameraShareHelper.Nv21Callback() {
                    public void onCameraOpened(int w, int h) {
                        if (streamId == token) Log.i("FieldVision", "camera_open " + w + "x" + h);
                    }
                    public void onNv21Frame(byte[] bytes, int w, int h, long stamp) {
                        if (streamId == token) target.frame(bytes, w, h);
                    }
                    public void onCameraClosed() { cameraError(token, "相机已关闭"); }
                    public void onError(int code, String message) { cameraError(token, "相机错误 " + code); }
                    public void onNv21ExportResolutionChanged(int w, int h, int rotation) {}
                    public void onNv21ExportRuntimeParamsChanged(int zoom, boolean eis) {}
                    public void onZoomLevelChanged(int level) {}
                });
        } catch (RuntimeException e) { fail("无法打开眼镜相机"); }
    }

    private void cameraError(int token, String message) {
        main.post(() -> { if (token == streamId) fail(message); });
    }

    private void fail(String reason) {
        Listener target = listener;
        if (target != null) { stop(target); target.error(reason); }
        else if (!binding) release();
    }

    void stop(Listener target) {
        if (listener != target) return;
        listener = null;
        ++streamId;
        if (helper != null) {
            try { helper.releaseNv21Export(); } catch (RuntimeException e) { Log.w("FieldVision", "camera release failed"); }
            helper = null;
        }
        if (!binding) release();
    }

    private void release() {
        ++connectionId;
        if (connected) {
            connected = false;
            try { GlassSdk.release(); } catch (RuntimeException e) { Log.w("FieldVision", "SDK release failed"); }
        }
    }
}
