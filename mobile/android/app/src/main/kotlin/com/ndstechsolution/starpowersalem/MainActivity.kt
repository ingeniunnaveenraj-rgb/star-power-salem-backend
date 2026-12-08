package com.ndstechsolution.starpowersalem

import android.Manifest
import android.app.NotificationManager
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val network = Executors.newSingleThreadExecutor()
    private var api: DeviceApi? = null
    private var apiOrigin: String? = null
    private var staffSession = false
    private var permissionResult: MethodChannel.Result? = null
    private var pickerResult: MethodChannel.Result? = null
    private var saveResult: MethodChannel.Result? = null
    private var savePath: String? = null
    private var playback: MediaPlayer? = null
    private var preparing: MethodChannel.Result? = null
    private var channel: MethodChannel? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "star_power_salem/device").also { bridge ->
            bridge.setMethodCallHandler { call, result ->
                try {
                    when (call.method) {
                        "session" -> {
                            val origin = requireNotNull(call.argument<String>("origin"))
                            val token = requireNotNull(call.argument<String>("token"))
                            val incoming = DeviceApi(origin, token)
                            stopService(Intent(this, ShiftSyncService::class.java))
                            stopPlayback()
                            api = incoming
                            apiOrigin = origin
                            staffSession = call.argument<String>("role") == "staff"
                            secureSessionPreferences().edit()
                                .putString("origin", origin).putString("token", token)
                                .putString("role", call.argument<String>("role")).apply()
                            result.success(null)
                        }
                        "clearSession" -> {
                            stopService(Intent(this, ShiftSyncService::class.java))
                            stopPlayback()
                            api = null
                            apiOrigin = null
                            staffSession = false
                            secureSessionPreferences().edit().clear().apply()
                            result.success(null)
                        }
                        "restoreSession" -> {
                            val saved = secureSessionPreferences()
                            val origin = saved.getString("origin", null)
                            val token = saved.getString("token", null)
                            val role = saved.getString("role", null)
                            if (origin != null && token != null && role != null) {
                                api = DeviceApi(origin, token); apiOrigin = origin; staffSession = role == "staff"
                                result.success(mapOf("token" to token, "role" to role,
                                    "name" to (saved.getString("name", "") ?: ""),
                                    "refreshToken" to (saved.getString("refreshToken", "") ?: ""),
                                    "expiresAt" to saved.getLong("expiresAt", 0L)))
                            } else result.success(null)
                        }
                        "sessionMetadata" -> {
                            val saved = secureSessionPreferences()
                            saved.edit().putString("name", call.argument<String>("name"))
                                .putString("refreshToken", call.argument<String>("refreshToken"))
                                .putLong("expiresAt", call.argument<Number>("expiresAt")?.toLong() ?: 0L).apply()
                            result.success(null)
                        }
                        "state" -> result.success(state())
                        "permission" -> requestDisclosedPermission(requireNotNull(call.argument("name")), result)
                        "folder" -> selectFolder(result)
                        "forgetFolder" -> {
                            check(staffSession)
                            folder()?.let { previous ->
                                runCatching { contentResolver.releasePersistableUriPermission(previous, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                            }
                            devicePreferences().edit().remove(folderKey).apply()
                            result.success(state())
                        }
                        "startShift" -> startShift(result)
                        "stopShift" -> {
                            stopService(Intent(this, ShiftSyncService::class.java))
                            result.success(null)
                        }
                        "dial" -> dial(requireNotNull(call.argument("id")), result)
                        "play" -> {
                            val id = requireNotNull(call.argument<String>("id"))
                            require(!staffSession && identifier.matches(id))
                            playRecording(id, result)
                        }
                        "stopAudio" -> { stopPlayback(); result.success(null) }
                        "save" -> {
                            val id = requireNotNull(call.argument<String>("id"))
                            val mime = requireNotNull(call.argument<String>("mime"))
                            require(!staffSession && identifier.matches(id))
                            selectDestination(id, mime, result)
                        }
                        "site" -> {
                            startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://ndstechsolution.netlify.app")))
                            result.success(null)
                        }
                        "settings" -> {
                            startActivity(Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (_: Exception) {
                    result.error("UNAVAILABLE", "This action is not available on this device right now.", null)
                }
            }
        }
    }

    private fun granted(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun folder(): Uri? = devicePreferences().getString(folderKey, null)?.let(Uri::parse)?.takeIf { uri ->
        contentResolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
    }

    private fun notificationAvailable(): Boolean {
        val manager = getSystemService(NotificationManager::class.java)
        return manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(ShiftSyncService.channelId)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    private fun state(): Map<String, Any> = mapOf(
        "call" to granted(Manifest.permission.CALL_PHONE), "log" to granted(Manifest.permission.READ_CALL_LOG),
        "phone" to granted(Manifest.permission.READ_PHONE_STATE), "notifications" to notificationAvailable(),
        "folder" to (folder() != null), "running" to ShiftSyncService.running, "syncStatus" to ShiftSyncService.status,
    )

    private fun requestDisclosedPermission(name: String, result: MethodChannel.Result) {
        check(staffSession && permissionResult == null)
        val permission = when (name) {
            "call" -> Manifest.permission.CALL_PHONE
            "log" -> Manifest.permission.READ_CALL_LOG
            "phone" -> Manifest.permission.READ_PHONE_STATE
            "notifications" -> if (Build.VERSION.SDK_INT >= 33) Manifest.permission.POST_NOTIFICATIONS else null
            else -> throw IllegalArgumentException()
        }
        if (permission == null || granted(permission)) {
            result.success(state())
            return
        }
        requestPermissions(arrayOf(permission), 740)
        permissionResult = result
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 740) {
            permissionResult?.success(state())
            permissionResult = null
        }
    }

    private fun selectFolder(result: MethodChannel.Result) {
        check(staffSession && pickerResult == null && !ShiftSyncService.running)
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
        )
        startActivityForResult(intent, 741)
        pickerResult = result
    }

    private fun selectDestination(id: String, mime: String, result: MethodChannel.Result) {
        check(saveResult == null && api != null)
        val extension = when (mime) {
            "audio/mp4" -> "m4a"
            "audio/3gpp" -> "3gp"
            "audio/amr" -> "amr"
            "audio/wav" -> "wav"
            "audio/ogg" -> "ogg"
            "audio/mpeg" -> "mp3"
            "audio/aac" -> "aac"
            else -> throw IllegalArgumentException()
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = mime
            putExtra(Intent.EXTRA_TITLE, "star-power-${id.take(8)}.$extension")
        }
        startActivityForResult(intent, 742)
        savePath = "admin/recordings/$id?download=1"
        saveResult = result
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val destination = data?.data?.takeIf { resultCode == RESULT_OK }
        if (requestCode == 741) {
            val result = pickerResult ?: return
            pickerResult = null
            if (destination != null) {
                try {
                    val previous = folder()
                    contentResolver.takePersistableUriPermission(destination, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    devicePreferences().edit().putString(folderKey, destination.toString()).apply()
                    if (previous != null && previous != destination) {
                        runCatching { contentResolver.releasePersistableUriPermission(previous, Intent.FLAG_GRANT_READ_URI_PERMISSION) }
                    }
                } catch (_: Exception) {
                    result.error("FOLDER", "Android could not grant ongoing access to that folder.", null)
                    return
                }
            }
            result.success(state())
        }
        if (requestCode == 742) {
            val result = saveResult ?: return
            val requestApi = api
            val path = savePath
            saveResult = null
            savePath = null
            if (destination == null || requestApi == null || path == null || staffSession) {
                result.success(false)
                return
            }
            network.execute {
                try {
                    val connection = requestApi.open(path, "GET")
                    try {
                        if (connection.responseCode != 200) throw ApiFailure(connection.responseCode)
                        connection.inputStream.use { input ->
                            requireNotNull(contentResolver.openOutputStream(destination, "wt")).use { output -> input.copyTo(output) }
                        }
                    } finally { connection.disconnect() }
                    runOnUiThread { result.success(true) }
                } catch (_: Exception) {
                    runCatching { android.provider.DocumentsContract.deleteDocument(contentResolver, destination) }
                    runOnUiThread { result.error("DOWNLOAD", "Could not save the recording. Check your session and network.", null) }
                }
            }
        }
    }

    private fun startShift(result: MethodChannel.Result) {
        val session = requireNotNull(api)
        check(staffSession)
        if (!granted(Manifest.permission.READ_CALL_LOG) || !granted(Manifest.permission.READ_PHONE_STATE) || !notificationAvailable()) {
            result.error("SETUP", "Allow call history, phone state and notifications before starting sync.", null)
            return
        }
        val intent = Intent(this, ShiftSyncService::class.java).apply {
            putExtra("origin", apiOrigin)
            putExtra("token", session.token)
        }
        startForegroundService(intent)
        result.success(null)
    }

    private fun dial(id: String, result: MethodChannel.Result) {
        val session = requireNotNull(api)
        require(staffSession && identifier.matches(id))
        if (!granted(Manifest.permission.CALL_PHONE)) {
            result.error("PERMISSION", "Allow SIM calling in Device setup first.", null)
            return
        }
        val device = deviceId()
        network.execute {
            try {
                val launched = session.json("staff/contacts/$id/attempts", "POST", JSONObject().put("deviceId", device))
                val number = launched.getString("phone")
                runOnUiThread {
                    try {
                        check(api === session && !isFinishing && numberKey(number) != null)
                        val dialString = number.filter { it in '0'..'9' || it == '+' }
                        startActivity(Intent(Intent.ACTION_CALL, Uri.fromParts("tel", dialString, null)))
                        result.success(null)
                    } catch (_: Exception) {
                        runCatching {
                            network.execute { runCatching { session.json("staff/attempts/${launched.getString("id")}", "DELETE") } }
                        }
                        result.error("CALL", "Android could not place the SIM call.", null)
                    }
                }
            } catch (failure: ApiFailure) {
                runOnUiThread {
                    when (failure.status) {
                        401 -> result.error("SESSION", "Your session expired. Sign in again.", null)
                        404 -> result.error("ASSIGNMENT", "This contact is no longer assigned. Refresh your list.", null)
                        else -> result.error("NETWORK", "Could not start the call. Check your network.", null)
                    }
                }
            } catch (_: Exception) {
                runOnUiThread { result.error("NETWORK", "Could not start the call. Check your network.", null) }
            }
        }
    }

    private fun playRecording(id: String, result: MethodChannel.Result) {
        val session = requireNotNull(api)
        stopPlayback()
        val player = MediaPlayer()
        playback = player
        try {
            player.setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build())
            player.setDataSource(this, Uri.parse(session.url("admin/recordings/$id")), session.headers())
            player.setOnPreparedListener {
                if (playback === player) {
                    try {
                        player.start()
                        preparing?.success(null)
                        preparing = null
                    } catch (_: Exception) { stopPlayback() }
                }
            }
            player.setOnCompletionListener {
                if (playback === player) { stopPlayback(); channel?.invokeMethod("recordingEnded", null) }
            }
            player.setOnErrorListener { _, _, _ ->
                if (playback === player) {
                    stopPlayback()
                    channel?.invokeMethod("recordingEnded", null)
                }
                true
            }
            preparing = result
            player.prepareAsync()
        } catch (_: Exception) {
            if (preparing == null) preparing = result
            stopPlayback()
        }
    }

    private fun stopPlayback() {
        preparing?.error("PLAYBACK", "Recording playback was stopped or is unavailable.", null)
        preparing = null
        playback?.release()
        playback = null
    }

    override fun onStop() {
        if (playback != null) { stopPlayback(); channel?.invokeMethod("recordingEnded", null) }
        super.onStop()
    }

    override fun onDestroy() {
        stopPlayback()
        channel?.setMethodCallHandler(null)
        network.shutdown()
        super.onDestroy()
    }
}
