package com.smartisan.music.online

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject

/**
 * 直连 `music.163.com` 的 weapi 客户端。
 *
 * 所有业务请求都是 POST `/weapi/<path>`，请求体由 [NetEaseWeapi] 在本地加密后以表单提交，
 * 登录态通过 `Cookie` 头携带。整条链路不经过任何自建服务，也不要求手机与电脑同网。
 */
internal object NetEaseHttp {
    private const val BaseUrl = "https://music.163.com"
    private const val Referer = "https://music.163.com/"
    private const val UserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 " +
            "(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36 Edg/124.0.0.0"

    private const val ConnectTimeoutMillis = 8_000
    private const val ReadTimeoutMillis = 15_000
    private const val ReadTimeoutMillisForStream = 6_000

    suspend fun post(
        path: String,
        params: Map<String, Any?> = emptyMap(),
    ): JSONObject = withContext(Dispatchers.IO) { postBlocking(path, params) }

    /**
     * 同步版本，供 ExoPlayer 的数据源解析器在加载线程上调用。
     */
    fun postBlocking(
        path: String,
        params: Map<String, Any?> = emptyMap(),
        readTimeoutMillis: Int = ReadTimeoutMillis,
    ): JSONObject {
        val payload = JSONObject()
        params.forEach { (key, value) ->
            when (value) {
                null -> payload.put(key, JSONObject.NULL)
                is Boolean, is Number -> payload.put(key, value)
                else -> payload.put(key, value.toString())
            }
        }
        payload.put("csrf_token", NetEaseSession.cookieValue(NetEaseSession.CsrfKey))

        val (encryptedParams, encSecKey) = NetEaseWeapi.encrypt(payload.toString())
        val form =
            "params=" + encode(encryptedParams) + "&encSecKey=" + encode(encSecKey)

        val url = URL("$BaseUrl/weapi/" + path.trimStart('/'))
        val connection = (url.openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = ConnectTimeoutMillis
            readTimeout = readTimeoutMillis
            doOutput = true
            setRequestProperty("Content-Type", "application/x-www-form-urlencoded")
            setRequestProperty("Accept", "*/*")
            setRequestProperty("Referer", Referer)
            setRequestProperty("User-Agent", UserAgent)
            setRequestProperty("Cookie", cookieHeader())
        }
        try {
            connection.outputStream.use { it.write(form.toByteArray(Charsets.UTF_8)) }
            val code = connection.responseCode
            val stream = if (code in 200..299) connection.inputStream else connection.errorStream
            val body = stream?.bufferedReader()?.use { it.readText() }.orEmpty()
            mergeResponseCookies(connection)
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
            setRequestProperty("User-Agent", UserAgent)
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

    /**
     * 组装 Cookie 头：本地登录态在前，再补齐 Web 端必需的固定字段。
     */
    private fun cookieHeader(): String {
        val pairs = NetEaseSession.cookiePairs()
        if (!pairs.containsKey("os")) pairs["os"] = "pc"
        if (!pairs.containsKey("appver")) pairs["appver"] = "3.0.18.203152"
        if (!pairs.containsKey("channel")) pairs["channel"] = "netease"
        return pairs.entries.joinToString("; ") { "${it.key}=${it.value}" }
    }

    private fun mergeResponseCookies(connection: HttpURLConnection) {
        val headers =
            runCatching {
                connection.headerFields
                    .filterKeys { it.equals("Set-Cookie", ignoreCase = true) }
                    .values
                    .flatten()
            }.getOrNull().orEmpty()
        if (headers.isNotEmpty()) {
            NetEaseSession.mergeSetCookies(headers)
        }
    }

    private fun encode(value: String): String = URLEncoder.encode(value, "UTF-8")
}
