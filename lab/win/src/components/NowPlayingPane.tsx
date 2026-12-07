import { useEffect, useState } from 'react';
import type { CSSProperties } from 'react';
import {
  ChevronDownRegular,
  DismissRegular,
  MusicNote2Regular,
  NextRegular,
  PauseRegular,
  PlayRegular,
  PreviousRegular,
  Speaker2Regular,
  SpeakerMuteRegular,
  TextBulletListRegular,
} from '@fluentui/react-icons';
import { formatTime } from '../lib/format';
import { MODE_META, MODE_ORDER } from './PlayerBar';
import { MAX_VOLUME, usePlayerStore } from '../stores/player';
import { toast } from '../stores/toast';
import LyricsPane from './LyricsPane';
import WindowControls from './WindowControls';

/// 全窗口播放页：左侧控制，右侧歌词（iOS 风格滚动）。
export default function NowPlayingPane() {
  const open = usePlayerStore((state) => state.paneOpen);
  const current = usePlayerStore((state) => state.current);
  const queue = usePlayerStore((state) => state.queue);
  const index = usePlayerStore((state) => state.index);
  const playing = usePlayerStore((state) => state.playing);
  const elapsed = usePlayerStore((state) => state.elapsed);
  const duration = usePlayerStore((state) => state.duration);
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

  const [queueOpen, setQueueOpen] = useState(false);
  const [drag, setDrag] = useState<number | null>(null);
  const [volumeDrag, setVolumeDrag] = useState<number | null>(null);

  useEffect(() => {
    setDrag(null);
  }, [current?.id]);

  if (!open) return null;

  const total = duration || current?.duration_s || 0;
  const shown = drag ?? elapsed;
  const progress = total > 0 ? Math.min(100, Math.max(0, (shown / total) * 100)) : 0;
  const shownVolume = volumeDrag ?? volume;
  const modeMeta = MODE_META[mode];

  const cycleMode = () => {
    const nextMode = MODE_ORDER[(MODE_ORDER.indexOf(mode) + 1) % MODE_ORDER.length];
    setMode(nextMode);
    toast(MODE_META[nextMode].label);
  };

  return (
    <section className="now-view" aria-label="正在播放">
      <header className="now-view__bar" data-tauri-drag-region>
        <button className="icon-button" onClick={togglePane} title="收起播放页（Esc）">
          <ChevronDownRegular />
        </button>
        <span className="now-view__label">正在播放</span>
        <div className="now-view__spacer" />
        <button
          className="icon-button"
          onClick={() => setQueueOpen((value) => !value)}
          title="播放列表"
          style={queueOpen ? { color: 'var(--accent)' } : undefined}
        >
          <TextBulletListRegular />
        </button>
        <WindowControls />
      </header>

      {current ? (
        <div className="now-view__body">
          <div className="np-left">
            <div className="np-cover-big">
              {current.cover_url ? <img src={current.cover_url} alt="" /> : <MusicNote2Regular />}
            </div>

            <div className="np-titles">
              <div className="np-song">{current.name}</div>
              <div className="np-artist">
                {current.singers}
                {current.album ? ` · ${current.album}` : ''}
              </div>
            </div>

            <div className="np-progress">
              <input
                className="range"
                type="range"
                min={0}
                max={total || 0}
                step={0.1}
                value={Math.min(shown, total || 0)}
                style={{ '--fill': `${progress}%` } as CSSProperties}
                aria-label="播放进度"
                onChange={(event) => setDrag(Number(event.target.value))}
                onPointerUp={() => {
                  if (drag !== null) {
                    seek(drag);
                    setDrag(null);
                  }
                }}
                onKeyUp={() => {
                  if (drag !== null) {
                    seek(drag);
                    setDrag(null);
                  }
                }}
                onBlur={() => {
                  if (drag !== null) {
                    seek(drag);
                    setDrag(null);
                  }
                }}
              />
              <div className="np-times">
                <span>{formatTime(shown)}</span>
                <span>{formatTime(total)}</span>
              </div>
            </div>

            <div className="np-transport">
              <button className="control-button" onClick={prev} title="上一首（Ctrl+←）">
                <PreviousRegular />
              </button>
              <button
                className="control-button control-button--play"
                onClick={toggle}
                title={playing ? '暂停（空格）' : '播放（空格）'}
              >
                {playing ? <PauseRegular /> : <PlayRegular />}
              </button>
              <button className="control-button" onClick={() => next()} title="下一首（Ctrl+→）">
                <NextRegular />
              </button>
            </div>

            <div className="np-bottom">
              <button className="np-chip" onClick={cycleMode} title={`播放模式：${modeMeta.label}`}>
                {modeMeta.icon}
                {modeMeta.label}
              </button>

              <button
                className="np-chip"
                onClick={() => setVolume(volume > 0 ? 0 : 0.8)}
                title={volume > 0 ? '静音' : '恢复音量'}
              >
                {volume > 0 ? <Speaker2Regular /> : <SpeakerMuteRegular />}
              </button>
              <input
                className="range np-volume"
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

              <button
                className={`np-chip ${queueOpen ? 'active' : ''}`}
                onClick={() => setQueueOpen((value) => !value)}
                title="播放列表"
              >
                <TextBulletListRegular />
                播放列表 · {queue.length}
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
        <aside className="np-queue">
          <header className="np-queue__head">
            <strong>播放列表</strong>
            <span className="hint">{queue.length} 首</span>
            <button className="icon-button" onClick={() => setQueueOpen(false)} title="关闭播放列表">
              <DismissRegular />
            </button>
          </header>

          {queue.length === 0 ? (
            <div className="lyrics-empty">
              <MusicNote2Regular style={{ fontSize: 26 }} />
              <span>队列是空的</span>
            </div>
          ) : (
            <div className="queue-list">
              {queue.map((song, songIndex) => (
                <div
                  key={`${song.id}-${songIndex}`}
                  className={`queue-item ${songIndex === index ? 'active' : ''}`}
                  onClick={() => play(song, queue)}
                  title={`${song.name} · ${song.singers}`}
                >
                  <span className="queue-index">
                    {songIndex === index ? (playing ? '♪' : '❚❚') : songIndex + 1}
                  </span>
                  <span style={{ minWidth: 0 }}>
                    <div className="queue-item__name">{song.name}</div>
                    <div className="queue-item__artist">{song.singers}</div>
                  </span>
                  <span className="hint">{song.duration}</span>
                </div>
              ))}
            </div>
          )}
        </aside>
      ) : null}
    </section>
  );
}
