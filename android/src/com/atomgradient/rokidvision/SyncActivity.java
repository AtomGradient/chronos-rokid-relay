// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.app.Activity;
import android.os.Bundle;
import android.view.Gravity;
import android.widget.TextView;

/** Allows the last committed wearing session to sync while the camera is closed. */
public final class SyncActivity extends Activity {
    @Override
    public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        TextView view = new TextView(this);
        view.setGravity(Gravity.CENTER);
        view.setTextSize(22);
        view.setText("眼镜记忆同步 (Chronos v0.6.17)\n相机已关闭 · Portable Bundle 就绪");
        setContentView(view);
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
}
