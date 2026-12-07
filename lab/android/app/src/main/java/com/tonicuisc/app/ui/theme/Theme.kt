package com.tonicuisc.app.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

/**
 * 设计令牌（对标 iOS 的 TonicDesign/Tokens.swift）。
 *
 * 客户端整体按「播放页压暗 + 彩色封面背景」的深色基调设计，
 * 这里给出一份深色配色；浅色只作为系统跟随的兜底，视觉上仍然偏暗。
 */
private val Accent = Color(0xFF5B8CFF)
private val AccentSoft = Color(0x335B8CFF)
private val Background = Color(0xFF0B0B0F)
private val Surface = Color(0xFF17171D)
private val Separator = Color(0xFF2A2A33)

val TonicColor = object {
    val accent: Color get() = Accent
    val accentSoft: Color get() = AccentSoft
    val separator: Color get() = Separator
}

private val DarkColors = darkColorScheme(
    primary = Accent,
    onPrimary = Color.White,
    primaryContainer = AccentSoft,
    secondary = Color(0xFF9AA4B2),
    background = Background,
    onBackground = Color.White,
    surface = Surface,
    onSurface = Color.White,
    surfaceVariant = Color(0xFF1F1F27),
    onSurfaceVariant = Color(0xFFB9BCC6),
    outline = Separator,
)

private val LightColors = lightColorScheme(
    primary = Accent,
    onPrimary = Color.White,
    background = Background,
    onBackground = Color.White,
    surface = Surface,
    onSurface = Color.White,
)

@Composable
fun TonicTheme(content: @Composable () -> Unit) {
    // 官方设计是深色；系统浅色时也保持深色，避免播放页背景割裂。
    MaterialTheme(
        colorScheme = if (isSystemInDarkTheme()) DarkColors else LightColors,
        content = content,
    )
}
