// SPDX-License-Identifier: Apache-2.0
// Copyright (c) 2026 AtomGradient. All rights reserved.

package com.atomgradient.rokidvision;

import android.app.Activity;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattServer;
import android.bluetooth.BluetoothGattServerCallback;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothManager;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertiseSettings;
import android.bluetooth.le.BluetoothLeAdvertiser;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.os.Build;
import android.os.FileObserver;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.ParcelUuid;
import android.util.Log;

import java.io.File;
import java.net.Inet4Address;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Set;
import java.util.UUID;

/** Serves paired Portable Bundle sync while the camera can be stopped and the display can sleep. */
public final class PeerSyncService extends Service {
    private static final String CHANNEL = "rokid-peer-sync";
    private static final String TAG = "FieldVisionPeer";
    private static final UUID ENDPOINT = UUID.fromString("bd96bb20-64da-4632-96da-3e56f53f9fd7");
    private static final UUID CCC = UUID.fromString("00002902-0000-1000-8000-00805f9b34fb");

    private final Handler main = new Handler(Looper.getMainLooper());
    private final Set<BluetoothDevice> clients = new HashSet<>();
    private UUID id;
    private BluetoothManager bluetooth;
    private BluetoothGattServer server;
    private BluetoothGattCharacteristic endpoint;
    private BluetoothLeAdvertiser advertiser;
    private boolean advertising, ready, closed, relayEntered, networkRegistered, radioRegistered;
    private byte[] address;
    private Network activeWifi;
    private FileObserver checkpoints;
    private Notification syncNotification;

    static boolean paired(Context c) {
        return LocalRelay.readPairedReceiverPubkey(c) != null;
    }

    static void ensure(Context c) {
        if (paired(c)) {
            c.startForegroundService(new Intent(c, PeerSyncService.class));
        }
    }

    static void fromActivity(Activity a) {
        ensure(a);
        if (Build.VERSION.SDK_INT >= 31 && paired(a)
            && a.checkSelfPermission("android.permission.BLUETOOTH_ADVERTISE") != PackageManager.PERMISSION_GRANTED
            && !a.getPreferences(0).getBoolean("peer_nearby_asked", false)) {
            a.getPreferences(0).edit().putBoolean("peer_nearby_asked", true).apply();
            a.requestPermissions(
                new String[]{"android.permission.BLUETOOTH_ADVERTISE", "android.permission.BLUETOOTH_CONNECT"},
                4783
            );
        }
    }

    public static final class Boot extends BroadcastReceiver {
        @Override
        public void onReceive(Context c, Intent i) {
            if (Intent.ACTION_BOOT_COMPLETED.equals(i.getAction())
                || Intent.ACTION_MY_PACKAGE_REPLACED.equals(i.getAction())) {
                ensure(c);
            }
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        NotificationManager notifications = getSystemService(NotificationManager.class);
        notifications.createNotificationChannel(
            new NotificationChannel(CHANNEL, "眼镜记忆同步", NotificationManager.IMPORTANCE_LOW)
        );
        syncNotification = new Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.stat_notify_sync)
            .setContentTitle("视野记忆")
            .setContentText("已就绪，热点可用时加密同步 Portable Bundle 到配对的 iPhone")
            .setOnlyAlertOnce(true)
            .setOngoing(true)
            .build();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        startForeground(4783, syncNotification);
        if (!relayEntered && !openPairedRelay()) {
            stopSelf(startId);
            return START_NOT_STICKY;
        }
        openGatt();
        return START_STICKY;
    }

    private boolean openPairedRelay() {
        try {
            String pubkey = LocalRelay.readPairedReceiverPubkey(this);
            if (pubkey == null) return false;
            MessageDigest digest = MessageDigest.getInstance("SHA-256");
            digest.update("rokid.wifi.wake.v1".getBytes(StandardCharsets.UTF_8));
            ByteBuffer hash = ByteBuffer.wrap(digest.digest(pubkey.getBytes(StandardCharsets.UTF_8)));
            id = new UUID(hash.getLong(), hash.getLong());
        } catch (Exception e) {
            return false;
        }
        LocalRelay.enter(this);
        relayEntered = true;
        bluetooth = getSystemService(BluetoothManager.class);
        registerReceiver(radio, new IntentFilter(BluetoothAdapter.ACTION_STATE_CHANGED));
        radioRegistered = true;
        getSystemService(ConnectivityManager.class).registerNetworkCallback(
            new NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
            connectivity,
            main
        );
        networkRegistered = true;
        File dir = new File(getNoBackupFilesDir(), "vision-hc");
        if (dir.isDirectory() || dir.mkdirs()) {
            checkpoints = new FileObserver(dir, FileObserver.MOVED_TO | FileObserver.CLOSE_WRITE) {
                @Override
                public void onEvent(int event, String name) {
                    if ("generation_manifest.json".equals(name)) {
                        main.post(PeerSyncService.this::notifyPhone);
                    }
                }
            };
            checkpoints.startWatching();
        }
        return true;
    }

    private final BroadcastReceiver radio = new BroadcastReceiver() {
        @Override
        public void onReceive(Context c, Intent i) {
            int state = i.getIntExtra(BluetoothAdapter.EXTRA_STATE, BluetoothAdapter.STATE_OFF);
            if (state == BluetoothAdapter.STATE_ON) openGatt();
            if (state == BluetoothAdapter.STATE_OFF) closeGatt();
        }
    };

    private final ConnectivityManager.NetworkCallback connectivity = new ConnectivityManager.NetworkCallback() {
        @Override
        public void onLinkPropertiesChanged(Network n, LinkProperties p) {
            for (LinkAddress a : p.getLinkAddresses()) {
                if (a.getAddress() instanceof Inet4Address) {
                    byte[] next = a.getAddress().getAddress();
                    boolean changed = !Arrays.equals(address, next) || !n.equals(activeWifi);
                    activeWifi = n;
                    address = next;
                    openGatt();
                    advertise();
                    if (changed) notifyPhone();
                    return;
                }
            }
            if (n.equals(activeWifi)) onLost(n);
        }

        @Override
        public void onLost(Network n) {
            if (n.equals(activeWifi)) {
                activeWifi = null;
                address = null;
                stopAdvertising();
            }
        }
    };

    private void openGatt() {
        if (closed || id == null || server != null || bluetooth == null) return;
        if (Build.VERSION.SDK_INT >= 31
            && (checkSelfPermission("android.permission.BLUETOOTH_ADVERTISE") != PackageManager.PERMISSION_GRANTED
                || checkSelfPermission("android.permission.BLUETOOTH_CONNECT") != PackageManager.PERMISSION_GRANTED)) {
            return;
        }
        try {
            BluetoothAdapter adapter = bluetooth.getAdapter();
            if (adapter == null || !adapter.isEnabled()) return;
            advertiser = adapter.getBluetoothLeAdvertiser();
            if (advertiser == null) {
                Log.i(TAG, "accessory_advertiser_unavailable");
                return;
            }
            server = bluetooth.openGattServer(this, callbacks);
            if (server == null) return;
            BluetoothGattService service = new BluetoothGattService(id, BluetoothGattService.SERVICE_TYPE_PRIMARY);
            endpoint = new BluetoothGattCharacteristic(
                ENDPOINT,
                BluetoothGattCharacteristic.PROPERTY_READ | BluetoothGattCharacteristic.PROPERTY_NOTIFY,
                BluetoothGattCharacteristic.PERMISSION_READ
            );
            endpoint.addDescriptor(
                new BluetoothGattDescriptor(CCC, BluetoothGattDescriptor.PERMISSION_READ | BluetoothGattDescriptor.PERMISSION_WRITE)
            );
            service.addCharacteristic(endpoint);
            if (!server.addService(service)) closeGatt();
        } catch (RuntimeException e) {
            Log.w(TAG, "accessory_init " + e.getClass().getSimpleName());
            closeGatt();
        }
    }

    private final AdvertiseCallback ad = new AdvertiseCallback() {
        @Override
        public void onStartSuccess(AdvertiseSettings s) {
            Log.i(TAG, "accessory_advertising");
        }

        @Override
        public void onStartFailure(int code) {
            main.post(() -> {
                advertising = false;
                Log.w(TAG, "accessory_ad_failed " + code);
            });
        }
    };

    private void advertise() {
        if (closed || !ready || address == null || advertising || advertiser == null) return;
        try {
            advertising = true;
            advertiser.startAdvertising(
                new AdvertiseSettings.Builder()
                    .setConnectable(true)
                    .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_POWER)
                    .build(),
                new AdvertiseData.Builder().addServiceUuid(new ParcelUuid(id)).build(),
                ad
            );
        } catch (RuntimeException e) {
            advertising = false;
            Log.w(TAG, "accessory_ad_unavailable");
        }
    }

    private void stopAdvertising() {
        if (advertising && advertiser != null) {
            try {
                advertiser.stopAdvertising(ad);
            } catch (RuntimeException ignored) {
            }
        }
        advertising = false;
    }

    private void notifyPhone() {
        if (closed || address == null || endpoint == null || server == null) return;
        endpoint.setValue(address);
        for (BluetoothDevice client : clients) {
            try {
                server.notifyCharacteristicChanged(client, endpoint, false);
            } catch (RuntimeException ignored) {
            }
        }
    }

    private void reply(BluetoothDevice device, int request, int status, int offset, byte[] value) {
        if (server != null) {
            try {
                server.sendResponse(device, request, status, offset, value);
            } catch (RuntimeException ignored) {
            }
        }
    }

    private final BluetoothGattServerCallback callbacks = new BluetoothGattServerCallback() {
        @Override
        public void onServiceAdded(int status, BluetoothGattService service) {
            main.post(() -> {
                if (server == null || !id.equals(service.getUuid())) return;
                ready = (status == BluetoothGatt.GATT_SUCCESS);
                advertise();
            });
        }

        @Override
        public void onConnectionStateChange(BluetoothDevice d, int status, int next) {
            if (next == BluetoothProfile.STATE_DISCONNECTED) {
                main.post(() -> clients.remove(d));
            }
        }

        @Override
        public void onCharacteristicReadRequest(BluetoothDevice d, int req, int off, BluetoothGattCharacteristic ch) {
            main.post(() -> {
                byte[] signal = address;
                if (!ch.getUuid().equals(ENDPOINT) || signal == null || off > signal.length) {
                    reply(d, req, BluetoothGatt.GATT_FAILURE, off, null);
                } else {
                    reply(d, req, BluetoothGatt.GATT_SUCCESS, off, Arrays.copyOfRange(signal, off, signal.length));
                }
            });
        }

        @Override
        public void onDescriptorReadRequest(BluetoothDevice d, int req, int off, BluetoothGattDescriptor desc) {
            main.post(() -> reply(
                d,
                req,
                off == 0 ? BluetoothGatt.GATT_SUCCESS : BluetoothGatt.GATT_INVALID_OFFSET,
                off,
                clients.contains(d) ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                                    : BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
            ));
        }

        @Override
        public void onDescriptorWriteRequest(
            BluetoothDevice d,
            int req,
            BluetoothGattDescriptor desc,
            boolean prepared,
            boolean respond,
            int off,
            byte[] value
        ) {
            main.post(() -> {
                int status = BluetoothGatt.GATT_FAILURE;
                boolean newlySubscribed = false;
                if (CCC.equals(desc.getUuid()) && !prepared && off == 0) {
                    if (Arrays.equals(value, BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE)) {
                        clients.add(d);
                        status = BluetoothGatt.GATT_SUCCESS;
                        newlySubscribed = true;
                        Log.i(TAG, "accessory_subscribed");
                    } else if (Arrays.equals(value, BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE)) {
                        clients.remove(d);
                        status = BluetoothGatt.GATT_SUCCESS;
                    }
                }
                if (respond) reply(d, req, status, off, null);
                if (newlySubscribed && address != null) notifyPhone();
            });
        }
    };

    private void closeGatt() {
        stopAdvertising();
        ready = false;
        clients.clear();
        if (server != null) {
            try {
                server.close();
            } catch (RuntimeException ignored) {
            }
        }
        server = null;
        endpoint = null;
        advertiser = null;
    }

    @Override
    public void onDestroy() {
        closed = true;
        if (checkpoints != null) checkpoints.stopWatching();
        if (networkRegistered) getSystemService(ConnectivityManager.class).unregisterNetworkCallback(connectivity);
        if (radioRegistered) unregisterReceiver(radio);
        closeGatt();
        if (relayEntered) LocalRelay.leave();
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent i) {
        return null;
    }
}
