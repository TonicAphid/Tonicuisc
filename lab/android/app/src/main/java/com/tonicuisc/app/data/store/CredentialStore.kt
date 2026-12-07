package com.tonicuisc.app.data.store

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import com.tonicuisc.app.data.model.DeviceCredentials

/**
 * 设备凭证落盘：`X-API-Key` 属于敏感信息，走 EncryptedSharedPreferences
 * （对标 iOS 放 Keychain，而不是 UserDefaults）。
 */
class CredentialStore(context: Context) {
    private val prefs: SharedPreferences = runCatching {
        val masterKey = MasterKey.Builder(context)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context,
            FILE_NAME,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM,
        )
    }.getOrElse {
        // 极少数机器上 Keystore 异常：退回普通存储，别让用户完全没法登录。
        context.getSharedPreferences(FILE_NAME + ".plain", Context.MODE_PRIVATE)
    }

    fun load(): DeviceCredentials? {
        val apiKey = prefs.getString(KEY_API, null)?.takeIf { it.isNotEmpty() } ?: return null
        val deviceId = prefs.getString(KEY_DEVICE, null).orEmpty()
        return DeviceCredentials(apiKey = apiKey, deviceId = deviceId, username = prefs.getString(KEY_USER, null))
    }

    fun save(credentials: DeviceCredentials) {
        prefs.edit()
            .putString(KEY_API, credentials.apiKey)
            .putString(KEY_DEVICE, credentials.deviceId)
            .putString(KEY_USER, credentials.username)
            .apply()
    }

    fun clear() {
        prefs.edit().clear().apply()
    }

    private companion object {
        const val FILE_NAME = "tonic.credentials"
        const val KEY_API = "apiKey"
        const val KEY_DEVICE = "deviceId"
        const val KEY_USER = "username"
    }
}
