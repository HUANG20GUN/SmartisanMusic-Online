package com.smartisan.music.online

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 对 NeteaseCloudMusicApi 的最小 HTTP 客户端。
 *
 * 只用 [HttpURLConnection]，不引入额外依赖。所有请求统一补 `timestamp`（防缓存）和
 * `cookie`（登录态），这是该接口服务的约定：cookie 必须完整 URL 编码后作为 query 参数携带。
 */
internal object NetEaseHttp {
    private const val ConnectTimeoutMillis = 8_000
    private const val ReadTimeoutMillis = 15_000
    private const val ReadTimeoutMillisForStream = 6_000

    suspend fun get(
        path: String,
        params: Map<String, String> = emptyMap(),
    ): JSONObject = withContext(Dispatchers.IO) { getBlocking(path, params, ReadTimeoutMillis) }

    /**
     * 同步版本，供 ExoPlayer 的数据源解析器在加载线程上调用。
     */
    fun getBlocking(
        path: String,
        params: Map<String, String> = emptyMap(),
        readTimeoutMillis: Int = ReadTimeoutMillis,
    ): JSONObject {
        val base = NetEaseSession.apiBase
        if (base.isEmpty()) {
            throw IOException("尚未配置网易云 API 地址")
        }
        val query = buildString {
            params.forEach { (key, value) ->
                append(key).append('=').append(encode(value)).append('&')
            }
            append("timestamp=").append(System.currentTimeMillis())
            val cookie = NetEaseSession.cookie
            if (cookie.isNotEmpty()) {
                append('&').append("cookie=").append(encode(cookie))
            }
        }
        val separator = if (path.contains('?')) '&' else '?'
        val url = URL("$base/$path$separator$query")
        val connection = (url.openConnection() as HttpURLConnection).apply {
            requestMethod = "GET"
            connectTimeout = ConnectTimeoutMillis
            readTimeout = readTimeoutMillis
            setRequestProperty("Accept", "application/json")
            setRequestProperty("User-Agent", "SmartisanMusic-Revived")
        }
        try {
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            if (code !in 200..299) {
                throw IOException("网易云接口 HTTP $code")
            }
            if (body.isBlank()) {
                throw IOException("网易云接口返回空内容")
            }
            return JSONObject(body)
        } finally {
            connection.disconnect()
        }
    }

    /** 用于封面等二进制资源，同步下载并在调用方所在 IO 线程上完成。 */
    fun downloadBytes(rawUrl: String, timeoutMillis: Int = ReadTimeoutMillisForStream): ByteArray? {
        if (!rawUrl.startsWith("http://") && !rawUrl.startsWith("https://")) {
            return null
        }
        val connection = (URL(rawUrl).openConnection() as HttpURLConnection).apply {
            connectTimeout = ConnectTimeoutMillis
            readTimeout = timeoutMillis
            setRequestProperty("User-Agent", "SmartisanMusic-Revived")
        }
        return try {
            if (connection.responseCode !in 200..299) {
                null
            } else {
                connection.inputStream.use { it.readBytes() }
            }
        } finally {
            connection.disconnect()
        }
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8")
}
