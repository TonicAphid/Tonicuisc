import { useState } from 'react';
import type { CSSProperties } from 'react';
import {
  ChevronDownRegular,
  DismissRegular,
  HeartFilled,
  HeartRegular,
  MusicNote2Regular,
  NextRegular,
  PauseRegular,
  PlayRegular,
  PreviousRegular,
  Speaker2Regular,
  SpeakerMuteRegular,
  StarFilled,
  StarRegular,
  TextBulletListRegular,
} from '@fluentui/react-icons';
import { formatTime } from '../lib/format';
import { MODE_META, MODE_ORDER } from './PlayerBar';
import { useLibraryStore } from '../stores/library';
import { MAX_VOLUME, usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';
import FluidBackdrop from './FluidBackdrop';
import LyricsPane from './LyricsPane';
import PlayerScrubber from './PlayerScrubber';
import WindowControls from './WindowControls';

/// 全屏沉浸播放页（Apple Music 风格）：封面动态氛围背景 + 左侧控制与副歌进度条 + 右侧渐变蒙版逐字歌词。
export default function NowPlayingPane() {
  const open = usePlayerStore((state) => state.paneOpen);
  const current = usePlayerStore((state) => state.current);
  const queue = usePlayerStore((state) => state.queue);
  const index = usePlayerStore((state) => state.index);
  const playing = usePlayerStore((state) => state.playing);
  const elapsed = usePlayerStore((state) => state.elapsed);
  const buffered = usePlayerStore((state) => state.buffered);
  const duration = usePlayerStore((state) => state.duration);
  const chorusTime = usePlayerStore((state) => state.chorusTime);
  const volume = usePlayerStore((state) => state.volume);
  const mode = usePlayerStore((state) => state.mode);
  const toggle = usePlayerStore((state) => state.toggle);
  const next = usePlayerStore((state) => state.next);
  const prev = usePlayerStore((state) => state.prev);
  const seek = usePlayerStore((state) => state.seek);
  const setVolume = usePlayerStore((state) => state.setVolume);
  const setMode = usePlayerStore((state) => state.setMode);
  const play = usePlayerStore((state) => state.play);
  const togglePane = usePlayerStore((state) => state.togglePane);

  const authenticated = useSessionStore((state) => state.authenticated);
  const openLogin = useSessionStore((state) => state.openLogin);
  const likedIds = useLibraryStore((state) => state.likeIds);
  const favoriteIds = useLibraryStore((state) => state.favoriteIds);
  const toggleLike = useLibraryStore((state) => state.toggleLike);
  const toggleFavorite = useLibraryStore((state) => state.toggleFavorite);

  const [queueOpen, setQueueOpen] = useState(false);
  const [volumeDrag, setVolumeDrag] = useState<number | null>(null);

  if (!open) return null;

  const total = duration || current?.duration_s || 0;
  const shownVolume = volumeDrag ?? volume;
  const modeMeta = MODE_META[mode];
  const isLiked = current ? likedIds.includes(current.id) : false;
  const isFav = current ? favoriteIds.includes(current.id) : false;

  const cycleMode = () => {
    const nextMode = MODE_ORDER[(MODE_ORDER.indexOf(mode) + 1) % MODE_ORDER.length];
    setMode(nextMode);
    toast(MODE_META[nextMode].label);
  };

  const handleToggleLib = (kind: 'like' | 'favorite') => {
    if (!current) return;
    if (!authenticated) {
      openLogin();
      return;
    }
    if (kind === 'like') void toggleLike(current);
    else void toggleFavorite(current);
  };

  return (
    <section className="now-view" aria-label="正在播放">
      {/* 流体 Canvas 渐变背景 + 柔和封面纹理 */}
      <FluidBackdrop coverUrl={current?.cover_url} />

      <header className="now-view__bar" data-tauri-drag-region>
        <button className="icon-button now-view__ghost-btn" onClick={togglePane} title="收起播放页（Esc）">
          <ChevronDownRegular />
        </button>
        <span className="now-view__label">正在播放</span>
        <div className="now-view__spacer" />
        <button
          className={`icon-button now-view__ghost-btn ${queueOpen ? 'is-active' : ''}`}
          onClick={() => setQueueOpen((value) => !value)}
          title="播放列表"
        >
          <TextBulletListRegular />
        </button>
        <WindowControls />
      </header>

      {current ? (
        <div className="now-view__body">
          <div className="np-left">
            <div className={`np-cover-big ${playing ? 'is-playing' : ''}`}>
              {current.cover_url ? <img src={current.cover_url} alt="" /> : <MusicNote2Regular />}
            </div>

            <div className="np-meta-row">
              <div className="np-titles">
                <div className="np-song" title={current.name}>
                  {current.name}
                </div>
                <div className="np-artist" title={`${current.singers}${current.album ? ` · ${current.album}` : ''}`}>
                  {current.singers}
                  {current.album ? ` · ${current.album}` : ''}
                </div>
              </div>
              <div className="np-quick-actions">
                <button
                  className={`np-circle-btn ${isLiked ? 'is-liked' : ''}`}
                  onClick={() => handleToggleLib('like')}
                  title={isLiked ? '取消喜欢' : '喜欢'}
                >
                  {isLiked ? <HeartFilled /> : <HeartRegular />}
                </button>
                <button
                  className={`np-circle-btn ${isFav ? 'is-fav' : ''}`}
                  onClick={() => handleToggleLib('favorite')}
                  title={isFav ? '取消收藏' : '收藏'}
                >
                  {isFav ? <StarFilled /> : <StarRegular />}
                </button>
              </div>
            </div>

            <div className="np-progress">
              <PlayerScrubber
                elapsed={elapsed}
                buffered={buffered}
                duration={total}
                chorusTime={chorusTime}
                immersive
                onSeek={seek}
              />
              <div className="np-times">
                <span>{formatTime(elapsed)}</span>
                {chorusTime !== null ? (
                  <button
                    type="button"
                    className="np-chorus-pill"
                    onClick={() => seek(chorusTime)}
                    title="点击跳转到副歌"
                  >
                    副歌 {formatTime(chorusTime)}
                  </button>
                ) : null}
                <span>{formatTime(total)}</span>
              </div>
            </div>

            <div className="np-transport">
              <button className="np-ctrl" onClick={prev} title="上一首（Ctrl+←）">
                <PreviousRegular />
              </button>
              <button
                className="np-ctrl np-ctrl--play"
                onClick={toggle}
                title={playing ? '暂停（空格）' : '播放（空格）'}
              >
                {playing ? <PauseRegular /> : <PlayRegular />}
              </button>
              <button className="np-ctrl" onClick={() => next()} title="下一首（Ctrl+→）">
                <NextRegular />
              </button>
            </div>

            <div className="np-bottom">
              <button className="np-chip" onClick={cycleMode} title={`播放模式：${modeMeta.label}`}>
                {modeMeta.icon}
                <span>{modeMeta.label}</span>
              </button>

              <div className="np-vol-wrap">
                <button
                  className="np-chip np-chip--icon"
                  onClick={() => setVolume(volume > 0 ? 0 : 0.8)}
                  title={volume > 0 ? '静音' : '恢复音量'}
                >
                  {volume > 0 ? <Speaker2Regular /> : <SpeakerMuteRegular />}
                </button>
                <input
                  className="range range--immersive np-volume"
                  type="range"
                  min={0}
                  max={MAX_VOLUME}
                  step={0.01}
                  value={shownVolume}
                  style={{ '--fill': `${(shownVolume / MAX_VOLUME) * 100}%` } as CSSProperties}
                  aria-label="音量"
                  onChange={(event) => {
                    const value = Number(event.target.value);
                    setVolumeDrag(value);
                    setVolume(value);
                  }}
                  onPointerUp={() => setVolumeDrag(null)}
                  onBlur={() => setVolumeDrag(null)}
                />
              </div>

              <button
                className={`np-chip ${queueOpen ? 'active' : ''}`}
                onClick={() => setQueueOpen((value) => !value)}
                title="播放列表"
              >
                <TextBulletListRegular />
                <span>{queue.length}</span>
              </button>
            </div>
          </div>

          <div className="np-right">
            <LyricsPane />
          </div>
        </div>
      ) : (
        <div className="now-view__empty">还没有播放歌曲，从推荐或搜索里挑一首</div>
      )}

      {queueOpen ? (
        <aside className="queue-drawer" aria-label="播放队列">
          <div className="queue-drawer__head">
            <span>播放队列（{queue.length}）</span>
            <button className="icon-button now-view__ghost-btn" onClick={() => setQueueOpen(false)} aria-label="关闭队列">
              <DismissRegular />
            </button>
          </div>
          <div className="queue-drawer__list">
            {queue.map((song, idx) => (
              <button
                key={`${song.id}-${idx}`}
                type="button"
                className={`queue-item ${idx === index ? 'is-current' : ''}`}
                onClick={() => play(song, queue)}
              >
                <div className="queue-item__cover">
                  {song.cover_url ? <img src={song.cover_url} alt="" /> : <MusicNote2Regular />}
                </div>
                <div className="queue-item__meta">
                  <div className="queue-item__name">{song.name}</div>
                  <div className="queue-item__artist">{song.singers}</div>
                </div>
                <span className="queue-item__dur">{song.duration || formatTime(song.duration_s)}</span>
              </button>
            ))}
          </div>
        </aside>
      ) : null}
    </section>
  );
}
