import { create } from 'zustand';
import { api, isAbortError } from '../lib/api';
import { audioUrl } from '../lib/gateway';
import { buildTimeline, detectChorusTime, parseEnhanced, parseLrc } from '../lib/lyrics';
import { loadCachedLyric, saveCachedLyric } from '../lib/lyricsCache';
import type { EnhancedLyric, LyricLine, PlaybackMode, Song } from '../types';
import { useSessionStore } from './session';
import { toast } from './toast';

const VOLUME_KEY = 'tonicuisc.volume';
const MODE_KEY = 'tonicuisc.mode';

/** 产品固定的输出音量上限：最高 85%，界面上不提供放开到 100% 的入口。 */
export const MAX_VOLUME = 0.85;

const audio = new Audio();
audio.preload = 'auto';

/// 歌词逐帧对齐用：直接读 `<audio>` 的当前时间，比 `elapsed`（4Hz）精确得多。
export function playbackTime(): number {
  return Number.isFinite(audio.currentTime) ? audio.currentTime : 0;
}

let initialized = false;
let listenedSeconds = 0;
let unreportedSeconds = 0;
let lastTime = 0;
let consecutiveErrors = 0;
let lyricsToken = 0;

function savedVolume(): number {
  const stored = localStorage.getItem(VOLUME_KEY);
  if (stored === null) return 0.8;
  const raw = Number(stored);
  return Number.isFinite(raw) && raw >= 0 ? Math.min(raw, MAX_VOLUME) : 0.8;
}

function savedMode(): PlaybackMode {
  const raw = localStorage.getItem(MODE_KEY);
  return raw === 'repeatAll' || raw === 'repeatOne' || raw === 'shuffle' ? raw : 'sequential';
}

interface PlayerState {
  queue: Song[];
  index: number;
  current: Song | null;
  playing: boolean;
  elapsed: number;
  buffered: number;
  duration: number;
  volume: number;
  mode: PlaybackMode;
  paneOpen: boolean;
  lyrics: LyricLine[];
  lyricsEnhanced: boolean;
  lyricsLoading: boolean;
  lyricsOffset: number;
  /// 副歌起始时间（秒），用于在进度条上画标记点。
  chorusTime: number | null;

  play: (song: Song, queue: Song[]) => void;
  playAll: (queue: Song[]) => void;
  toggle: () => void;
  next: (auto?: boolean) => void;
  prev: () => void;
  seek: (time: number) => void;
  setVolume: (volume: number) => void;
  setMode: (mode: PlaybackMode) => void;
  togglePane: () => void;
  playNext: (song: Song) => void;
}

export const usePlayerStore = create<PlayerState>()((set, get) => ({
  queue: [],
  index: -1,
  current: null,
  playing: false,
  elapsed: 0,
  buffered: 0,
  duration: 0,
  volume: savedVolume(),
  mode: savedMode(),
  paneOpen: false,
  lyrics: [],
  lyricsEnhanced: false,
  lyricsLoading: false,
  lyricsOffset: 0,
  chorusTime: null,

  play(song, queue) {
    const index = Math.max(queue.findIndex((item) => item.id === song.id), 0);
    const safeQueue = queue.length ? queue : [song];
    loadSong(song, safeQueue, index, true);
  },

  playAll(queue) {
    if (queue.length === 0) return;
    loadSong(queue[0], queue, 0, true);
  },

  toggle() {
    if (!get().current) return;
    if (audio.paused) {
      audio.play().catch((error: Error) => {
        if (!isAbortError(error)) toast(`播放失败：${error.message}`, 'error');
      });
    } else {
      audio.pause();
    }
  },

  next(auto = false) {
    const { queue, index, mode } = get();
    if (queue.length === 0) return;

    if (auto && mode === 'repeatOne') {
      audio.currentTime = 0;
      audio.play().catch(() => {});
      return;
    }

    let target = index + 1;
    if (mode === 'shuffle' && queue.length > 1) {
      do {
        target = Math.floor(Math.random() * queue.length);
      } while (target === index);
    } else if (target >= queue.length) {
      if (mode === 'repeatAll') {
        target = 0;
      } else {
        flushListen();
        audio.pause();
        set({ playing: false });
        return;
      }
    }
    loadSong(queue[target], queue, target, true);
  },

  prev() {
    const { queue, index } = get();
    if (queue.length === 0) return;
    if (audio.currentTime > 3) {
      get().seek(0);
      return;
    }
    let target = index - 1;
    if (target < 0) target = queue.length - 1;
    loadSong(queue[target], queue, target, true);
  },

  seek(time) {
    if (!get().current) return;
    const duration = audio.duration;
    const clamped = Math.max(0, Math.min(time, Number.isFinite(duration) ? duration : time));
    audio.currentTime = clamped;
    lastTime = clamped;
    set({ elapsed: clamped });
  },

  setVolume(volume) {
    const clamped = Math.max(0, Math.min(MAX_VOLUME, volume));
    audio.volume = clamped;
    localStorage.setItem(VOLUME_KEY, String(clamped));
    set({ volume: clamped });
  },

  setMode(mode) {
    localStorage.setItem(MODE_KEY, mode);
    set({ mode });
  },

  togglePane() {
    set({ paneOpen: !get().paneOpen });
  },

  playNext(song) {
    const { queue, index, current } = get();
    if (!current) {
      get().play(song, [song]);
      return;
    }
    const filtered = queue.filter((item) => item.id !== song.id);
    const insertAt = Math.max(index + 1, 0);
    filtered.splice(insertAt, 0, song);
    set({ queue: filtered, index: filtered.findIndex((item) => item.id === current.id) });
    toast(`已加入下一首：${song.name}`, 'success');
  },
}));

function flushListen(): void {
  const current = usePlayerStore.getState().current;
  const seconds = Math.floor(listenedSeconds);
  listenedSeconds = 0;
  unreportedSeconds = 0;
  if (seconds < 5 || !current) return;
  if (!useSessionStore.getState().authenticated) return;
  api.post('/api/listen', { song_id: current.id, seconds }).catch(() => {});
}

function reportHistory(song: Song): void {
  if (!useSessionStore.getState().authenticated) return;
  api.post('/api/library/history', { song_id: song.id }).catch(() => {});
}

function applyLyrics(lines: LyricLine[], enhanced: boolean, offsetSeconds: number): void {
  const duration = usePlayerStore.getState().duration;
  const rows = buildTimeline(lines);
  const rawChorus = detectChorusTime(rows, duration);
  const chorusTime = rawChorus !== null ? Math.max(rawChorus - offsetSeconds, 0) : null;
  usePlayerStore.setState({
    lyrics: lines,
    lyricsEnhanced: enhanced,
    lyricsLoading: false,
    lyricsOffset: offsetSeconds,
    chorusTime,
  });
}

function loadSong(song: Song, queue: Song[], index: number, autoplay: boolean): void {
  flushListen();
  lastTime = 0;
  unreportedSeconds = 0;
  ++lyricsToken;

  usePlayerStore.setState({
    queue,
    index,
    current: song,
    elapsed: 0,
    buffered: 0,
    duration: song.duration_s || 0,
    lyrics: [],
    lyricsEnhanced: false,
    lyricsLoading: true,
    lyricsOffset: 0,
    chorusTime: null,
  });

  audio.src = audioUrl(song.id);
  audio.volume = usePlayerStore.getState().volume;
  audio.load();
  if (autoplay) {
    audio.play().catch((error: Error) => {
      if (isAbortError(error)) return;
      usePlayerStore.setState({ playing: false });
      toast(`播放失败：${error.message}`, 'error');
    });
  }

  reportHistory(song);
  updateMediaSession(song);
  void loadLyrics(song.id);
  // 后台预取队列下一首的歌词，切歌直接 0ms 秒出
  if (index + 1 < queue.length) {
    void prefetchLyric(queue[index + 1].id);
  }
}

async function prefetchLyric(songId: string): Promise<void> {
  if (await loadCachedLyric(songId)) return;
  try {
    const payload = await api.get<EnhancedLyric>(`/api/lyric/${encodeURIComponent(songId)}`, {
      query: { format: 'enhanced' },
    });
    if (payload.ready && (payload.lines?.length ?? 0) > 0) {
      void saveCachedLyric(songId, payload);
    }
  } catch {
    // 预取失败静默忽略
  }
}

function updateMediaSession(song: Song): void {
  if (!('mediaSession' in navigator)) return;
  try {
    const artwork = song.cover_url
      ? [{ src: song.cover_url, sizes: '512x512', type: 'image/jpeg' }]
      : [];
    navigator.mediaSession.metadata = new MediaMetadata({
      title: song.name,
      artist: song.singers,
      album: song.album,
      artwork,
    });
  } catch {
    // 部分 WebView2 版本不支持 MediaSession
  }
}

/// 歌词秒开策略：
/// 1) 先查本机内存 + 磁盘缓存（0ms，离线可用）；
/// 2) 立刻请求 `?format=enhanced`（服务端命中 Redis 约 10ms，不再白等 2 秒）；
/// 3) 仅当服务端返回 `ready: false` 时才按 2 秒间隔轮询，期间用纯文本 LRC 垫底。
async function loadLyrics(songId: string): Promise<void> {
  const token = lyricsToken;

  const cached = await loadCachedLyric(songId);
  if (token !== lyricsToken) return;
  if (cached) {
    const parsed = parseEnhanced(cached);
    if (parsed.length > 0) {
      applyLyrics(parsed, true, (cached.offset_ms ?? 0) / 1000);
      return;
    }
  }

  let plainLoaded = false;
  const loadPlainFallback = async () => {
    if (plainLoaded) return;
    plainLoaded = true;
    try {
      const text = await api.text(`/api/lyric/${encodeURIComponent(songId)}`);
      if (token !== lyricsToken) return;
      const lines = parseLrc(text);
      if (lines.length > 0 && !usePlayerStore.getState().lyricsEnhanced) {
        applyLyrics(lines, false, 0);
      }
    } catch {
      // ignore
    }
  };

  for (let attempt = 0; attempt < 12; attempt += 1) {
    if (attempt > 0) {
      if (attempt === 1) void loadPlainFallback();
      await new Promise((resolve) => window.setTimeout(resolve, 800));
      if (token !== lyricsToken) return;
    }
    try {
      const payload = await api.get<EnhancedLyric>(`/api/lyric/${encodeURIComponent(songId)}`, {
        query: { format: 'enhanced' },
      });
      if (token !== lyricsToken) return;
      if (payload.ready && (payload.lines?.length ?? 0) > 0) {
        const parsed = parseEnhanced(payload);
        if (parsed.length > 0) {
          applyLyrics(parsed, true, (payload.offset_ms ?? 0) / 1000);
          void saveCachedLyric(songId, payload);
          return;
        }
      }
    } catch {
      if (attempt === 0) void loadPlainFallback();
    }
  }

  if (token === lyricsToken) {
    usePlayerStore.setState({ lyricsLoading: false });
  }
}

function readBufferedEnd(): number {
  try {
    if (audio.buffered.length === 0) return 0;
    const current = audio.currentTime || 0;
    for (let i = 0; i < audio.buffered.length; i += 1) {
      if (audio.buffered.start(i) <= current + 1 && audio.buffered.end(i) >= current) {
        return audio.buffered.end(i);
      }
    }
    return audio.buffered.end(audio.buffered.length - 1);
  } catch {
    return 0;
  }
}

/// App 启动时调用一次：绑定 audio 事件与媒体键。
export function initPlayer(): void {
  if (initialized) return;
  initialized = true;

  audio.volume = usePlayerStore.getState().volume;

  audio.addEventListener('timeupdate', () => {
    const time = audio.currentTime;
    const delta = time - lastTime;
    if (delta > 0 && delta < 2) {
      listenedSeconds += delta;
      unreportedSeconds += delta;
      if (unreportedSeconds >= 20) {
        flushListen();
      }
    }
    lastTime = time;
    usePlayerStore.setState({
      elapsed: time,
      buffered: readBufferedEnd(),
      duration: Number.isFinite(audio.duration) ? audio.duration : usePlayerStore.getState().duration,
    });
  });

  audio.addEventListener('progress', () => {
    usePlayerStore.setState({ buffered: readBufferedEnd() });
  });

  audio.addEventListener('playing', () => {
    consecutiveErrors = 0;
    usePlayerStore.setState({ playing: true });
  });

  audio.addEventListener('play', () => {
    usePlayerStore.setState({ playing: true });
  });

  audio.addEventListener('pause', () => {
    usePlayerStore.setState({ playing: false });
    flushListen();
  });

  audio.addEventListener('ended', () => {
    flushListen();
    usePlayerStore.getState().next(true);
  });

  audio.addEventListener('error', () => {
    if (!audio.src) return;
    consecutiveErrors += 1;
    toast('这首歌播放失败，正在尝试下一首', 'error');
    if (consecutiveErrors < 3) {
      window.setTimeout(() => {
        if (usePlayerStore.getState().current) {
          usePlayerStore.getState().next(true);
        }
      }, 900);
    } else {
      audio.pause();
      usePlayerStore.setState({ playing: false });
    }
  });

  window.addEventListener('beforeunload', () => flushListen());

  if ('mediaSession' in navigator) {
    const actions: Array<[MediaSessionAction, MediaSessionActionHandler]> = [
      ['play', () => usePlayerStore.getState().toggle()],
      ['pause', () => usePlayerStore.getState().toggle()],
      ['previoustrack', () => usePlayerStore.getState().prev()],
      ['nexttrack', () => usePlayerStore.getState().next()],
      [
        'seekto',
        (details) => {
          if (typeof details.seekTime === 'number') {
            usePlayerStore.getState().seek(details.seekTime);
          }
        },
      ],
    ];
    for (const [action, handler] of actions) {
      try {
        navigator.mediaSession.setActionHandler(action, handler);
      } catch {
        // ignore
      }
    }
  }
}
