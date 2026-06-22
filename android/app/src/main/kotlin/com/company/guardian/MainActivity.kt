package com.company.guardian

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat

class MainActivity : FlutterActivity() {

    companion object {
        private const val EMERGENCY_CHANNEL   = "com.guardian/emergency"
        private const val BATTERY_CHANNEL     = "com.guardian/battery"
        private const val SMS_CHANNEL         = "com.guardian/sms"
        private const val SERVICE_CHANNEL     = "com.guardian/service"
    }

    private var hardwarePanicCallback: (() -> Unit)? = null
    private var locationCallback: ((Double, Double, Float) -> Unit)? = null
    private var batteryHandler: BatteryHandler? = null

    // ─────────────────────────────────────────────────────
    // FlutterEngine setup — register all method channels
    // ─────────────────────────────────────────────────────

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        setupBatteryChannel(flutterEngine)
        setupSmsChannel(flutterEngine)
        setupServiceChannel(flutterEngine)

        val messenger = flutterEngine.dartExecutor.binaryMessenger
        val serviceChannel = MethodChannel(messenger, SERVICE_CHANNEL)
        val emergencyChannel = MethodChannel(messenger, EMERGENCY_CHANNEL)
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

    override fun onDestroy() {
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
