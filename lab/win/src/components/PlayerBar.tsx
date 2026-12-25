import { useState } from 'react';
import type { CSSProperties, ReactNode } from 'react';
import {
  ArrowRepeat1Regular,
  ArrowRepeatAllRegular,
  ArrowRightRegular,
  ArrowShuffleRegular,
  ChevronUpRegular,
  HeartFilled,
  HeartRegular,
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
import { useLibraryStore } from '../stores/library';
import { MAX_VOLUME, usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';
import PlayerScrubber from './PlayerScrubber';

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
  const buffered = usePlayerStore((state) => state.buffered);
  const duration = usePlayerStore((state) => state.duration);
  const chorusTime = usePlayerStore((state) => state.chorusTime);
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

  const authenticated = useSessionStore((state) => state.authenticated);
  const openLogin = useSessionStore((state) => state.openLogin);
  const likeIds = useLibraryStore((state) => state.likeIds);
  const toggleLike = useLibraryStore((state) => state.toggleLike);

  const [volumeDrag, setVolumeDrag] = useState<number | null>(null);

  const total = duration || current?.duration_s || 0;
  const shownVolume = volumeDrag ?? volume;
  const modeMeta = MODE_META[mode];
  const isLiked = current ? likeIds.includes(current.id) : false;

  const cycleMode = () => {
    const index = MODE_ORDER.indexOf(mode);
    const nextMode = MODE_ORDER[(index + 1) % MODE_ORDER.length];
    setMode(nextMode);
    toast(MODE_META[nextMode].label);
  };

  return (
    <footer className="player-bar">
      <div className="player-left">
        <div
          className="player-track"
          style={{ cursor: current ? 'pointer' : 'default' }}
          onClick={() => {
            if (current && !paneOpen) togglePane();
          }}
          title={current ? '展开全屏歌词与播放页' : '还没有播放歌曲'}
        >
          <div className="player-cover">
            {current?.cover_url ? <img src={current.cover_url} alt="" /> : <MusicNote2Regular />}
            {current ? (
              <span className="player-cover__hover" aria-hidden="true">
                <ChevronUpRegular />
              </span>
            ) : null}
          </div>
          <div className="player-titles">
            <div className="player-title">{current?.name ?? '未在播放'}</div>
            <div className="player-artist">{current?.singers ?? '从推荐或搜索里挑一首歌'}</div>
          </div>
        </div>
        {current ? (
          <button
            className={`control-button ${isLiked ? 'is-liked' : ''}`}
            onClick={() => {
              if (!authenticated) openLogin();
              else void toggleLike(current);
            }}
            title={isLiked ? '取消喜欢' : '喜欢'}
          >
            {isLiked ? <HeartFilled /> : <HeartRegular />}
          </button>
        ) : null}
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
          <span className="time">{formatTime(elapsed)}</span>
          <PlayerScrubber
            elapsed={elapsed}
            buffered={buffered}
            duration={total}
            chorusTime={chorusTime}
            disabled={!current}
            onSeek={seek}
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
            title={paneOpen ? '收起播放页' : '展开歌词与队列'}
          >
            <TextBulletListRegular />
          </button>
        </div>
      </div>
    </footer>
  );
}
