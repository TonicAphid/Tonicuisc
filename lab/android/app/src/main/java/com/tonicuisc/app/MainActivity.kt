package com.tonicuisc.app

import android.Manifest
import android.os.Build
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import com.tonicuisc.app.ui.AppRoot
import com.tonicuisc.app.ui.LocalAppModel
import com.tonicuisc.app.ui.theme.TonicTheme
import androidx.compose.runtime.CompositionLocalProvider

class MainActivity : ComponentActivity() {

    private val notificationPermission = registerForActivityResult(
        ActivityResultContracts.RequestPermission()
    ) { /* 拒绝也不影响播放，只是通知栏不显示 */ }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        // Android 13+ 需要运行时申请通知权限，否则媒体通知不显示
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            notificationPermission.launch(Manifest.permission.POST_NOTIFICATIONS)
        }

        val appModel = (application as TonicApplication).appModel
        setContent {
            TonicTheme {
                CompositionLocalProvider(LocalAppModel provides appModel) {
                    AppRoot()
                }
            }
        }
    }
}
