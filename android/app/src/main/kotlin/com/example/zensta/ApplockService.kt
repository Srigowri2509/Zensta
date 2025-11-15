package com.example.zensta  // <-- keep your actual package here

import android.accessibilityservice.AccessibilityService
import android.content.Context
import android.content.Intent
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.view.LayoutInflater
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.widget.Button
import android.widget.TextView
import java.lang.Runnable

class AppLockService : AccessibilityService() {

    private var overlayView: android.view.View? = null
    private var windowManager: WindowManager? = null
    private val handler = Handler(Looper.getMainLooper())

    // Poll runnable - used to periodically check lock state while user is inside a protected app
    private var pollRunnable: Runnable? = null
    private var pollingPackage: String? = null

    override fun onServiceConnected() {
        super.onServiceConnected()
        windowManager = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        Log.d("AppLockService", "Service connected")
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            val packageName = event.packageName?.toString() ?: return

            // Check lock for the package
            checkLockForPackage(packageName)

            // If the package has focus and is potentially protected -> start polling
            startPollingForPackage(packageName)
        }
    }

    override fun onInterrupt() {
        removeOverlay()
        stopPolling()
    }

    override fun onDestroy() {
        super.onDestroy()
        removeOverlay()
        stopPolling()
    }

    private fun checkLockForPackage(packageName: String) {
        // Read the same SharedPreferences file that Flutter uses
        // Flutter uses "FlutterSharedPreferences" file and prefixes keys with "flutter."
        val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

        // NOTE: keys stored by Flutter SharedPreferences plugin are prefixed by "flutter."
        // But the value we wrote from Flutter was 'lock_<packageName>' in the plugin;
        // the SharedPreferences key will appear as "flutter.lock_<package>".
        val lockKey = "flutter.lock_$packageName" // match what SharedPreferences stores when Flutter sets 'lock_<packageName>'
        val msgKey = "flutter.msg_$packageName"

        val lockedUntilStr = prefs.getString(lockKey, null)
        Log.d("AppLockService", "Checking lock for $packageName -> $lockKey = $lockedUntilStr")

        if (lockedUntilStr == null) {
            // No lock set -> unlocked
            Log.d("AppLockService", "No lock found for $packageName")
            return
        }

        val lockedUntil = lockedUntilStr.toLongOrNull()
        if (lockedUntil == null) {
            Log.d("AppLockService", "Invalid lock timestamp for $packageName: $lockedUntilStr")
            return
        }

        val now = System.currentTimeMillis()
        val isLocked = now < lockedUntil

        Log.d("AppLockService", "Lock check: now=$now lockedUntil=$lockedUntil isLocked=$isLocked")

        if (isLocked) {
            // App is locked — show overlay and send user to home
            val customMessage = prefs.getString(msgKey, null)
            showLockOverlay(packageName, lockedUntil, customMessage)
            goHome()
        } else {
            // Unlocked: ensure overlay removed
            Log.d("AppLockService", "App $packageName is unlocked")
            removeOverlay()
        }
    }

    // Start a lightweight poll while a protected app is in foreground.
    // Purpose: detect the exact moment the temp unlock expires and re-lock immediately.
    private fun startPollingForPackage(packageName: String) {
        // If already polling the same package, ignore
        if (pollingPackage == packageName && pollRunnable != null) return

        stopPolling()

        pollingPackage = packageName
        pollRunnable = object : Runnable {
            override fun run() {
                try {
                    // Check lock state for pollingPackage
                    val prefs = getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                    val lockKey = "flutter.lock_$packageName"
                    val lockedUntilStr = prefs.getString(lockKey, null)
                    val lockedUntil = lockedUntilStr?.toLongOrNull()
                    val now = System.currentTimeMillis()

                    // If a valid future timestamp exists -> app should be locked now
                    if (lockedUntil != null && now < lockedUntil) {
                        Log.d("AppLockService", "Polling detected lock for $packageName. Now re-locking.")
                        val msgKey = "flutter.msg_$packageName"
                        val msg = prefs.getString(msgKey, null)
                        showLockOverlay(packageName, lockedUntil, msg)
                        goHome()
                        // Stop polling after locking
                        stopPolling()
                        return
                    }
                } catch (t: Throwable) {
                    Log.w("AppLockService", "Polling error: ${t.message}")
                }
                // Re-run after 1s if still polling
                handler.postDelayed(this, 1000)
            }
        }

        handler.post(pollRunnable!!)
    }

    private fun stopPolling() {
        pollRunnable?.let { handler.removeCallbacks(it) }
        pollRunnable = null
        pollingPackage = null
    }

    private fun goHome() {
        val homeIntent = Intent(Intent.ACTION_MAIN)
        homeIntent.addCategory(Intent.CATEGORY_HOME)
        homeIntent.flags = Intent.FLAG_ACTIVITY_NEW_TASK
        startActivity(homeIntent)
    }

    private fun showLockOverlay(packageName: String, lockedUntil: Long, customMessage: String?) {
        removeOverlay()

        val layoutInflater = getSystemService(Context.LAYOUT_INFLATER_SERVICE) as LayoutInflater
        // Inflate your existing overlay layout resource (R.layout.lock_overlay)
        overlayView = layoutInflater.inflate(R.layout.lock_overlay, null)

        val params = WindowManager.LayoutParams(
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.MATCH_PARENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
            PixelFormat.TRANSLUCENT
        )

        params.gravity = Gravity.CENTER

        // Set message
        val messageText = overlayView?.findViewById<TextView>(R.id.lock_message)
        val defaultMessage = "This app is locked. Stay focused! ✨"

        if (customMessage != null && customMessage.isNotEmpty()) {
            messageText?.text = customMessage
        } else {
            messageText?.text = defaultMessage
        }

        // Close button with smooth animation (if you allow manual close)
        val closeButton = overlayView?.findViewById<Button>(R.id.close_button)
        closeButton?.setOnClickListener {
            removeOverlaySmooth()
        }

        try {
            windowManager?.addView(overlayView, params)
        } catch (e: Exception) {
            Log.w("AppLockService", "Failed to add overlay view: ${e.message}")
        }

        // Smooth fade-in animation
        overlayView?.alpha = 0f
        overlayView?.animate()
            ?.alpha(1f)
            ?.setDuration(300)
            ?.setInterpolator(android.view.animation.DecelerateInterpolator())
            ?.start()

        // Auto-remove after a short time if you want: keep to your existing behavior
        overlayView?.postDelayed({
            removeOverlaySmooth()
        }, 3000)
    }

    private fun removeOverlaySmooth() {
        if (overlayView != null) {
            overlayView?.animate()
                ?.alpha(0f)
                ?.setDuration(200)
                ?.setInterpolator(android.view.animation.AccelerateInterpolator())
                ?.withEndAction {
                    removeOverlay()
                }
                ?.start()
        }
    }

    private fun removeOverlay() {
        try {
            if (overlayView != null) {
                windowManager?.removeView(overlayView)
                overlayView = null
            }
        } catch (e: Exception) {
            Log.w("AppLockService", "Error removing overlay: ${e.message}")
            overlayView = null
        }
    }
}
