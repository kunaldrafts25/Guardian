package com.company.guardian

import android.app.*
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.net.Uri
import android.os.*
import android.util.Log
import androidx.core.app.NotificationCompat

/**
 * Guardian — SafetyForegroundService
 *
 * A persistent Android Foreground Service that:
 * Tracks screen changes and recent location fixes while the Guardian task is alive.
 */
class SafetyForegroundService : Service() {

    companion object {
        private const val TAG = "Guardian.ForegroundService"
        const val CHANNEL_ID = "guardian_safety_channel"
        const val NOTIFICATION_ID = 1001
        const val ACTION_START = "com.guardian.START_SAFETY"
        private const val MAX_CACHED_FIX_AGE_MS = 15 * 60 * 1000L

        // Static last-known location — readable from anywhere without binding
        @Volatile
        var lastKnownLocation: Location? = null
            private set

        @Volatile
        var isRunning: Boolean = false
            private set

        // Callback registered by Flutter method channel
        var onLocationUpdate: ((Double, Double, Float) -> Unit)? = null
        var onHardwarePanic: (() -> Unit)? = null

        fun start(context: Context) {
            val intent = Intent(context, SafetyForegroundService::class.java)
                .apply { action = ACTION_START }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(
                Intent(context, SafetyForegroundService::class.java)
            )
        }
    }

    private lateinit var locationManager: LocationManager
    private var locationListener: LocationListener? = null
    private var screenStateReceiver: BroadcastReceiver? = null

    // ───────────────────────────────────────────────────────────────
    // Lifecycle
    // ───────────────────────────────────────────────────────────────

    override fun onCreate() {
        super.onCreate()
        Log.i(TAG, "SafetyForegroundService created")
        locationManager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != ACTION_START) {
            stopSelf()
            return START_NOT_STICKY
        }

        // Start as foreground with persistent notification
        try {
            startForegroundWithNotification()
            if (screenStateReceiver == null) registerScreenStateReceiver()
        } catch (error: RuntimeException) {
            Log.w(TAG, "Monitoring could not start", error)
            stopSelf()
            return START_NOT_STICKY
        }
        if (locationListener == null) startLocationTracking()
        isRunning = true

        Log.i(TAG, "SafetyForegroundService started — location tracking and power-button panic detection active")

        return START_NOT_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        lastKnownLocation = null
        stopLocationTracking()
        unregisterScreenStateReceiver()
        Log.i(TAG, "SafetyForegroundService destroyed")
        super.onDestroy()
    }

    private fun registerScreenStateReceiver() {
        val powerManager = getSystemService(POWER_SERVICE) as PowerManager
        val gesture = ScreenSosGesture(powerManager.isInteractive)
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                if (!isRunning) return
                val isInteractive = when (intent?.action) {
                    Intent.ACTION_SCREEN_ON -> true
                    Intent.ACTION_SCREEN_OFF -> false
                    else -> return
                }
                if (gesture.onScreenStateChanged(isInteractive, SystemClock.elapsedRealtime())) {
                    onHardwarePanic?.invoke()
                }
            }
        }
        registerReceiver(receiver, filter)
        screenStateReceiver = receiver
    }

    private fun unregisterScreenStateReceiver() {
        screenStateReceiver?.let {
            try {
                unregisterReceiver(it)
            } catch (e: Exception) {
                Log.e(TAG, "Failed to unregister ScreenStateReceiver: ${e.message}")
            }
            screenStateReceiver = null
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    // ───────────────────────────────────────────────────────────────
    // Foreground Notification

    // ───────────────────────────────────────────────────────────────

    private fun startForegroundWithNotification() {
        val notification = buildNotification()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(): Notification {
        val tapIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val tapPending = PendingIntent.getActivity(
            this, 0, tapIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val sosIntent = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_VIEW
            data = Uri.parse("guardian://emergency/emergency")
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val sosPending = PendingIntent.getActivity(
            this, 1, sosIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Guardian monitoring is on")
            .setContentText("Open Guardian for SOS")
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(tapPending)
            .addAction(
                android.R.drawable.ic_dialog_alert,
                "SOS",
                sosPending
            )
            .build()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Guardian Safety Monitoring",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Keeps Guardian running in the background to protect you"
                setShowBadge(false)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(channel)
        }
    }

    // ───────────────────────────────────────────────────────────────
    // Location Tracking — uses ALL providers for best coverage
    // ───────────────────────────────────────────────────────────────

    private fun startLocationTracking() {
        locationListener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                if (locationListener !== this || !location.hasAccuracy() ||
                    !location.accuracy.isFinite() || location.accuracy <= 0) return
                val previous = lastKnownLocation
                if (previous != null && location.elapsedRealtimeNanos < previous.elapsedRealtimeNanos) return
                lastKnownLocation = location
                onLocationUpdate?.invoke(location.latitude, location.longitude, location.accuracy)
                Log.d(TAG, "Location updated (accuracy: ${location.accuracy}m)")
            }

            @Deprecated("Deprecated in API 29")
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}

            override fun onProviderEnabled(provider: String) = Unit

            override fun onProviderDisabled(provider: String) {
                if (locationListener === this && lastKnownLocation?.provider == provider) {
                    lastKnownLocation = null
                }
            }
        }

        val listener = checkNotNull(locationListener)
        lastKnownLocation = listOfNotNull(
            subscribeToProvider(LocationManager.GPS_PROVIDER, 10_000L, 10f, listener),
            subscribeToProvider(LocationManager.NETWORK_PROVIDER, 5_000L, 5f, listener),
        ).maxWithOrNull(compareBy<Location> { it.elapsedRealtimeNanos }.thenByDescending { it.accuracy })
    }

    private fun subscribeToProvider(
        provider: String,
        intervalMs: Long,
        minimumMeters: Float,
        listener: LocationListener,
    ): Location? {
        return try {
            if (!locationManager.isProviderEnabled(provider)) return null
            locationManager.requestLocationUpdates(
                provider, intervalMs, minimumMeters, listener, Looper.getMainLooper(),
            )
            locationManager.getLastKnownLocation(provider)?.takeIf { fix ->
                val ageNanos = SystemClock.elapsedRealtimeNanos() - fix.elapsedRealtimeNanos
                ageNanos in 0..(MAX_CACHED_FIX_AGE_MS * 1_000_000L) &&
                    fix.hasAccuracy() && fix.accuracy.isFinite() && fix.accuracy > 0
            }
        } catch (error: RuntimeException) {
            Log.w(TAG, "Location provider unavailable: $provider", error)
            null
        }
    }

    private fun stopLocationTracking() {
        locationListener?.let {
            locationListener = null
            try {
                locationManager.removeUpdates(it)
            } catch (error: SecurityException) {
                Log.w(TAG, "Location permission was removed", error)
            }
        }
    }
}
