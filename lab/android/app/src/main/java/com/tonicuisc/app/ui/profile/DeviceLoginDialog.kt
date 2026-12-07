package com.tonicuisc.app.ui.profile

import android.content.Intent
import android.net.Uri
import android.os.Build
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.tonicuisc.app.data.model.DeviceChallenge
import com.tonicuisc.app.data.model.DeviceCredentials
import com.tonicuisc.app.data.model.DeviceFlowStatus
import com.tonicuisc.app.data.net.DeviceHandshake
import com.tonicuisc.app.ui.LocalAppModel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.security.SecureRandom

/**
 * 设备码登录（对标 iOS `DeviceLoginSheet`）。
 *
 * 流程：本机生成 user_code / poll_secret → POST /api/device/start → 显示码，
 * 用户去浏览器批准 → App 每 2 秒轮询 /api/device/status，approved 时拿一次性 api_key 落盘。
 */
@Composable
fun DeviceLoginDialog(onDismiss: () -> Unit) {
    val app = LocalAppModel.current
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var challenge by remember { mutableStateOf<DeviceChallenge?>(null) }
    var statusText by remember { mutableStateOf("正在向服务器申请设备码…") }
    var error by remember { mutableStateOf<String?>(null) }
    var finished by remember { mutableStateOf(false) }

    fun openLoginPage(challenge: DeviceChallenge) {
        runCatching {
            context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(challenge.loginUrl(app.serverAddress))))
        }.onFailure { error = "没有可用的浏览器：${it.message}" }
    }

    LaunchedEffect(Unit) {
        val handshake = DeviceHandshake(
            userCode = generateUserCode(),
            pollSecret = generatePollSecret(),
            name = "${Build.MODEL}（Android）",
            deviceId = app.credentials?.deviceId,
        )
        // 注意：不要在 runCatching/onFailure 这类内联 lambda 里 break ——
        // 那是实验特性（编译不过）。全部用「结果判空 + 标志位」处理。
        val started = runCatching { app.api.startDeviceHandshake(handshake) }
        val current = started.getOrNull()
        if (current == null) {
            error = started.exceptionOrNull()?.message ?: "申请设备码失败"
            statusText = "申请失败"
        } else {
            challenge = current
            statusText = "在浏览器打开登录页，输入上面的码批准"

            while (!finished) {
                delay(2000)
                val result = runCatching { app.api.pollDevice(current) }
                val payload = result.getOrNull()
                if (payload == null) {
                    error = result.exceptionOrNull()?.message ?: "轮询失败"
                    break
                }
                when (DeviceFlowStatus.from(payload.status)) {
                    DeviceFlowStatus.APPROVED -> {
                        val apiKey = payload.apiKey
                        if (apiKey.isNullOrBlank()) {
                            error = "服务器说已批准，但没给密钥，请重试"
                            break
                        }
                        app.updateCredentials(
                            DeviceCredentials(
                                apiKey = apiKey,
                                deviceId = payload.deviceId ?: "",
                                username = payload.username,
                            ),
                        )
                        finished = true
                        statusText = "登录成功"
                    }
                    DeviceFlowStatus.PENDING, DeviceFlowStatus.UNKNOWN -> Unit
                    DeviceFlowStatus.DENIED -> {
                        error = "你拒绝了这次登录"
                        break
                    }
                    DeviceFlowStatus.EXPIRED -> {
                        error = "设备码已过期，请重试"
                        break
                    }
                    DeviceFlowStatus.CLAIMED -> {
                        error = "设备码已被使用，请重试"
                        break
                    }
                }
            }
        }
    }

    AlertDialog(
        onDismissRequest = {
            if (!finished) onDismiss()
        },
        title = { Text("设备码登录") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (error != null) {
                    Text(error.orEmpty(), color = MaterialTheme.colorScheme.error)
                } else if (finished) {
                    Text("登录成功，可以关闭这个窗口了。")
                } else if (challenge == null) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(Modifier.padding(end = 12.dp))
                        Text(statusText)
                    }
                } else {
                    Text("在任意设备上打开登录页，输入这个码：")
                    Text(
                        text = challenge?.displayCode.orEmpty(),
                        style = MaterialTheme.typography.headlineMedium,
                        fontFamily = FontFamily.Monospace,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Text(
                        "有效期约 ${challenge?.expiresIn ?: 0} 秒",
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    TextButton(onClick = { challenge?.let(::openLoginPage) }) {
                        Text("打开登录页")
                    }
                    Text(
                        statusText,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        },
        confirmButton = {
            if (finished) {
                TextButton(onClick = onDismiss) { Text("完成") }
            } else {
                TextButton(
                    onClick = {
                        onDismiss()
                        scope.launch { app.refreshServerStatus() }
                    },
                ) { Text("取消") }
            }
        },
    )
}

private const val ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"

/** 8 位设备码，中间加连字符；字符集去掉容易看错的 0O1I（和后端 / iOS 一致）。 */
private fun generateUserCode(): String {
    val random = SecureRandom()
    val chars = (0 until 8).map { ALPHABET[random.nextInt(ALPHABET.length)] }
    return chars.take(4).joinToString("") + "-" + chars.drop(4).joinToString("")
}

/** 32 字节随机数的十六进制。 */
private fun generatePollSecret(): String {
    val bytes = ByteArray(32).also { SecureRandom().nextBytes(it) }
    return bytes.joinToString("") { "%02x".format(it) }
}
