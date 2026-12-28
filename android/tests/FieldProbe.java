// SPDX-License-Identifier: LicenseRef-MITNC-1.1-NoClaude
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import android.os.SystemClock;

import java.io.File;
import java.time.Instant;
import java.util.Arrays;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;

/** Explicit operator-triggered desk trial. */
final class FieldProbe {
    private static final class Frame {
        final byte[] nv21;
        final int width, height;
        final String stamp;
        Frame(byte[] bytes, int w, int h) {
            width = w;
            height = h;
            stamp = Instant.now().toString();
            nv21 = Arrays.copyOf(bytes, w * h * 3 / 2);
        }
    }

    static void run(Instrumentation runner, Bundle result) throws Exception {
        Context target = runner.getTargetContext();
        long h = Engine.openStore(target, new File(target.getNoBackupFilesDir(), "vision-hc"));
        ArrayBlockingQueue<Frame> queue = new ArrayBlockingQueue<>(1);
        AtomicBoolean requested = new AtomicBoolean();
        RokidCamera.Listener camera = new RokidCamera.Listener() {
            public void frame(byte[] bytes, int w, int height) {
                if (bytes != null && w >= 2 && height >= 2 && w <= 4096 && height <= 4096
                    && (w & 1) == 0 && (height & 1) == 0 && bytes.length >= (long) w * height * 3 / 2
                    && requested.compareAndSet(true, false)) {
                    queue.offer(new Frame(bytes, w, height));
                }
            }
            public void error(String ignored) {}
        };
        int phone = 0, cup = 0, both = 0, detected = 0;
        String start = Instant.now().toString(), first = "", last = "", lastObs = "", lastDetected = "";
        try {
            runner.runOnMainSync(() -> {
                LocalRelay.enter(target);
                RokidCamera.instance.start(target, camera);
            });
            long tick = SystemClock.elapsedRealtime();
            for (int i = 0; i < 16; i++) {
                SystemClock.sleep(Math.max(0, tick - SystemClock.elapsedRealtime()));
                requested.set(true);
                Frame f = queue.poll(i == 0 ? 9 : 3, TimeUnit.SECONDS);
                if (f == null) throw new IllegalStateException("live camera timeout");
                String observation = Engine.observe(h, f.nv21, f.width, f.height, f.stamp);
                if (i == 0) first = f.stamp;
                last = f.stamp;
                lastObs = observation;
                if (!"本帧未检出实体".equals(observation)) {
                    detected++;
                    lastDetected = observation;
                }
                boolean foundPhone = observation.contains("手机 ×"), foundCup = observation.contains("杯子 ×");
                if (foundPhone) phone++;
                if (foundCup) cup++;
                if (foundPhone && foundCup) both++;
                tick = Math.max(tick + 1000, SystemClock.elapsedRealtime());
            }
            result.putInt("field_generation", Engine.flush(h));
            result.putInt("frames", 16);
            result.putInt("detected_frames", detected);
            result.putInt("phone_frames", phone);
            result.putInt("cup_frames", cup);
            result.putInt("both_frames", both);
            result.putString("start_utc", start);
            result.putString("first_observation_utc", first);
            result.putString("last_observation_utc", last);
            result.putString("last_observation_text", lastObs);
            result.putString("last_detected_text", lastDetected);
        } finally {
            requested.set(false);
            runner.runOnMainSync(() -> {
                RokidCamera.instance.stop(camera);
                LocalRelay.leave();
            });
            try { Engine.flush(h); } finally { Engine.close(h); }
        }
    }
}
