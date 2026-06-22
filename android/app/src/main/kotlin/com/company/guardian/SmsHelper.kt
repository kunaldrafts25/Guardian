package com.company.guardian

import android.Manifest
import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.telephony.SmsManager
import android.telephony.SubscriptionManager
import androidx.core.content.ContextCompat
import java.util.UUID

object SmsHelper {
    fun hasSmsPermission(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.SEND_SMS) ==
            PackageManager.PERMISSION_GRANTED

    @Suppress("DEPRECATION")
    private fun smsManager(context: Context): SmsManager? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return SmsManager.getDefault()
        val subscription = SubscriptionManager.getDefaultSmsSubscriptionId()
        if (subscription == SubscriptionManager.INVALID_SUBSCRIPTION_ID) return null
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            context.getSystemService(SmsManager::class.java)?.createForSubscriptionId(subscription)
        } else {
            SmsManager.getSmsManagerForSubscriptionId(subscription)
        }
    }

    fun sendEmergencySms(
        context: Context,
        rawPhone: String,
        message: String,
        onComplete: (Boolean?) -> Unit
    ) {
        val phone = rawPhone.replace(Regex("[ .()\\u00A0\\u202F-]"), "")
        if (!hasSmsPermission(context) || !phone.matches(Regex("\\+?[0-9]{3,15}")) || message.isBlank()) {
            onComplete(false)
            return
        }

        val manager = runCatching { smsManager(context) }.getOrNull()
        if (manager == null) {
            onComplete(false)
            return
        }
        val parts = runCatching { manager.divideMessage(message) }.getOrNull()
        if (parts.isNullOrEmpty()) {
            onComplete(false)
            return
        }
        val action = "${context.packageName}.SMS_SENT.${UUID.randomUUID()}"
        val handler = Handler(Looper.getMainLooper())
        val pendingIntents = ArrayList<PendingIntent>()
        var sentParts = 0
        var remaining = parts.size
        var finished = false
        var receiver: BroadcastReceiver? = null
        fun finish(result: Boolean?) {
            if (finished) return
            finished = true
            handler.removeCallbacksAndMessages(null)
            receiver?.let { runCatching { context.unregisterReceiver(it) } }
            pendingIntents.forEach { it.cancel() }
            onComplete(result)
        }
        val timeout = Runnable { finish(null) }

        val listener = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                if (resultCode == Activity.RESULT_OK) sentParts++
                remaining--
                if (remaining == 0) {
                    finish(when (sentParts) {
                        0 -> false
                        parts.size -> true
                        else -> null
                    })
                }
            }
        }
        try {
            ContextCompat.registerReceiver(context, listener, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
            receiver = listener
            for (index in parts.indices) {
                val intent = Intent(action).setPackage(context.packageName)
                pendingIntents.add(PendingIntent.getBroadcast(
                    context, index, intent, PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE
                ))
            }
            handler.postDelayed(timeout, 12_000)
            if (parts.size == 1) {
                manager.sendTextMessage(phone, null, parts[0], pendingIntents[0], null)
            } else {
                manager.sendMultipartTextMessage(phone, null, parts, pendingIntents, null)
            }
        } catch (error: Exception) {
            finish(false)
        }
    }
}
