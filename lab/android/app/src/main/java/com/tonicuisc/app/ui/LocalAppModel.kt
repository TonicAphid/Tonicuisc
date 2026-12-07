package com.tonicuisc.app.ui

import androidx.compose.runtime.staticCompositionLocalOf
import com.tonicuisc.app.session.AppModel

/** 全局会话（由 `MainActivity` 通过 `CompositionLocalProvider` 注入）。 */
val LocalAppModel = staticCompositionLocalOf<AppModel> {
    error("LocalAppModel 未提供：请用 CompositionLocalProvider 注入")
}
