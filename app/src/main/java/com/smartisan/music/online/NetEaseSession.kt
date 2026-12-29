package com.smartisan.music.online

import android.content.Context
import android.content.SharedPreferences

/**
 * 网易云登录态。
 *
 * `MUSIC_U` 是网易云的全部登录凭证，等同账号密码，只保存在应用私有目录里：不写日志、
 * 不进入播放队列快照、不随调试信息外发。
 */
internal object NetEaseSession {
    private const val PreferencesName = "netease_session"
    private const val KeyApiBase = "api_base"
    private const val KeyCookie = "cookie"
    private const val KeyUserId = "user_id"
    private const val KeyNickname = "nickname"

    @Volatile private var preferences: SharedPreferences? = null

    fun init(context: Context) {
        if (preferences == null) {
            preferences = context.applicationContext
                .getSharedPreferences(PreferencesName, Context.MODE_PRIVATE)
        }
    }

    private fun prefs(): SharedPreferences? = preferences

    /** 用户自建的 NeteaseCloudMusicApi 服务地址，例如 `http://192.168.1.10:3000`。 */
    var apiBase: String
        get() = prefs()?.getString(KeyApiBase, "").orEmpty().trimEnd('/')
        set(value) {
            prefs()?.edit()?.putString(KeyApiBase, normalizeBase(value))?.apply()
        }

    var cookie: String
        get() = prefs()?.getString(KeyCookie, "").orEmpty()
        set(value) {
            prefs()?.edit()?.putString(KeyCookie, value)?.apply()
        }

    var userId: Long
        get() = prefs()?.getLong(KeyUserId, 0L) ?: 0L
        set(value) {
            prefs()?.edit()?.putLong(KeyUserId, value)?.apply()
        }

    var nickname: String
        get() = prefs()?.getString(KeyNickname, "").orEmpty()
        set(value) {
            prefs()?.edit()?.putString(KeyNickname, value)?.apply()
        }

    val isConfigured: Boolean get() = apiBase.isNotEmpty()

    val isLoggedIn: Boolean get() = cookie.contains(MusicUKey)

    fun clearLogin() {
        prefs()?.edit()
            ?.remove(KeyCookie)
            ?.remove(KeyUserId)
            ?.remove(KeyNickname)
            ?.apply()
    }

    fun normalizeBase(raw: String): String {
        val trimmed = raw.trim().trimEnd('/')
        if (trimmed.isEmpty()) {
            return ""
        }
        return if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
            trimmed
        } else {
            "http://$trimmed"
        }
    }

    internal const val MusicUKey = "MUSIC_U"
}
