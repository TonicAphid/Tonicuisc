package com.tonicuisc.app.playback

import android.app.PendingIntent
import android.content.Intent
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService

/**
 * 后台播放服务：持有 media3 的 [MediaSession]，通知栏 / 锁屏 / 蓝牙耳机 / 车机的
 * 播放控制都走它，样式用 media3 默认的。
 *
 * 播放器本身是进程内单例 [AudioPlayer]，Service 只负责「把已经存在的 ExoPlayer 挂到
 * MediaSession 上」。Android 会在有播放（前台通知）时把 Service 拉起来，
 * 进程被杀后也会优先保留带 MediaSession 的进程。
 *
 * Manifest 声明（由集成方负责，这里不改）：
 * ```
 * <service
 *     android:name=".playback.PlaybackService"
 *     android:exported="false"
 *     android:foregroundServiceType="mediaPlayback">
 *     <intent-filter>
 *         <action android:name="androidx.media3.session.MediaSessionService" />
 *     </intent-filter>
 * </service>
 * ```
 * 还需要 `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_MEDIA_PLAYBACK` 权限。
 */
class PlaybackService : MediaSessionService() {

    private var mediaSession: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        // get() 是幂等的：UI 先创建过播放器就复用，没有再建。
        val player = AudioPlayer.get(this).exoPlayer

        val sessionBuilder = MediaSession.Builder(this, player)
        // 点通知回到 App；没有 launcher intent（理论上不会）就不设，不影响播放。
        packageManager.getLaunchIntentForPackage(packageName)?.let { launchIntent ->
            val pendingIntent = PendingIntent.getActivity(
                this,
                0,
                launchIntent.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            sessionBuilder.setSessionActivity(pendingIntent)
        }
        mediaSession = sessionBuilder.build()

        // 本 App 的 UI 直接操作 AudioPlayer，没有常驻的 MediaController 去「连接会话」；
        // 这里主动把会话挂到服务上，否则 media3 不会接管通知栏 / 锁屏。
        // 以后有 MediaController 连接时，onGetSession 返回同一个会话，重复 add 是幂等的。
        mediaSession?.let { addSession(it) }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        mediaSession

    /**
     * 从最近任务里划掉 App：对标 iOS 的收尾——停掉声音、清空队列，不留下一个
     * 「后台还在唱」的幽灵服务。真正的资源释放放在 [onDestroy]。
     *
     * 这里不调用 `super.onTaskRemoved()`：它的默认实现只在「没有播放」时 stopSelf，
     * 而我们要的是**无论如何都停**（和 iOS 从后台划掉就停一致）。
     */
    override fun onTaskRemoved(rootIntent: Intent?) {
        AudioPlayer.peek()?.stop()
        stopSelf()
    }

    override fun onDestroy() {
        // 先拆会话（它会摘掉监听），再释放 ExoPlayer；反过来会留下指向已释放 player 的通知。
        mediaSession?.release()
        mediaSession = null
        AudioPlayer.peek()?.release()
        super.onDestroy()
    }
}
