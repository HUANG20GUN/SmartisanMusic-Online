package com.smartisan.music.online

import android.net.Uri
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap

/**
 * 把 `netease://track/<id>` 解析成真正的音频地址。
 *
 * 网易云返回的播放地址带签名，约 20 分钟后失效；如果直接把地址写进队列，听到后面几首就会
 * 403。这里交给 ExoPlayer 的数据源解析器，在每次真正发起请求时取最新地址，并做短缓存。
 */
internal object NetEaseStreamResolver {
    private const val CacheDurationMillis = 8 * 60 * 1000L

    private data class CachedUrl(val url: String, val expiresAtMillis: Long)

    private val cache = ConcurrentHashMap<Long, CachedUrl>()

    fun remember(songId: Long, url: String) {
        if (songId > 0L && url.startsWith("http")) {
            cache[songId] =
                CachedUrl(url, System.currentTimeMillis() + CacheDurationMillis)
        }
    }

    fun cachedUrl(songId: Long): String? {
        val cached = cache[songId] ?: return null
        if (cached.expiresAtMillis <= System.currentTimeMillis()) {
            cache.remove(songId)
            return null
        }
        return cached.url
    }

    /**
     * 阻塞解析，只应在 IO / 播放加载线程上调用。
     */
    @Throws(IOException::class)
    fun resolve(uri: Uri): Uri {
        if (uri.scheme != NetEaseStreamScheme) {
            return uri
        }
        val songId = uri.lastPathSegment?.toLongOrNull()
            ?: throw IOException("网易云歌曲 id 无效")
        cachedUrl(songId)?.let { return Uri.parse(it) }
        val url = fetch(songId)
            ?: throw IOException("该歌曲暂时无法播放，可能是版权或会员限制")
        remember(songId, url)
        return Uri.parse(url)
    }

    private fun fetch(songId: Long): String? {
        val json = runCatching {
            NetEaseHttp.postBlocking(
                "song/enhance/player/url/v1",
                mapOf(
                    "ids" to "[$songId]",
                    "level" to "exhigh",
                    "encodeType" to "flac",
                ),
            )
        }.getOrNull() ?: return null
        val array = json.optJSONArray("data")
        if (array != null && array.length() > 0) {
            val url = array.optJSONObject(0)?.optString("url").orEmpty()
            if (url.startsWith("http")) {
                return url
            }
        }
        val single = json.optJSONObject("data")
        val url = single?.optString("url").orEmpty()
        return url.takeIf { it.startsWith("http") }
    }
}
