// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.graphics.Color;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.view.Gravity;
import android.view.KeyEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;

import java.io.File;
import java.time.Instant;
import java.util.Arrays;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class VisionActivity extends Activity {
    private static final String TAKE = "com.rokid.sprite.ACTION_TAKE_STATUS_CHANGED";
    private static final int GREEN = Color.rgb(130, 255, 130);
    private static final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Object frameLock = new Object();
    private TextView status, entities, history;
    private long handle;
    private boolean foreground, worn, engineReady, destroyed;
    private boolean memoryFailure;
    private volatile int epoch;
    private boolean inFlight;
    private long nextSample;
    private volatile long lastArrival;
    private int frames;
    private int restoredGen;
    private boolean paired;
    private String lastText = "";

    private static final String EMPTY_FRAME = "本帧未检出实体";

    /** Everyday wording for the HUD; stored observations keep their original text. */
    private static String friendly(String text) {
        return EMPTY_FRAME.equals(text) ? "眼前暂无可识别的物品" : text;
    }
    private RokidCamera.Listener capture;

    @Override
    public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_FULLSCREEN |
            View.SYSTEM_UI_FLAG_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY);
        LinearLayout page = new LinearLayout(this);
        page.setBackgroundColor(Color.BLACK);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(dp(16), dp(12), dp(16), dp(12));
        status = line(15);
        entities = line(30);
        history = line(15);
        status.setText("正在打开视野记忆");
        paired = LocalRelay.readPairedReceiverPubkey(this) != null;
        ScrollView scroll = new ScrollView(this);
        scroll.addView(entities);
        page.addView(status);
        page.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));
        page.addView(history);
        page.setOnClickListener(v -> retryCapture());
        setContentView(page);

        worker.execute(() -> {
            try {
                handle = Engine.openStore(getApplicationContext(), new File(getNoBackupFilesDir(), "vision-hc"));
                int gen = Engine.flush(handle);
                JSONArray items = Engine.extractMemoryItems(Engine.memories(handle, 8));
                String previous = "";
                for (int i = 0; i < items.length(); i++) {
                    String cand = items.getJSONObject(i).getString("text");
                    if (!cand.isEmpty() && !EMPTY_FRAME.equals(cand)) {
                        previous = cand;
                        break;
                    }
                }
                if (previous.isEmpty() && items.length() > 0) {
                    previous = items.getJSONObject(0).getString("text");
                }
                final String restoredText = previous;
                main.post(() -> {
                    if (destroyed) return;
                    engineReady = true;
                    restoredGen = gen;
                    lastText = restoredText;
                    if (!restoredText.isEmpty()) {
                        history.setText("上次看到  " + friendly(restoredText));
                        Log.i("FieldVision", "restored_observation");
                    }
                    reconcile();
                });
            } catch (Exception | LinkageError e) {
                memoryError(e);
            }
        });
    }

    private TextView line(int size) {
        TextView v = new TextView(this);
        v.setTextColor(GREEN);
        v.setTextSize(size);
        v.setGravity(Gravity.START);
        v.setPadding(0, dp(4), 0, dp(4));
        return v;
    }

    @Override
    protected void onStart() {
        super.onStart();
        LocalRelay.enter(this);
        PeerSyncService.fromActivity(this);
    }

    @Override
    protected void onStop() {
        LocalRelay.leave();
        super.onStop();
    }

    @Override
    public void onRequestPermissionsResult(int request, String[] permissions, int[] grants) {
        super.onRequestPermissionsResult(request, permissions, grants);
        if (request == 4783) PeerSyncService.ensure(this);
    }

    private int dp(int value) {
        return Math.round(getResources().getDisplayMetrics().density * value);
    }

    private final BroadcastReceiver wear = new BroadcastReceiver() {
        @Override
        public void onReceive(Context context, Intent intent) {
            if (!TAKE.equals(intent.getAction())) return;
            String value = intent.getStringExtra("glasses_take_state");
            if (!"1".equals(value) && !"0".equals(value)) return;
            updateWear("1".equals(value));
        }
    };

    @Override
    protected void onResume() {
        super.onResume();
        foreground = true;
        worn = false;
        Intent sticky = registerReceiver(wear, new IntentFilter(TAKE));
        int state = Engine.wearState();
        Log.i("FieldVision", "wear_snapshot=" + state);
        if (state >= 0) updateWear(state == 1);
        else if (sticky != null) wear.onReceive(this, sticky);
        reconcile();
    }

    private void updateWear(boolean value) {
        if (worn == value) return;
        worn = value;
        Log.i("FieldVision", "wear=" + (worn ? 1 : 0));
        reconcile();
    }

    private void reconcile() {
        if (!engineReady || memoryFailure || !foreground) return;
        if (!worn) {
            stopCapture();
            final String hint = paired
                ? "已与手机配对  ·  戴上眼镜自动记录眼前画面"
                : "戴上眼镜自动记录眼前画面";
            if (!lastText.isEmpty()) {
                status.setText(restoredGen > 0 ? "视野记忆 · 已保存 " + restoredGen + " 次" : "视野记忆");
                entities.setText(friendly(lastText));
                history.setText(hint);
            } else {
                status.setText("视野记忆 · 等待佩戴");
                entities.setText("");
                history.setText(hint);
            }
            return;
        }
        if (capture != null) return;
        final int token = ++epoch;
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        status.setText("正在打开相机");
        history.setText("");
        lastArrival = SystemClock.elapsedRealtime();
        nextSample = 0;
        frames = 0;
        capture = new RokidCamera.Listener() {
            public void frame(byte[] data, int w, int h) { sample(token, data, w, h); }
            public void error(String reason) { if (token == epoch) captureError(reason); }
        };
        RokidCamera.instance.start(this, capture);
        main.postDelayed(watchCamera, 2500);
    }

    private final Runnable watchCamera = new Runnable() {
        public void run() {
            if (capture == null) return;
            if (SystemClock.elapsedRealtime() - lastArrival > 10000) {
                captureError("相机未返回画面");
            } else {
                main.postDelayed(this, 2500);
            }
        }
    };

    private void sample(int token, byte[] data, int w, int h) {
        if (token != epoch || data == null || w < 2 || h < 2 || w > 4096 || h > 4096 ||
            (w & 1) != 0 || (h & 1) != 0 || data.length < (long) w * h * 3 / 2) return;
        long tick = SystemClock.elapsedRealtime();
        synchronized (frameLock) {
            if (token != epoch) return;
            lastArrival = tick;
            if (inFlight || tick < nextSample) return;
            inFlight = true;
            nextSample = nextSample == 0 ? tick + 1000 : Math.max(nextSample + 1000, tick + 1);
        }
        final String observed = Instant.ofEpochMilli(System.currentTimeMillis()).toString();
        byte[] frame = Arrays.copyOf(data, w * h * 3 / 2);
        worker.execute(() -> {
            try {
                if (token != epoch || handle == 0) return;
                String text = Engine.observe(handle, frame, w, h, observed);
                long cost = SystemClock.elapsedRealtime() - tick;
                main.post(() -> {
                    if (token != epoch || destroyed) return;
                    lastText = text;
                    entities.setText(friendly(text));
                    status.setText("视野记忆 · 正在记录");
                    history.setText("画面只在眼镜上识别  ·  双击镜腿返回");
                    if (++frames == 1 || frames % 10 == 0) {
                        Log.i("FieldVision", "live_frames=" + frames + " input=640x640 elapsed_ms=" + cost);
                    }
                });
            } catch (RuntimeException e) {
                memoryError(e);
            } finally {
                synchronized (frameLock) {
                    inFlight = false;
                }
            }
        });
    }

    private void checkpoint() {
        worker.execute(() -> {
            if (handle == 0) return;
            try {
                int committed = Engine.flush(handle);
                main.post(() -> restoredGen = committed);
                Log.i("FieldVision", "checkpoint_gen=" + committed);
            } catch (RuntimeException e) {
                memoryError(e);
            }
        });
    }

    private void stopCapture() {
        ++epoch;
        main.removeCallbacks(watchCamera);
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        if (capture != null) {
            RokidCamera.instance.stop(capture);
            capture = null;
            checkpoint();
        }
    }

    private void captureError(String reason) {
        stopCapture();
        entities.setText("");
        status.setText(reason + "，单击重试");
        history.setText("");
        Log.w("FieldVision", reason);
    }

    private void retryCapture() {
        if (foreground && worn && engineReady && !memoryFailure && capture == null) reconcile();
    }

    @Override
    public boolean onKeyUp(int key, KeyEvent event) {
        if (key == KeyEvent.KEYCODE_ENTER || key == KeyEvent.KEYCODE_DPAD_CENTER) {
            retryCapture();
            return true;
        }
        return super.onKeyUp(key, event);
    }

    private void memoryError(Throwable e) {
        Log.e("FieldVision", "native_error " + e.getClass().getSimpleName() + " " + e.getMessage());
        main.post(() -> {
            if (destroyed || memoryFailure) return;
            memoryFailure = true;
            stopCapture();
            status.setText("记录已暂停");
            entities.setText(e.getMessage());
            history.setText("请退出后重新打开");
        });
    }

    @Override
    protected void onPause() {
        foreground = false;
        stopCapture();
        unregisterReceiver(wear);
        super.onPause();
    }

    @Override
    protected void onDestroy() {
        destroyed = true;
        worker.execute(() -> {
            if (handle != 0) {
                try {
                    Engine.flush(handle);
                } catch (RuntimeException e) {
                    memoryError(e);
                } finally {
                    Engine.close(handle);
                    handle = 0;
                }
            }
        });
        super.onDestroy();
    }
}
