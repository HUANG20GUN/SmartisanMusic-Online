package com.smartisan.music.online

import org.json.JSONArray
import org.json.JSONObject

/**
 * NeteaseCloudMusicApi 的业务封装。
 *
 * 除二维码 key 生成外，其余接口都在 cookie 失效时返回 `code=301`；调用方据此提示重新扫码。
 */
internal object NetEaseApi {
    const val CodeNeedLogin = 301
    const val QrExpired = 800
    const val QrWaiting = 801
    const val QrScanned = 802
    const val QrAuthorized = 803

    private const val UrlBatchSize = 100
    private const val DefaultQualityLevel = "exhigh"

    suspend fun qrKey(): String {
        val json = NetEaseHttp.get("login/qr/key")
        return json.getJSONObject("data").getString("unikey")
    }

    suspend fun qrImageBase64(key: String): String {
        val json = NetEaseHttp.get("login/qr/create", mapOf("key" to key, "qrimg" to "true"))
        return json.optJSONObject("data")?.optString("qrimg").orEmpty()
    }

    /** 返回二维码状态码；803 时顺带取到 cookie 并读出账号信息。 */
    suspend fun qrCheck(key: String): Int {
        val json = NetEaseHttp.get("login/qr/check", mapOf("key" to key))
        val status = json.optInt("code", -1)
        if (status == QrAuthorized) {
            val freshCookie = json.optString("cookie")
            if (freshCookie.isNotBlank()) {
                NetEaseSession.cookie = freshCookie
            }
            runCatching { fetchAccount() }
        }
        return status
    }

    suspend fun fetchAccount(): NetEaseAccount? {
        val json = NetEaseHttp.get("user/account")
        val account = json.optJSONObject("account") ?: return null
        val profile = json.optJSONObject("profile")
        val userId = account.optLong("id", 0L)
        val nickname =
            profile?.optString("nickname").orEmpty()
                .ifBlank { account.optString("userName") }
        if (userId <= 0L) {
            return null
        }
        NetEaseSession.userId = userId
        NetEaseSession.nickname = nickname
        return NetEaseAccount(userId = userId, nickname = nickname)
    }

    /** 冷启动校验登录态是否仍然有效。 */
    suspend fun loginStatus(): Boolean {
        val json = NetEaseHttp.get("login/status")
        val account = json.optJSONObject("data")?.optJSONObject("account") ?: return false
        val userId = account.optLong("id", 0L)
        if (userId <= 0L) {
            return false
        }
        NetEaseSession.userId = userId
        val profile = json.optJSONObject("data")?.optJSONObject("profile")
        val nickname = profile?.optString("nickname").orEmpty()
        if (nickname.isNotBlank()) {
            NetEaseSession.nickname = nickname
        }
        return true
    }

    /**
     * 刷新登录态：服务端会重新签发 cookie，把它写回本地就完成了续期。
     */
    suspend fun refreshLogin(): Boolean {
        val json = NetEaseHttp.get("login/refresh")
        val freshCookie = json.optString("cookie")
        if (freshCookie.isNotBlank()) {
            NetEaseSession.cookie = freshCookie
        }
        return json.optInt("code", 0) == 200
    }

    suspend fun myPlaylists(): List<NetEasePlaylist> {
        val json = NetEaseHttp.get("user/playlist", mapOf("uid" to NetEaseSession.userId.toString()))
        val array = json.optJSONArray("playlist") ?: return emptyList()
        val myUserId = NetEaseSession.userId
        return (0 until array.length()).mapNotNull { index ->
            val item = array.optJSONObject(index) ?: return@mapNotNull null
            val creatorId = item.optJSONObject("creator")?.optLong("userId", 0L) ?: 0L
            val subscribed = item.optBoolean("subscribed", false)
            NetEasePlaylist(
                id = item.optLong("id"),
                name = item.optString("name"),
                coverUrl = item.optString("coverImgUrl"),
                trackCount = item.optInt("trackCount"),
                isLikedPlaylist = item.optInt("specialType", 0) == NetEaseLikedPlaylistSpecialType,
                isCreatedByMe = !subscribed && creatorId == myUserId,
            )
        }
    }

    suspend fun playlistTracks(playlistId: Long): List<NetEaseSong> {
        val json =
            NetEaseHttp.get(
                "playlist/track/all",
                mapOf("id" to playlistId.toString(), "limit" to "1000"),
            )
        val array = json.optJSONArray("songs") ?: return emptyList()
        return (0 until array.length()).mapNotNull { index ->
            array.optJSONObject(index)?.toSong()
        }
    }

    suspend fun dailySongs(): List<NetEaseSong> {
        val json = NetEaseHttp.get("recommend/songs")
        val array = json.optJSONObject("data")?.optJSONArray("dailySongs") ?: return emptyList()
        return (0 until array.length()).mapNotNull { index ->
            array.optJSONObject(index)?.toSong()
        }
    }

    suspend fun searchSongs(keyword: String): List<NetEaseSong> {
        if (keyword.isBlank()) {
            return emptyList()
        }
        val json =
            NetEaseHttp.get(
                "search",
                mapOf("keywords" to keyword.trim(), "limit" to "40", "type" to "1"),
            )
        val array = json.optJSONObject("result")?.optJSONArray("songs") ?: return emptyList()
        return (0 until array.length()).mapNotNull { index ->
            array.optJSONObject(index)?.toSong()
        }
    }

    suspend fun likedIds(): Set<Long> {
        val json = NetEaseHttp.get("likelist", mapOf("uid" to NetEaseSession.userId.toString()))
        val array = json.optJSONArray("ids") ?: return emptySet()
        return buildSet {
            for (index in 0 until array.length()) {
                val id = array.optLong(index, 0L)
                if (id > 0L) add(id)
            }
        }
    }

    suspend fun like(songId: Long, liked: Boolean): Boolean {
        if (songId <= 0L) {
            return false
        }
        val json =
            NetEaseHttp.get(
                "like",
                mapOf("id" to songId.toString(), "like" to liked.toString()),
            )
        if (json.optInt("code", 0) == 200) {
            return true
        }
        // 部分版本已把接口迁到 /song/like，参数名改为 trackId。
        val fallback =
            runCatching {
                NetEaseHttp.get(
                    "song/like",
                    mapOf("trackId" to songId.toString(), "like" to liked.toString()),
                )
            }.getOrNull()
        return fallback?.optInt("code", 0) == 200
    }

    /**
     * 批量取可播放地址；返回的 map 只包含真正拿到 url 的歌曲。
     */
    suspend fun songUrls(songIds: List<Long>): Map<Long, String> {
        if (songIds.isEmpty()) {
            return emptyMap()
        }
        val result = LinkedHashMap<Long, String>()
        songIds.distinct().chunked(UrlBatchSize).forEach { batch ->
            val json =
                runCatching {
                    NetEaseHttp.get(
                        "song/url/v1",
                        mapOf("id" to batch.joinToString(","), "level" to DefaultQualityLevel),
                    )
                }.getOrNull() ?: return@forEach
            val array = json.optJSONArray("data")
            if (array != null) {
                for (index in 0 until array.length()) {
                    val item = array.optJSONObject(index) ?: continue
                    val id = item.optLong("id", 0L)
                    val url = item.optString("url")
                    if (id > 0L && url.startsWith("http")) {
                        result[id] = url
                    }
                }
            }
            // 单曲形式返回（部分版本 data 是对象）
            val single = json.optJSONObject("data")
            if (array == null && single != null) {
                val id = single.optLong("id", 0L)
                val url = single.optString("url")
                if (id > 0L && url.startsWith("http")) {
                    result[id] = url
                }
            }
        }
        return result
    }

    private fun JSONObject.toSong(): NetEaseSong? {
        val id = optLong("id", 0L)
        if (id <= 0L) {
            return null
        }
        val artists =
            optJSONArray("ar")
                ?.let { array -> joinNames(array) }
                ?: optJSONArray("artists")?.let { array -> joinNames(array) }
                ?: ""
        val albumObject = optJSONObject("al") ?: optJSONObject("album")
        val duration =
            optLong("dt", 0L).takeIf { it > 0L }
                ?: optLong("duration", 0L)
        return NetEaseSong(
            id = id,
            name = optString("name"),
            artist = artists,
            album = albumObject?.optString("name").orEmpty(),
            coverUrl = albumObject?.optString("picUrl").orEmpty(),
            durationMs = duration,
        )
    }

    private fun joinNames(array: JSONArray): String {
        val names = ArrayList<String>(array.length())
        for (index in 0 until array.length()) {
            val name = array.optJSONObject(index)?.optString("name").orEmpty()
            if (name.isNotBlank()) {
                names += name
            }
        }
        return names.joinToString("/")
    }
}
