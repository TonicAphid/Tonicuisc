package com.tonicuisc.app.ui.player

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.tonicuisc.app.data.lyrics.LyricsTimeline
import com.tonicuisc.app.data.net.TonicApi
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

enum class LyricsState { IDLE, LOADING, READY, UNAVAILABLE }

/**
 * 歌词加载（对标 iOS `LyricsModel`）。
 *
 * 服务端 `/api/lyric?format=enhanced` 是「有结论才返回」：没抓完时 `ready == false`，
 * 所以这里最多轮询 20 秒；拿不到就显示「暂无歌词」，不阻塞播放页。
 */
class LyricsController(private val api: TonicApi) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var job: Job? = null
    private var songId: String? = null

    var timeline by mutableStateOf(LyricsTimeline.empty)
        private set
    var state by mutableStateOf(LyricsState.IDLE)
        private set

    fun load(id: String) {
        if (songId == id) return
        job?.cancel()
        songId = id
        timeline = LyricsTimeline.empty
        state = LyricsState.LOADING
        job = scope.launch {
            runCatching {
                var lyrics = api.lyrics(id)
                var attempts = 0
                while (!lyrics.ready && attempts < 10) {
                    delay(2_000)
                    lyrics = api.lyrics(id)
                    attempts++
                }
                lyrics
            }.onSuccess { lyrics ->
                if (songId != id) return@onSuccess
                val built = LyricsTimeline(lyrics)
                timeline = built
                state = if (built.hasLines) LyricsState.READY else LyricsState.UNAVAILABLE
            }.onFailure {
                if (songId == id) state = LyricsState.UNAVAILABLE
            }
        }
    }

    fun reset() {
        job?.cancel()
        job = null
        songId = null
        timeline = LyricsTimeline.empty
        state = LyricsState.IDLE
    }
}
