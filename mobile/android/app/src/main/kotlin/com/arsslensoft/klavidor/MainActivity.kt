package com.arsslensoft.klavidor

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.view.WindowManager
import com.arsslensoft.klavidor.autofill.AutofillChannel
import com.arsslensoft.klavidor.browserauth.BrowserAuthChannel
import com.arsslensoft.klavidor.engine.KemlockEngine
import com.arsslensoft.klavidor.engine.SharedEngineActivity
import com.arsslensoft.klavidor.platformpasskey.PlatformPasskeyChannel
import com.arsslensoft.klavidor.securitykey.SecurityKeyChannel
import com.arsslensoft.klavidor.unlock.UnlockKeyChannel
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// A FlutterFragmentActivity, which local_auth and biometric unlock's channel need to show the biometric prompt.
class MainActivity : FlutterFragmentActivity() {
    private val shared = SharedEngineActivity(this)
    private var browserAuth: BrowserAuthChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // The process's one engine, which the mail provider's service shares (KemlockEngine)
        val channels = KemlockEngine.channels(this)
        super.onCreate(savedInstanceState)
        // Keeps codes and secrets out of screenshots, screen recordings and the recent-apps preview,
        // as the Capacitor app's MainActivity did.
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        ObscuredTouches.refuse(this)
        // Handle cold-start / activity-recreation SSO redirects (state-checked and one-shot)
        val started = intent
        if (started != null && !ShareIntent.reopened(started.flags)) {
            val data = started.data?.toString()
            val consumedBySso = data != null && BrowserAuthChannel.arrived(data)
            // A recreated activity's link and share were handed over when it was first made
            if (savedInstanceState == null) {
                if (data != null && !consumedBySso) channels.links.opened(data)
                channels.share.opened(started)
            }
        }
    }

    override fun getCachedEngineId(): String = KemlockEngine.ID

    // Flutter reads both of these from the intent's extras, which any app that starts this screen
    // writes. The engine is the process's, and the open vault with it: no intent ends it.
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun getBackgroundMode(): BackgroundMode = BackgroundMode.opaque

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        AutofillChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        UnlockKeyChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        browserAuth = BrowserAuthChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        PlatformPasskeyChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        SecurityKeyChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        // This app's page in the phone's settings, and nothing else: the call takes no argument
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kemlock/app_settings").setMethodCallHandler { call, result ->
            if (call.method != "open") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            try {
                startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null)))
                result.success(true)
            } catch (_: ActivityNotFoundException) {
                result.success(false)
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        shared.released(flutterEngine)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onStart() {
        super.onStart()
        shared.onStart()
    }

    override fun onDestroy() {
        // Closed for good, with Back or from the recent apps: the engine stays, so Dart is told
        if (isFinishing) KemlockEngine.channels(this).closed()
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val channels = KemlockEngine.channels(this)
        intent.data?.let { channels.links.arrived(it.toString()) }
        // The SSO redirect goes to the sign-in that waits for it, and only one carrying its state
        intent.data?.let { browserAuth?.arrived(it.toString()) }
        channels.share.arrived(intent)
    }
}
