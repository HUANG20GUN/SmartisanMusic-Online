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

    val isLoggedIn: Boolean get() = cookieValue(MusicUKey).isNotEmpty()

    /** 把 cookie 串拆成有序键值对；值里允许出现 `=`，只按第一个分隔。 */
    fun cookiePairs(raw: String = cookie): LinkedHashMap<String, String> {
        val result = LinkedHashMap<String, String>()
        raw.split(';').forEach { segment ->
            val part = segment.trim()
            if (part.isEmpty()) return@forEach
            val index = part.indexOf('=')
            if (index <= 0) return@forEach
            result[part.substring(0, index)] = part.substring(index + 1)
        }
        return result
    }

    fun cookieValue(name: String): String = cookiePairs()[name].orEmpty()

    /**
     * 合并服务端下发的 `Set-Cookie`。网易云登录成功后一次性下发 MUSIC_U、__csrf 等，
     * 这里按名覆盖写入，保证后续请求带上新的凭证。
     */
    fun mergeSetCookies(setCookies: List<String>) {
        if (setCookies.isEmpty()) return
        val pairs = cookiePairs()
        var changed = false
        setCookies.forEach { header ->
            val first = header.substringBefore(';')
            val index = first.indexOf('=')
            if (index <= 0) return@forEach
            val name = first.substring(0, index).trim()
            val value = first.substring(index + 1).trim()
            if (name.isEmpty()) return@forEach
            // 只接受凭证类 cookie，避免把路径/过期属性写进来
            if (name.equals(MusicUKey, true) || name.equals(CsrfKey, true) ||
                name.equals("NMTID", true) || name.startsWith("MUSIC_", true)
            ) {
                pairs[name] = value
                changed = true
            }
        }
        if (changed) {
            cookie = pairs.entries.joinToString("; ") { "${it.key}=${it.value}" }
        }
    }

    fun clearLogin() {
        prefs()?.edit()
            ?.remove(KeyCookie)
            ?.remove(KeyUserId)
            ?.remove(KeyNickname)
            ?.apply()
    }

    internal const val MusicUKey = "MUSIC_U"
    internal const val CsrfKey = "__csrf"
}
