package com.smartisan.music.online

import org.json.JSONArray
import org.json.JSONObject

/**
 * 网易云业务封装，全部走 `music.163.com` 的 weapi 路径。
 *
 * 除二维码 key 生成与短信验证码发送外，其余接口在 cookie 失效时返回 `code=301`；
 * 调用方据此提示重新登录。
 */
internal object NetEaseApi {
    const val CodeNeedLogin = 301
    const val QrExpired = 800
    const val QrWaiting = 801
    const val QrScanned = 802
    const val QrAuthorized = 803

    private const val QrLoginType = "3"
    private const val DefaultQualityLevel = "exhigh"
    private const val UrlBatchSize = 100
    private const val SongDetailBatchSize = 500
    private const val PlaylistTrackLimit = 1000

    /** 申请二维码登录的 unikey；二维码内容由本地拼成 `music.163.com/login?codekey=<key>`。 */
    suspend fun qrKey(): String {
        val json = NetEaseHttp.post("login/qrcode/unikey", mapOf("type" to QrLoginType))
        val key = json.optString("unikey")
        if (key.isBlank()) {
            throw IllegalStateException("网易云没有返回二维码标识：${json.optInt("code", -1)}")
        }
        return key
    }

    /** 返回二维码状态码；803 时 cookie 已由 HTTP 层写入本地，这里顺带读出账号信息。 */
    suspend fun qrCheck(key: String): Int {
        val json =
            NetEaseHttp.post(
                "login/qrcode/client/login",
                mapOf("key" to key, "type" to QrLoginType),
            )
        val status = json.optInt("code", -1)
        if (status == QrAuthorized) {
            runCatching { fetchAccount() }
        }
        return status
    }

    /** 发送短信验证码；返回 true 表示网易云已受理（不代表稍后的登录一定成功）。 */
    suspend fun sendCaptcha(phone: String): Boolean {
        val json =
            NetEaseHttp.post(
                "sms/captcha/sent",
                mapOf("cellphone" to phone, "ctcode" to "86"),
            )
        return json.optInt("code", 0) == 200
    }

    /** 验证码登录，成功后 cookie 由 HTTP 层写入本地。 */
    suspend fun loginByCaptcha(phone: String, captcha: String): Boolean {
        val json =
            NetEaseHttp.post(
                "w/login/cellphone",
                mapOf(
                    "type" to "1",
                    "https" to "true",
                    "phone" to phone,
                    "countrycode" to "86",
                    "captcha" to captcha,
                    "rememberLogin" to "true",
                ),
            )
        val ok = json.optInt("code", 0) == 200
        if (ok) {
            runCatching { fetchAccount() }
        }
        return ok
    }

    suspend fun fetchAccount(): NetEaseAccount? {
        val json = NetEaseHttp.post("nuser/account/get")
        val account = json.optJSONObject("account") ?: return null
        val userId = account.optLong("id", 0L)
        if (userId <= 0L) {
            return null
        }
        val profile = json.optJSONObject("profile")
        val nickname =
            profile?.optString("nickname").orEmpty().ifBlank { account.optString("userName") }
        NetEaseSession.userId = userId
        NetEaseSession.nickname = nickname
        return NetEaseAccount(userId = userId, nickname = nickname)
    }

    /** 冷启动校验登录态是否仍然有效。 */
    suspend fun loginStatus(): Boolean {
        val json = NetEaseHttp.post("w/nuser/account/get")
        val account = json.optJSONObject("account") ?: json.optJSONObject("data")?.optJSONObject("account")
        val userId = account?.optLong("id", 0L) ?: 0L
        if (userId <= 0L) {
            return false
        }
        NetEaseSession.userId = userId
        val profile =
            json.optJSONObject("profile") ?: json.optJSONObject("data")?.optJSONObject("profile")
        val nickname = profile?.optString("nickname").orEmpty()
        if (nickname.isNotBlank()) {
            NetEaseSession.nickname = nickname
        }
        return true
    }

    /**
     * 刷新登录态：服务端会重新签发 cookie，HTTP 层收到后写回本地即完成续期。
     */
    suspend fun refreshLogin(): Boolean {
        val json = NetEaseHttp.post("login/token/refresh")
        return json.optInt("code", 0) == 200 && NetEaseSession.isLoggedIn
    }

    suspend fun myPlaylists(): List<NetEasePlaylist> {
        val json =
            NetEaseHttp.post(
                "user/playlist",
                mapOf(
                    "uid" to NetEaseSession.userId.toString(),
                    "limit" to PlaylistTrackLimit.toString(),
                    "offset" to "0",
                    "includeVideo" to "false",
                ),
            )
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

    /**
     * 歌单全部歌曲：先取详情里的 `trackIds`，再按 500 一批查歌曲详情。
     *
     * `playlist/detail` 只返回前若干首完整歌曲，大歌单必须走 `song/detail` 才能拿全。
     */
    suspend fun playlistTracks(playlistId: Long): List<NetEaseSong> {
        if (playlistId <= 0L) {
            return emptyList()
        }
        val detail =
            NetEaseHttp.post(
                "v6/playlist/detail",
                mapOf("id" to playlistId.toString(), "n" to PlaylistTrackLimit.toString(), "s" to "8"),
            )
        val playlist = detail.optJSONObject("playlist") ?: return emptyList()
        val trackIds = playlist.optJSONArray("trackIds")
        if (trackIds == null || trackIds.length() == 0) {
            val songs = playlist.optJSONArray("tracks") ?: return emptyList()
            return (0 until songs.length()).mapNotNull { songs.optJSONObject(it)?.toSong() }
        }
        val ids =
            buildList {
                for (index in 0 until trackIds.length()) {
                    val id = trackIds.optJSONObject(index)?.optLong("id", 0L) ?: 0L
                    if (id > 0L) add(id)
                }
            }.take(PlaylistTrackLimit)
        return fetchSongDetails(ids)
    }

    private suspend fun fetchSongDetails(ids: List<Long>): List<NetEaseSong> {
        if (ids.isEmpty()) {
            return emptyList()
        }
        val result = LinkedHashMap<Long, NetEaseSong>()
        ids.chunked(SongDetailBatchSize).forEach { batch ->
            val condition = batch.joinToString(",", "[", "]") { "{\"id\":$it}" }
            val json =
                runCatching {
                    NetEaseHttp.post("v3/song/detail", mapOf("c" to condition))
                }.getOrNull() ?: return@forEach
            val songs = json.optJSONArray("songs") ?: return@forEach
            for (index in 0 until songs.length()) {
                val song = songs.optJSONObject(index)?.toSong() ?: continue
                result[song.id] = song
            }
        }
        // 保持服务端给出的顺序
        return ids.mapNotNull { result[it] }
    }

    /**
     * 取歌词文本。参数与官方 module/lyric.js 一致：id、tv/lv/rv/kv 全 -1、_nmclfl=1。
     * 优先返回逐字歌词 yrc（会员才有），没有就退回普通 lrc。
     */
    suspend fun lyricText(songId: Long): String? {
        val json =
            NetEaseHttp.post(
                "song/lyric",
                mapOf(
                    "id" to songId.toString(),
                    "tv" to "-1",
                    "lv" to "-1",
                    "rv" to "-1",
                    "kv" to "-1",
                    "_nmclfl" to "1",
                ),
            )
        fun pick(node: String): String? {
            val text = json.optJSONObject(node)?.optString("lyric").orEmpty()
            return text.takeIf { it.isNotBlank() && it != "null" }
        }
        return pick("yrc") ?: pick("lrc")
    }

    suspend fun dailySongs(): List<NetEaseSong> {
        val json = NetEaseHttp.post("v3/discovery/recommend/songs")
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
            NetEaseHttp.post(
                "search/get",
                mapOf("s" to keyword.trim(), "type" to "1", "limit" to "40", "offset" to "0"),
            )
        val array = json.optJSONObject("result")?.optJSONArray("songs") ?: return emptyList()
        return (0 until array.length()).mapNotNull { index ->
            array.optJSONObject(index)?.toSong()
        }
    }

    suspend fun likedIds(): Set<Long> {
        val json =
            NetEaseHttp.post(
                "song/like/get",
                mapOf("uid" to NetEaseSession.userId.toString()),
            )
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
            NetEaseHttp.post(
                "radio/like",
                mapOf(
                    "alg" to "itembased",
                    "trackId" to songId.toString(),
                    "like" to liked,
                    "time" to "3",
                ),
            )
        return json.optInt("code", 0) == 200
    }

    /**
     * 批量取可播放地址；返回的 map 只包含真正拿到 url 的歌曲。
     *
     * 地址带签名且有时效，调用方每次播放前都应重新解析，不能长期缓存。
     */
    suspend fun songUrls(songIds: List<Long>): Map<Long, String> {
        if (songIds.isEmpty()) {
            return emptyMap()
        }
        val result = LinkedHashMap<Long, String>()
        songIds.distinct().chunked(UrlBatchSize).forEach { batch ->
            val json =
                runCatching {
                    NetEaseHttp.post(
                        "song/enhance/player/url/v1",
                        mapOf(
                            "ids" to batch.joinToString(",", "[", "]"),
                            "level" to DefaultQualityLevel,
                            "encodeType" to "flac",
                        ),
                    )
                }.getOrNull() ?: return@forEach
            val array = json.optJSONArray("data") ?: return@forEach
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: continue
                val id = item.optLong("id", 0L)
                val url = item.optString("url")
                if (id > 0L && url.startsWith("http")) {
                    result[id] = url
                }
            }
        }
        return result
    }

    /**
     * 云盘（"我的音乐云盘"）里的歌曲。
     *
     * 云盘返回的是 `simpleSong` 包装，字段与普通歌曲一致；分页拉取直到取空或达到上限。
     */
    suspend fun cloudSongs(): List<NetEaseSong> {
        val result = LinkedHashMap<Long, NetEaseSong>()
        var offset = 0
        val limit = 200
        while (offset < 2000) {
            val json =
                runCatching {
                    NetEaseHttp.post(
                        "v1/cloud/get",
                        mapOf("limit" to limit.toString(), "offset" to offset.toString()),
                    )
                }.getOrNull() ?: break
            val array = json.optJSONArray("data") ?: break
            if (array.length() == 0) break
            for (index in 0 until array.length()) {
                val item = array.optJSONObject(index) ?: continue
                val song =
                    item.optJSONObject("simpleSong")
                        ?: item.optJSONObject("song")
                        ?: item
                val parsed = song.toSong() ?: continue
                result[parsed.id] = parsed
            }
            if (array.length() < limit) break
            offset += limit
        }
        return result.values.toList()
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
