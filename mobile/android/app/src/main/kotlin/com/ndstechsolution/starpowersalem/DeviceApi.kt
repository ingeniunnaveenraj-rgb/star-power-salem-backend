package com.ndstechsolution.starpowersalem

import android.content.Context
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URI
import java.security.MessageDigest
import java.util.UUID

internal const val recordingLimit = 20L * 1024 * 1024
internal const val folderKey = "recordings_tree"
internal val identifier = Regex("[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}")

internal fun Context.devicePreferences() = getSharedPreferences("star_power_device", Context.MODE_PRIVATE)

internal fun Context.deviceId(): String {
    val preferences = devicePreferences()
    return preferences.getString("device_id", null) ?: UUID.randomUUID().toString().also {
        preferences.edit().putString("device_id", it).apply()
    }
}

internal fun numberKey(value: String): String? {
    if (!Regex("\\+?[0-9() .-]{7,29}").matches(value.trim())) return null
    return value.filter { it in '0'..'9' }.takeIf { it.length in 7..15 }
}

internal fun fingerprint(value: String): String = MessageDigest.getInstance("SHA-256")
    .digest(value.toByteArray()).joinToString("") { "%02x".format(it.toInt() and 255) }

internal class ApiFailure(val status: Int) : Exception()

internal class DeviceApi(private val origin: String, val token: String) {
    init {
        val parsed = URI(origin)
        require(parsed.scheme == "https" && parsed.host != null && parsed.rawUserInfo == null &&
            parsed.rawQuery == null && parsed.rawFragment == null && parsed.path in listOf("", "/"))
        require(Regex("[a-zA-Z0-9_.-]{20,4096}").matches(token))
    }

    fun url(path: String) = "${origin.trimEnd('/')}/api/$path"
    fun headers() = mapOf("Authorization" to "Bearer $token")

    fun open(path: String, method: String): HttpURLConnection =
        (URI(url(path)).toURL().openConnection() as HttpURLConnection).apply {
            requestMethod = method
            instanceFollowRedirects = false
            connectTimeout = 10_000
            readTimeout = 24_000
            useCaches = false
            setRequestProperty("Authorization", "Bearer $token")
        }

    fun json(path: String, method: String = "GET", payload: JSONObject? = null): JSONObject {
        val connection = open(path, method)
        try {
            if (payload != null) {
                val encoded = payload.toString().toByteArray(Charsets.UTF_8)
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json")
                connection.setFixedLengthStreamingMode(encoded.size)
                connection.outputStream.use { it.write(encoded) }
            }
            val status = connection.responseCode
            if (status !in 200..299) throw ApiFailure(status)
            return connection.inputStream.bufferedReader().use { JSONObject(it.readText()) }
        } finally {
            connection.disconnect()
        }
    }
}

internal fun Context.secureSessionPreferences() = EncryptedSharedPreferences.create(
    this,
    "star_power_secure_session",
    MasterKey.Builder(this).setKeyScheme(MasterKey.KeyScheme.AES256_GCM).build(),
    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
)
