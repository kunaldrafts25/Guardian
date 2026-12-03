package com.company.guardian

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.ContextCompat

class MainActivity : FlutterActivity() {

    companion object {
        private const val EMERGENCY_CHANNEL   = "com.guardian/emergency"
        private const val BATTERY_CHANNEL     = "com.guardian/battery"
        private const val SMS_CHANNEL         = "com.guardian/sms"
        private const val SERVICE_CHANNEL     = "com.guardian/service"
        private const val SIMULATED_CALL_CHANNEL = "com.guardian/simulated_call"
    }

    private var hardwarePanicCallback: (() -> Unit)? = null
    private var locationCallback: ((Double, Double, Float) -> Unit)? = null
    private var batteryHandler: BatteryHandler? = null
    private var simulatedRingtone: Ringtone? = null
    private val ringtoneHandler = Handler(Looper.getMainLooper())
    private val stopRingtone = Runnable { stopSimulatedRingtone() }

    // ─────────────────────────────────────────────────────
    // FlutterEngine setup — register all method channels
    // ─────────────────────────────────────────────────────

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        setupBatteryChannel(flutterEngine)
        setupSmsChannel(flutterEngine)
        setupServiceChannel(flutterEngine)

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, SIMULATED_CALL_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRinging" -> result.success(startSimulatedRingtone())
                "stopRinging" -> result.success(stopSimulatedRingtone())
                else -> result.notImplemented()
            }
        }
        val serviceChannel = MethodChannel(messenger, SERVICE_CHANNEL)
        val emergencyChannel = MethodChannel(messenger, EMERGENCY_CHANNEL)
        emergencyChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openDialer" -> result.success(openDialer(call.argument<String>("number")))
                "openSafetySettings" -> result.success(openSystemSettings())
                else -> result.notImplemented()
            }
        }
        locationCallback = { latitude, longitude, accuracy ->
            serviceChannel.invokeMethod(
                "onLocationUpdate",
                mapOf("latitude" to latitude, "longitude" to longitude, "accuracy" to accuracy)
            )
        }
        hardwarePanicCallback = { emergencyChannel.invokeMethod("onHardwarePanic", null) }
        SafetyForegroundService.onLocationUpdate = locationCallback
        SafetyForegroundService.onHardwarePanic = hardwarePanicCallback
    }

    private fun openSystemSettings(): Boolean {
        return try {
            startActivity(Intent(Settings.ACTION_SETTINGS))
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun openDialer(number: String?): Boolean {
        if (number == null || !number.matches(Regex("""(?:[0-9]{2,15}|\+[0-9]{7,15})"""))) return false
        return try {
            startActivity(Intent(Intent.ACTION_DIAL, Uri.fromParts("tel", number, null)))
            true
        } catch (_: ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
    }

    private fun startSimulatedRingtone(): Boolean {
        stopSimulatedRingtone()
        val audio = getSystemService(AudioManager::class.java) ?: return false
        if (!hasWindowFocus() || audio.ringerMode != AudioManager.RINGER_MODE_NORMAL) return false
        return try {
            val uri = RingtoneManager.getActualDefaultRingtoneUri(this, RingtoneManager.TYPE_RINGTONE)
                ?: return false
            val tone = RingtoneManager.getRingtone(this, uri) ?: return false
            tone.audioAttributes = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) tone.isLooping = true
            simulatedRingtone = tone
            tone.play()
            ringtoneHandler.postDelayed(stopRingtone, 30_000L)
            true
        } catch (_: RuntimeException) {
            stopSimulatedRingtone()
            false
        }
    }

    private fun stopSimulatedRingtone() {
        ringtoneHandler.removeCallbacks(stopRingtone)
        val tone = simulatedRingtone
        simulatedRingtone = null
        try {
            tone?.stop()
        } catch (_: RuntimeException) {
            // The platform audio service may have stopped or disconnected.
        }
    }

    // ─────────────────────────────────────────────────────
    // Battery Channel
    // ─────────────────────────────────────────────────────

    private fun setupBatteryChannel(flutterEngine: FlutterEngine) {
        batteryHandler = BatteryHandler(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, BATTERY_CHANNEL)
            .setMethodCallHandler { call, result ->
                batteryHandler?.handleMethodCall(call, result)
            }
    }

    // ─────────────────────────────────────────────────────
    // SMS Channel — automatic SmsManager (no user tap)
    // ─────────────────────────────────────────────────────

    private fun setupSmsChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SMS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "sendEmergencySms" -> {
                        val phone = call.argument<String>("phone") ?: ""
                        val message = call.argument<String>("message") ?: ""
                        SmsHelper.sendEmergencySms(applicationContext, phone, message) { sent ->
                            result.success(sent)
                        }
                    }
                    "hasSmsPermission" -> result.success(SmsHelper.hasSmsPermission(this))
                    else -> result.notImplemented()
                }
            }
    }

    // ─────────────────────────────────────────────────────
    // Service Channel — control SafetyForegroundService
    // ─────────────────────────────────────────────────────

    private fun setupServiceChannel(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SERVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startSafetyService" -> {
                        val permitted = checkPermission(Manifest.permission.ACCESS_FINE_LOCATION) ||
                            checkPermission(Manifest.permission.ACCESS_COARSE_LOCATION)
                        if (!permitted) {
                            result.success(false)
                        } else {
                            try {
                                SafetyForegroundService.start(this)
                                result.success(true)
                            } catch (error: RuntimeException) {
                                result.error("SERVICE_START_FAILED", "Monitoring could not start", null)
                            }
                        }
                    }
                    "stopSafetyService" -> {
                        SafetyForegroundService.stop(this)
                        result.success(true)
                    }
                    "isServiceRunning" -> result.success(SafetyForegroundService.isRunning)
                    "getLastLocation" -> {
                        val loc = SafetyForegroundService.lastKnownLocation
                        result.success(loc?.let {
                            mapOf("latitude" to it.latitude, "longitude" to it.longitude, "accuracy" to it.accuracy, "timestamp" to it.time)
                        })
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ─────────────────────────────────────────────────────
    // Permission helpers
    // ─────────────────────────────────────────────────────

    private fun checkPermission(permission: String) =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED



    // ─────────────────────────────────────────────────────
    // Lifecycle
    // ─────────────────────────────────────────────────────

    override fun onPause() {
        stopSimulatedRingtone()
        super.onPause()
    }

    override fun onDestroy() {
        stopSimulatedRingtone()
        if (SafetyForegroundService.onHardwarePanic === hardwarePanicCallback) {
            SafetyForegroundService.onHardwarePanic = null
        }
        if (SafetyForegroundService.onLocationUpdate === locationCallback) {
            SafetyForegroundService.onLocationUpdate = null
        }
        batteryHandler = null
        super.onDestroy()
    }
}
