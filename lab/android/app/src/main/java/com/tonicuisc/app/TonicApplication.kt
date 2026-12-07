package com.tonicuisc.app

import android.app.Application
import com.tonicuisc.app.session.AppModel

/**
 * 进程入口：只负责创建全局唯一的 [AppModel]。
 *
 * 播放器（AudioPlayer）由 media3 的 MediaSessionService 持有，应用里通过
 * `AudioPlayer.instance` 访问，避免 Activity 重建把播放状态丢掉。
 */
class TonicApplication : Application() {
    lateinit var appModel: AppModel
        private set

    override fun onCreate() {
        super.onCreate()
        appModel = AppModel(this)
    }
}
