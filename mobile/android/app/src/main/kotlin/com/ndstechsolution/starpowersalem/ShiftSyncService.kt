package com.ndstechsolution.starpowersalem

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.database.ContentObserver
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.provider.CallLog
import android.provider.DocumentsContract
import android.telephony.PhoneStateListener
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import org.json.JSONObject
import java.time.Instant
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class ShiftSyncService : Service() {
    companion object {
        const val channelId = "shift_sync"
        private const val notificationId = 932
        private const val stopAction = "com.ndstechsolution.starpowersalem.STOP_SHIFT"
        private const val shiftLength = 5 * 60 * 60 * 1000L
        private val audioNames = setOf("m4a", "mp4", "aac", "3gp", "3gpp", "amr", "wav", "ogg", "opus", "mp3")
        @Volatile var running = false
            private set
        @Volatile var status = "Sync is off."
            private set
    }

    private data class Call(val eventId: String, val number: String, val key: String, val type: String,
        val date: Long, val duration: Int)
    private data class Match(val id: String?)
    private data class FileEntry(val uri: Uri, val name: String, val size: Long, val modified: Long)
    private data class Observed(val size: Long, val modified: Long, val since: Long)

    private val handler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private val pending = AtomicBoolean(false)
    private val synced = mutableMapOf<String, Match>()
    private val uploadedCalls = mutableSetOf<String>()
    private val uploadedFiles = mutableSetOf<Uri>()
    private val observed = mutableMapOf<Uri, Observed>()
    private lateinit var api: DeviceApi
    private lateinit var device: String
    private var startedAt = 0L
    private var callActive = false
    private var callback: TelephonyCallback? = null
    @Suppress("DEPRECATION") private var legacy: PhoneStateListener? = null
    private var observer: ContentObserver? = null
    private val permissions = listOf(Manifest.permission.READ_CALL_LOG, Manifest.permission.READ_PHONE_STATE)

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == stopAction) { finish("Sync was stopped."); return START_NOT_STICKY }
        if (running) return START_NOT_STICKY
        val origin = intent?.getStringExtra("origin")
        val token = intent?.getStringExtra("token")
        if (origin == null || token == null || permissions.any { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }) {
            finish("Sync needs call history and phone-state access.")
            return START_NOT_STICKY
        }
        val notificationManager = getSystemService(NotificationManager::class.java)
        notificationManager.createNotificationChannel(NotificationChannel(channelId, "Call sync", NotificationManager.IMPORTANCE_LOW))
        if (!notificationManager.areNotificationsEnabled() ||
            notificationManager.getNotificationChannel(channelId).importance == NotificationManager.IMPORTANCE_NONE) {
            finish("Sync stopped because notifications are off.")
            return START_NOT_STICKY
        }
        try {
            api = DeviceApi(origin, token)
            device = deviceId()
            val notification = notification()
            if (Build.VERSION.SDK_INT >= 29) startForeground(notificationId, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            else startForeground(notificationId, notification)
            startedAt = System.currentTimeMillis()
            running = true
            status = "Starting managed call sync…"
            observeCalls()
            worker.scheduleWithFixedDelay({ sync() }, 1, 20, TimeUnit.SECONDS)
            handler.postDelayed({ finish("Shift ended after five hours. Start sync again when needed.") }, shiftLength)
        } catch (_: Exception) {
            finish("Android could not start sync. Check device permissions and try again.")
        }
        return START_NOT_STICKY
    }

    private fun notification(): Notification {
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 0, Intent(this, ShiftSyncService::class.java).setAction(stopAction), PendingIntent.FLAG_IMMUTABLE)
        return Notification.Builder(this, channelId).setSmallIcon(R.drawable.ic_sync)
            .setContentTitle("Star Power Salem · Call sync")
            .setContentText("Assigned call history and matching recordings sync during this shift.")
            .setStyle(Notification.BigTextStyle().bigText("Assigned call history and matching recordings sync during this shift. Tap Stop sync at any time."))
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .setForegroundServiceBehaviorCompat()
            .addAction(Notification.Action.Builder(null, "Stop sync", stop).build()).build()
    }

    private fun Notification.Builder.setForegroundServiceBehaviorCompat(): Notification.Builder {
        if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        return this
    }

    @Suppress("DEPRECATION")
    private fun observeCalls() {
        val telephony = getSystemService(TelephonyManager::class.java)
        if (Build.VERSION.SDK_INT >= 31) {
            val listener = object : TelephonyCallback(), TelephonyCallback.CallStateListener {
                override fun onCallStateChanged(state: Int) { phoneState(state) }
            }
            telephony.registerTelephonyCallback(mainExecutor, listener)
            callback = listener
        } else {
            val listener = object : PhoneStateListener() {
                override fun onCallStateChanged(state: Int, phoneNumber: String?) { phoneState(state) }
            }
            telephony.listen(listener, PhoneStateListener.LISTEN_CALL_STATE)
            legacy = listener
        }
        val watcher = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) { scheduleScan() }
        }
        contentResolver.registerContentObserver(CallLog.Calls.CONTENT_URI, true, watcher)
        observer = watcher
    }

    private fun phoneState(state: Int) {
        val wasActive = callActive
        callActive = state != TelephonyManager.CALL_STATE_IDLE
        if (wasActive && !callActive) scheduleScan()
    }

    private fun scheduleScan() {
        if (!running || worker.isShutdown || !pending.compareAndSet(false, true)) return
        runCatching {
            worker.schedule({ pending.set(false); sync() }, 3, TimeUnit.SECONDS)
        }.onFailure { pending.set(false) }
    }

    private fun finish(message: String) {
        status = message
        running = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        finish("Android ended the data-sync window. Open the app to start a new shift when available.")
    }

    @Suppress("DEPRECATION")
    override fun onDestroy() {
        running = false
        if (status.startsWith("Monitoring") || status.startsWith("Starting")) status = "Sync is off."
        handler.removeCallbacksAndMessages(null)
        worker.shutdownNow()
        val telephony = getSystemService(TelephonyManager::class.java)
        if (Build.VERSION.SDK_INT >= 31) callback?.let { runCatching { telephony.unregisterTelephonyCallback(it) } }
        legacy?.let { runCatching { telephony.listen(it, PhoneStateListener.LISTEN_NONE) } }
        observer?.let { contentResolver.unregisterContentObserver(it) }
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun sync() {
        if (!running) return
        try {
            val notificationManager = getSystemService(NotificationManager::class.java)
            if (permissions.any { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED } ||
                !notificationManager.areNotificationsEnabled() ||
                notificationManager.getNotificationChannel(channelId)?.importance == NotificationManager.IMPORTANCE_NONE) {
                handler.post { finish("Sync stopped because permission or notifications were turned off.") }
                return
            }
            val hashList = api.json("staff/device-scope").getJSONArray("hashes")
            val scope = (0 until hashList.length()).map { hashList.getString(it) }.toHashSet()
            val recent = readCalls(scope)
            for (call in recent.asReversed()) {
                if (!running || Thread.currentThread().isInterrupted) return
                if (synced.containsKey(call.eventId)) continue
                val item = JSONObject().put("deviceId", device).put("eventId", call.eventId).put("number", call.number)
                    .put("type", call.type).put("startedAt", Instant.ofEpochMilli(call.date).toString()).put("duration", call.duration)
                val posted = api.json("staff/events", "POST", item)
                synced[call.eventId] = Match(if (posted.isNull("id")) null else posted.getString("id"))
            }
            val folder = devicePreferences().getString(folderKey, null)?.let(Uri::parse)?.takeIf { uri ->
                contentResolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
            }
            status = if (folder == null) "Monitoring assigned call history. No recording folder selected."
                else if (syncRecordings(folder, recent)) "Monitoring assigned call history and matching recordings."
                else "Call history is syncing, but Android cannot read the selected folder."
        } catch (failure: ApiFailure) {
            if (failure.status == 401 || failure.status == 403) handler.post { finish("Session expired or was revoked. Sign in again.") }
            else if (running) status = "Sync is waiting for the server. It retries during this shift."
        } catch (_: SecurityException) {
            handler.post { finish("Android denied access to call history. Check the managed installer settings.") }
        } catch (_: Exception) {
            if (running) status = "Sync is waiting for the device or network. It retries during this shift."
        }
    }

    private fun readCalls(scope: Set<String>): List<Call> {
        if (scope.isEmpty()) return emptyList()
        val columns = arrayOf(CallLog.Calls._ID, CallLog.Calls.NUMBER, CallLog.Calls.TYPE,
            CallLog.Calls.DATE, CallLog.Calls.DURATION)
        val entries = mutableListOf<Call>()
        contentResolver.query(CallLog.Calls.CONTENT_URI, columns, "${CallLog.Calls.DATE} >= ?",
            arrayOf(startedAt.toString()), "${CallLog.Calls.DATE} DESC")?.use { cursor ->
            while (cursor.moveToNext() && entries.size < 1000 && !Thread.currentThread().isInterrupted) {
                val number = cursor.getString(1) ?: continue
                val key = numberKey(number) ?: continue
                if (fingerprint(key) !in scope) continue
                val type = when (cursor.getInt(2)) {
                    CallLog.Calls.INCOMING_TYPE -> "incoming"
                    CallLog.Calls.OUTGOING_TYPE -> "outgoing"
                    CallLog.Calls.MISSED_TYPE -> "missed"
                    CallLog.Calls.REJECTED_TYPE -> "declined"
                    else -> continue
                }
                val date = cursor.getLong(3)
                if (date < startedAt || date > System.currentTimeMillis() + 120_000) continue
                val duration = cursor.getInt(4).coerceIn(0, 86400)
                entries.add(Call("${cursor.getLong(0)}-$date", number, key, type, date, duration))
            }
        }
        return entries
    }

    private fun syncRecordings(tree: Uri, calls: List<Call>): Boolean {
        val candidates = calls.filter { it.duration > 0 && it.type != "missed" && synced[it.eventId]?.id != null }
        if (candidates.all { synced[it.eventId]?.id?.let(uploadedCalls::contains) == true }) return true
        val files = try { readFolder(tree) } catch (_: Exception) { return false }
        val now = SystemClock.elapsedRealtime()
        val liveFiles = files.map { it.uri }.toSet()
        observed.keys.retainAll(liveFiles)
        val matches = mutableMapOf<String, MutableList<FileEntry>>()
        for (file in files) {
            val numberRuns = Regex("[0-9]{7,15}").findAll(file.name.substringBeforeLast('.'))
                .filter { (it.range.first == 0 || !file.name[it.range.first - 1].isDigit()) &&
                    (it.range.last + 1 >= file.name.length || !file.name[it.range.last + 1].isDigit()) }
                .map { it.value }.toSet()
            val related = candidates.filter { call ->
                val end = call.date + call.duration * 1000L
                call.key in numberRuns && file.modified in maxOf(startedAt, end - 10_000)..(end + 180_000)
            }
            if (related.size == 1) {
                val id = synced[related.single().eventId]?.id ?: continue
                matches.getOrPut(id) { mutableListOf() }.add(file)
            } else if (related.size > 1) {
                for (call in related) {
                    val id = synced[call.eventId]?.id ?: continue
                    matches.getOrPut(id) { mutableListOf() }.addAll(listOf(file, file))
                }
            }
        }
        for ((id, options) in matches) {
            if (!running || Thread.currentThread().isInterrupted) return true
            if (id in uploadedCalls || options.size != 1) continue
            val file = options.single()
            if (file.uri in uploadedFiles) continue
            val prior = observed[file.uri]
            if (prior == null || prior.size != file.size || prior.modified != file.modified) {
                observed[file.uri] = Observed(file.size, file.modified, now)
                continue
            }
            if (now - prior.since < 8_000) continue
            try {
                upload(id, file)
                uploadedCalls.add(id)
                uploadedFiles.add(file.uri)
            } catch (failure: ApiFailure) {
                if (failure.status in setOf(404, 413, 415)) uploadedFiles.add(file.uri) else throw failure
            }
        }
        return true
    }

    private fun readFolder(tree: Uri): List<FileEntry> {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
        val columns = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_DISPLAY_NAME,
            DocumentsContract.Document.COLUMN_SIZE, DocumentsContract.Document.COLUMN_LAST_MODIFIED)
        val entries = mutableListOf<FileEntry>()
        val result = contentResolver.query(children, columns, null, null, null) ?: throw IllegalStateException()
        result.use { cursor ->
            while (cursor.moveToNext() && !Thread.currentThread().isInterrupted) {
                val name = cursor.getString(1) ?: continue
                val size = cursor.getLong(2)
                val modified = cursor.getLong(3)
                if (modified < startedAt || size !in 16..recordingLimit || name.substringAfterLast('.', "").lowercase() !in audioNames) continue
                val uri = DocumentsContract.buildDocumentUriUsingTree(tree, cursor.getString(0))
                entries.add(FileEntry(uri, name, size, modified))
            }
        }
        return entries
    }

    private fun upload(id: String, file: FileEntry) {
        val connection = api.open("staff/recordings/$id", "PUT")
        try {
            connection.doOutput = true
            connection.setRequestProperty("X-Device-Id", device)
            connection.setRequestProperty("Content-Type", "application/octet-stream")
            connection.setFixedLengthStreamingMode(file.size)
            requireNotNull(contentResolver.openInputStream(file.uri)).use { input ->
                connection.outputStream.use { output ->
                    val buffer = ByteArray(16 * 1024)
                    var remaining = file.size
                    while (remaining > 0 && running && !Thread.currentThread().isInterrupted) {
                        val read = input.read(buffer, 0, minOf(buffer.size.toLong(), remaining).toInt())
                        if (read < 0) throw IllegalStateException()
                        output.write(buffer, 0, read)
                        remaining -= read
                    }
                    if (remaining != 0L || input.read() != -1) throw IllegalStateException()
                }
            }
            val response = connection.responseCode
            if (response !in 200..299) throw ApiFailure(response)
        } finally { connection.disconnect() }
    }
}
