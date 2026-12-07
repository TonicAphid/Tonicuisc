package com.tonicuisc.app.data.net

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.util.concurrent.TimeUnit

/**
 * 一层很薄的 OkHttp 封装：拼 URL、带 `X-API-Key`、把错误统一成 [ApiException]。
 *
 * 对标 iOS 的 `APIClient`：服务端就是 FastAPI + 纯 JSON，不需要 Retrofit 的注解开销。
 * `baseUrl` / `apiKey` 是可变属性：切换服务器、登录之后原地换掉，不用重建 ApiClient。
 */
class ApiClient(
    @Volatile var baseUrl: String,
    @Volatile var apiKey: String? = null,
) {
    private val jsonMedia = "application/json; charset=utf-8".toMediaType()

    private val http: OkHttpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .writeTimeout(30, TimeUnit.SECONDS)
        .retryOnConnectionFailure(true)
        .build()

    val json = Json {
        ignoreUnknownKeys = true
        isLenient = true
        coerceInputValues = true
        explicitNulls = false
    }

    // ------------------------------------------------------------ URL

    fun url(path: String, query: Map<String, String> = emptyMap()): String {
        val base = baseUrl.trimEnd('/')
        val withPath = if (path.startsWith("/")) base + path else "$base/$path"
        if (query.isEmpty()) return withPath
        val builder = withPath.toHttpUrlOrNull()?.newBuilder() ?: return withPath
        query.forEach { (key, value) -> builder.addQueryParameter(key, value) }
        return builder.build().toString()
    }

    private fun newRequest(path: String, query: Map<String, String>): Request.Builder {
        val builder = Request.Builder().url(url(path, query))
        apiKey?.takeIf { it.isNotEmpty() }?.let { builder.header("X-API-Key", it) }
        return builder
    }

    // ------------------------------------------------------------ 请求

    private suspend fun execute(request: Request): String = withContext(Dispatchers.IO) {
        try {
            http.newCall(request).execute().use { response ->
                val body = response.body?.string().orEmpty()
                if (!response.isSuccessful) {
                    throw ApiException(response.code, errorMessage(response.code, body), body)
                }
                body
            }
        } catch (error: ApiException) {
            throw error
        } catch (error: Exception) {
            throw ApiNetworkException(error.message ?: "网络连接失败", error)
        }
    }

    private fun errorMessage(code: Int, body: String): String {
        val detail = runCatching {
            val element = json.parseToJsonElement(body)
            (element as? JsonObject)?.get("detail")?.toString()?.trim('"')
        }.getOrNull()
        val base = when (code) {
            401, 403 -> "设备未授权，请重新登录"
            404 -> "接口不存在（服务器版本太旧？）"
            429 -> "请求太频繁，稍后再试"
            in 500..599 -> "服务器出错了（$code）"
            else -> "请求失败（$code）"
        }
        return if (detail.isNullOrBlank()) base else "$base：$detail"
    }

    suspend fun getText(path: String, query: Map<String, String> = emptyMap()): String =
        execute(newRequest(path, query).get().build())

    suspend inline fun <reified T> get(path: String, query: Map<String, String> = emptyMap()): T =
        json.decodeFromString(getText(path, query))

    suspend fun postText(path: String, body: String = ""): String =
        execute(
            newRequest(path, emptyMap())
                .post(body.toRequestBody(jsonMedia))
                .build()
        )

    suspend inline fun <reified T> post(path: String, body: String = ""): T =
        json.decodeFromString(postText(path, body))

    suspend fun deleteText(path: String): String =
        execute(newRequest(path, emptyMap()).delete().build())

    /** 只想知道状态码：服务端缓存探测（HEAD）用。 */
    suspend fun headStatus(path: String): Int? = withContext(Dispatchers.IO) {
        try {
            http.newCall(newRequest(path, emptyMap()).head().build()).execute().use { it.code }
        } catch (error: Exception) {
            null
        }
    }
}
