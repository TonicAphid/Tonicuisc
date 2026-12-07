package com.tonicuisc.app.data.net

/** 统一的接口错误：HTTP 非 2xx 或 JSON 解析失败。 */
class ApiException(
    val statusCode: Int,
    override val message: String,
    val body: String? = null,
) : Exception(message) {
    val isUnauthorized: Boolean get() = statusCode == 401 || statusCode == 403
}

/** 地址 / 端口不通这类网络层失败（给「测试连接」用）。 */
class ApiNetworkException(override val message: String, override val cause: Throwable? = null) : Exception(message, cause)
