import { useEffect, useState } from 'react';
import type { CSSProperties, ReactNode } from 'react';
import {
  ArrowRepeat1Regular,
  ArrowRepeatAllRegular,
  ArrowRightRegular,
  ArrowShuffleRegular,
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
import type { PlaybackMode } from '../types';
import { MAX_VOLUME, usePlayerStore } from '../stores/player';
import { toast } from '../stores/toast';

export const MODE_META: Record<PlaybackMode, { label: string; icon: ReactNode }> = {
  sequential: { label: '顺序播放', icon: <ArrowRightRegular /> },
  repeatAll: { label: '列表循环', icon: <ArrowRepeatAllRegular /> },
  repeatOne: { label: '单曲循环', icon: <ArrowRepeat1Regular /> },
  shuffle: { label: '随机播放', icon: <ArrowShuffleRegular /> },
};

export const MODE_ORDER: PlaybackMode[] = ['sequential', 'repeatAll', 'repeatOne', 'shuffle'];

export default function PlayerBar() {
  const current = usePlayerStore((state) => state.current);
  const playing = usePlayerStore((state) => state.playing);
  const elapsed = usePlayerStore((state) => state.elapsed);
  const duration = usePlayerStore((state) => state.duration);
  const volume = usePlayerStore((state) => state.volume);
  const mode = usePlayerStore((state) => state.mode);
  const paneOpen = usePlayerStore((state) => state.paneOpen);
  const toggle = usePlayerStore((state) => state.toggle);
  const next = usePlayerStore((state) => state.next);
  const prev = usePlayerStore((state) => state.prev);
  const seek = usePlayerStore((state) => state.seek);
  const setVolume = usePlayerStore((state) => state.setVolume);
  const setMode = usePlayerStore((state) => state.setMode);
  const togglePane = usePlayerStore((state) => state.togglePane);

  const [drag, setDrag] = useState<number | null>(null);
  const [volumeDrag, setVolumeDrag] = useState<number | null>(null);

  useEffect(() => {
    setDrag(null);
  }, [current?.id]);

  const total = duration || current?.duration_s || 0;
  const shown = drag ?? elapsed;
  const progress = total > 0 ? Math.min(100, Math.max(0, (shown / total) * 100)) : 0;
  const shownVolume = volumeDrag ?? volume;
  const modeMeta = MODE_META[mode];

  const cycleMode = () => {
    const index = MODE_ORDER.indexOf(mode);
    const nextMode = MODE_ORDER[(index + 1) % MODE_ORDER.length];
    setMode(nextMode);
    toast(MODE_META[nextMode].label);
  };

  return (
    <footer className="player-bar">
      <div
        className="player-track"
        style={{ cursor: current ? 'pointer' : 'default' }}
        onClick={() => {
          if (current && !paneOpen) togglePane();
        }}
        title={current ? '打开歌词与队列' : '还没有播放歌曲'}
      >
        <div className="player-cover">
          {current?.cover_url ? <img src={current.cover_url} alt="" /> : <MusicNote2Regular />}
        </div>
        <div className="player-titles">
          <div className="player-title">{current?.name ?? '未在播放'}</div>
          <div className="player-artist">{current?.singers ?? '从推荐或搜索里挑一首歌'}</div>
        </div>
      </div>

      <div className="player-center">
        <div className="player-controls">
          <button className="control-button" onClick={prev} disabled={!current} title="上一首（Ctrl+←）">
            <PreviousRegular />
          </button>
          <button
            className="control-button control-button--play"
            onClick={toggle}
            disabled={!current}
            title={playing ? '暂停（空格）' : '播放（空格）'}
          >
            {playing ? <PauseRegular /> : <PlayRegular />}
          </button>
          <button className="control-button" onClick={() => next()} disabled={!current} title="下一首（Ctrl+→）">
            <NextRegular />
          </button>
        </div>
        <div className="progress-row">
          <span className="time">{formatTime(shown)}</span>
          <input
            className="range"
            type="range"
            min={0}
            max={total || 0}
            step={0.1}
            value={Math.min(shown, total || 0)}
            disabled={!current}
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
          <span className="time">{formatTime(total)}</span>
        </div>
      </div>

      <div className="player-right">
        <div className="volume">
          <button
            className="control-button"
            onClick={() => setVolume(volume > 0 ? 0 : 0.8)}
            title={volume > 0 ? '静音' : '恢复音量'}
          >
            {volume > 0 ? <Speaker2Regular /> : <SpeakerMuteRegular />}
          </button>
          <input
            className="range"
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
        <div className="player-extra">
          <button className="control-button" onClick={cycleMode} title={`播放模式：${modeMeta.label}`}>
            {modeMeta.icon}
          </button>
          <button
            className={`control-button ${paneOpen ? 'active' : ''}`}
            onClick={togglePane}
            title={paneOpen ? '收起歌词与队列' : '展开歌词与队列'}
            style={paneOpen ? { color: 'var(--accent)' } : undefined}
          >
            <TextBulletListRegular />
          </button>
        </div>
      </div>
    </footer>
  );
}
