package dev.loopchat.loopchat

import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothAdapter
import android.content.Intent
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import android.os.Build
import android.net.Uri
import android.provider.Settings
import androidx.core.content.FileProvider
import java.io.File
import java.security.MessageDigest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import com.google.firebase.FirebaseApp
import com.google.firebase.messaging.FirebaseMessaging
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities

class MainActivity : FlutterActivity() {
    private var callBridge: LoopCallBridge? = null
    private val documents by lazy { DocumentExport(this) }
    private var enableResult: MethodChannel.Result? = null
    private val enableRequestCode = 0x4c03
    private var multicastLock: WifiManager.MulticastLock? = null
    private var pushChannel: MethodChannel? = null
    private var networkCallback: ConnectivityManager.NetworkCallback? = null
    private var lastNetwork: Network? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine? = LoopEngine.cached()
    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        LoopEngine.remember(flutterEngine)
        callBridge = LoopCallBridge(this, MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.loopchat/calls"))
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.loopchat/documents").setMethodCallHandler { call, result -> documents.handle(call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.loopchat/sharing").setMethodCallHandler { call, result ->
            if (call.method == "videoFrames") { ExpressionFrames.handle(this, call, result); return@setMethodCallHandler }
            if (call.method == "availableStorage") { result.success(android.os.StatFs(filesDir.absolutePath).availableBytes); return@setMethodCallHandler }
            if (call.method != "openLink") { result.notImplemented(); return@setMethodCallHandler }
            val address = call.argument<String>("url") ?: ""
            val uri = Uri.parse(address)
            if (address.length > 4096 || uri.scheme !in listOf("http", "https") || uri.host.isNullOrEmpty() || uri.userInfo != null) {
                result.error("link", "Unsupported link", null); return@setMethodCallHandler
            }
            try { startActivity(Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)); result.success(null) }
            catch (_: Exception) { result.error("link", "Could not open this link", null) }
        }
        pushChannel = LoopPushBridge.install(this, flutterEngine) { pushLaunch(intent) }
        LoopBackgroundService.foregroundChannel = pushChannel
        val connectivity = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        networkCallback = object : ConnectivityManager.NetworkCallback() {
            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                if (!capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) || lastNetwork == network) return
                lastNetwork = network
                runOnUiThread { pushChannel?.invokeMethod("networkRecovered", null) }
            }
            override fun onLost(network: Network) { if (lastNetwork == network) lastNetwork = null }
        }
        try { connectivity.registerDefaultNetworkCallback(networkCallback!!) } catch (_: Exception) { networkCallback = null }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.loopchat/updates")
            .setMethodCallHandler { call, result ->
                if (call.method == "info") {
                    try {
                        @Suppress("DEPRECATION")
                        val info = packageManager.getPackageInfo(packageName, 0)
                        val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode.toInt() else info.versionCode
                        val abi = when (code / 1000) {
                            1 -> "armeabi-v7a"
                            2 -> "arm64-v8a"
                            else -> Build.SUPPORTED_ABIS.firstOrNull { it == "arm64-v8a" || it == "armeabi-v7a" }
                        }
                        result.success(mapOf("versionCode" to code, "abi" to abi, "version" to info.versionName))
                    } catch (_: Exception) { result.error("update", "Could not inspect this app", null) }
                    return@setMethodCallHandler
                }
                if (call.method != "install") { result.notImplemented(); return@setMethodCallHandler }
                val path = call.argument<String>("path")
                if (path == null) { result.error("update", "No update file", null); return@setMethodCallHandler }
                Thread {
                    try {
                        val file = File(path).canonicalFile
                        val directory = File(cacheDir, "loopchat-updates").canonicalFile
                        if (file.parentFile != directory || !file.name.matches(Regex("LoopChat-[0-9]{1,3}\\.[0-9]{1,3}\\.[0-9]{1,3}-(arm64-v8a|armeabi-v7a)-release\\.apk")) ||
                            !file.isFile || file.length() > 64L * 1024 * 1024) {
                            throw IllegalArgumentException("Invalid update file")
                        }
                        @Suppress("DEPRECATION")
                        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
                        @Suppress("DEPRECATION")
                        val installed = packageManager.getPackageInfo(packageName, flags)
                        val candidate = packageManager.getPackageArchiveInfo(file.path, flags)
                            ?: throw IllegalArgumentException("Invalid APK")
                        val oldCode = if (Build.VERSION.SDK_INT >= 28) installed.longVersionCode else installed.versionCode.toLong()
                        val newCode = if (Build.VERSION.SDK_INT >= 28) candidate.longVersionCode else candidate.versionCode.toLong()
                        if (candidate.packageName != packageName || newCode <= oldCode) {
                            throw IllegalArgumentException("Wrong app or older update")
                        }
                        @Suppress("DEPRECATION")
                        val oldSigners = if (Build.VERSION.SDK_INT >= 28) installed.signingInfo?.apkContentsSigners else installed.signatures
                        @Suppress("DEPRECATION")
                        val newSigners = if (Build.VERSION.SDK_INT >= 28) candidate.signingInfo?.apkContentsSigners else candidate.signatures
                        fun hashes(signers: Array<android.content.pm.Signature>?) = signers?.map {
                            MessageDigest.getInstance("SHA-256").digest(it.toByteArray()).joinToString("") { b -> "%02x".format(b) }
                        }?.toSet()
                        val trusted = hashes(oldSigners)
                        if (trusted.isNullOrEmpty() || trusted != hashes(newSigners)) {
                            throw IllegalArgumentException("Publisher signature mismatch")
                        }
                        runOnUiThread {
                            try {
                                if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
                                    startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")))
                                    result.success(false)
                                } else {
                                    val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                                    @Suppress("DEPRECATION")
                                    val intent = Intent(Intent.ACTION_INSTALL_PACKAGE).apply {
                                        setDataAndType(uri, "application/vnd.android.package-archive")
                                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        putExtra(Intent.EXTRA_NOT_UNKNOWN_SOURCE, true)
                                        putExtra(Intent.EXTRA_RETURN_RESULT, true)
                                    }
                                    startActivity(intent)
                                    result.success(true)
                                }
                            } catch (_: Exception) { result.error("update", "Could not open Android update confirmation", null) }
                        }
                    } catch (_: Exception) {
                        runOnUiThread { result.error("update", "Update verification failed", null) }
                    }
                }.start()
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.loopchat/capabilities")
            .setMethodCallHandler { call, result ->
                if (call.method == "multicastStart" || call.method == "multicastStop") {
                    try {
                        if (call.method == "multicastStart" && multicastLock == null) {
                            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                            multicastLock = wifi.createMulticastLock("LoopChat nearby discovery").apply {
                                setReferenceCounted(false)
                                acquire()
                            }
                        } else if (call.method == "multicastStop") {
                            multicastLock?.let { if (it.isHeld) it.release() }
                            multicastLock = null
                        }
                        result.success(null)
                    } catch (e: Exception) { result.error("multicast", e.message, null) }
                    return@setMethodCallHandler
                }
                if (call.method == "ensureEnabled") {
                    try {
                        val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
                        if (adapter == null) { result.error("adapter", "No Bluetooth adapter found", null); return@setMethodCallHandler }
                        if (adapter.isEnabled) { result.success(true); return@setMethodCallHandler }
                        if (enableResult != null) { result.error("busy", "Bluetooth enable request is already open", null); return@setMethodCallHandler }
                        enableResult = result
                        // Only reached by an explicit nearby-connection action. Never silently enable the radio.
                        startActivityForResult(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE), enableRequestCode)
                    } catch (e: Exception) {
                        enableResult = null
                        result.error("enable", e.message, null)
                    }
                    return@setMethodCallHandler
                }
                if (call.method != "inspect") { result.notImplemented(); return@setMethodCallHandler }
                try {
                    val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
                    val central = adapter != null && packageManager.hasSystemFeature(PackageManager.FEATURE_BLUETOOTH_LE)
                    val peripheral = central && adapter!!.isMultipleAdvertisementSupported
                    result.success(mapOf("central" to central, "peripheral" to peripheral,
                        "detail" to if (central) "Native Android BLE capability check" else "No Bluetooth LE adapter found"))
                } catch (e: SecurityException) {
                    result.error("permission", "Bluetooth permission is required", null)
                } catch (e: Exception) {
                    result.error("adapter", e.message, null)
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == documents.requestCode) { documents.onResult(resultCode, data); return }
        if (requestCode == enableRequestCode) {
            val pending = enableResult
            enableResult = null
            try {
                val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
                pending?.success(adapter?.isEnabled == true)
            } catch (e: Exception) {
                pending?.error("enable", e.message, null)
            }
        }
    }

    override fun onDestroy() {
        callBridge?.close()
        documents.close()
        if (LoopBackgroundService.foregroundChannel === pushChannel) {
            LoopBackgroundService.foregroundChannel = LoopEngine.cached()?.let { LoopPushBridge.install(applicationContext, it) }
        }
        networkCallback?.let { try { (getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).unregisterNetworkCallback(it) } catch (_: Exception) {} }
        networkCallback = null
        multicastLock?.let { if (it.isHeld) it.release() }
        multicastLock = null
        enableResult?.error("closed", "Bluetooth enable request was interrupted", null)
        enableResult = null
        super.onDestroy()
        if (!isChangingConfigurations && !LoopBackgroundService.enabled(this) && !LoopCallService.active) {
            LoopBackgroundService.foregroundChannel = null
            LoopEngine.release()
        }
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == callBridge?.permissionCode) callBridge?.permissionsResult(grantResults)
    }

    private fun pushLaunch(source: Intent?): Map<String, String>? {
        val account = source?.getStringExtra("loopchat_push_account") ?: return null
        val chat = source.getStringExtra("loopchat_push_chat") ?: return null
        val until = source.getLongExtra("loopchat_call_until", 0L)
        val action = source.getStringExtra("loopchat_call_action")
        source.removeExtra("loopchat_push_account")
        source.removeExtra("loopchat_push_chat")
        source.removeExtra("loopchat_call_until"); source.removeExtra("loopchat_call_action")
        if (until > 0 && account == getSharedPreferences("loopchat_push", Context.MODE_PRIVATE).getString("account", "")) LoopCallAlerts.cancel(this, chat, until)
        return mapOf("account" to account, "chat" to chat) + if (until > 0) mapOf("callUntil" to until.toString(), "callAction" to (action ?: "open")) else emptyMap()
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        pushLaunch(intent)?.let { pushChannel?.invokeMethod("open", it) }
    }
    override fun onResume() { super.onResume(); LoopPushService.foreground = true; LoopCallAlerts.foregroundChanged(this) }
    override fun onPause() { LoopPushService.foreground = false; LoopCallAlerts.foregroundChanged(this); super.onPause() }
}
