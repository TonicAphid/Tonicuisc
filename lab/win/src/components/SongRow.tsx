import { useEffect, useState } from 'react';
import type { MouseEvent as ReactMouseEvent } from 'react';
import { createPortal } from 'react-dom';
import {
  AddRegular,
  ArrowNextRegular,
  DeleteRegular,
  HeartFilled,
  HeartRegular,
  MusicNote2Regular,
  PlayRegular,
  StarFilled,
  StarRegular,
} from '@fluentui/react-icons';
import { durationText } from '../lib/format';
import type { Song } from '../types';
import { useLibraryStore } from '../stores/library';
import { usePlayerStore } from '../stores/player';
import PlaylistPicker from './PlaylistPicker';

interface Props {
  song: Song;
  index: number;
  queue: Song[];
  showFavorite?: boolean;
  onRemove?: (song: Song) => void;
  removeLabel?: string;
}

function PlayingBars() {
  return (
    <span className="playing-bars" aria-label="正在播放">
      <span />
      <span />
      <span />
    </span>
  );
}

export default function SongRow({ song, index, queue, showFavorite = false, onRemove, removeLabel }: Props) {
  const isCurrent = usePlayerStore((state) => state.current?.id === song.id);
  const isPlaying = usePlayerStore((state) => state.playing);
  const play = usePlayerStore((state) => state.play);
  const playNext = usePlayerStore((state) => state.playNext);

  const liked = useLibraryStore((state) => state.likeIds.includes(song.id));
  const favorited = useLibraryStore((state) => state.favoriteIds.includes(song.id));
  const toggleLike = useLibraryStore((state) => state.toggleLike);
  const toggleFavorite = useLibraryStore((state) => state.toggleFavorite);

  const [menu, setMenu] = useState<{ x: number; y: number } | null>(null);
  const [pickerOpen, setPickerOpen] = useState(false);

  useEffect(() => {
    if (!menu) return;
    const close = () => setMenu(null);
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') close();
    };
    window.addEventListener('click', close);
    window.addEventListener('contextmenu', close);
    window.addEventListener('scroll', close, true);
    window.addEventListener('keydown', onKeyDown);
    return () => {
      window.removeEventListener('click', close);
      window.removeEventListener('contextmenu', close);
      window.removeEventListener('scroll', close, true);
      window.removeEventListener('keydown', onKeyDown);
    };
  }, [menu]);

  const openMenu = (event: ReactMouseEvent) => {
    event.preventDefault();
    event.stopPropagation();
    const width = 214;
    const height = onRemove ? 320 : 282;
    setMenu({
      x: Math.min(event.clientX, window.innerWidth - width - 8),
      y: Math.min(event.clientY, window.innerHeight - height - 8),
    });
  };

  const meta = [song.singers, song.album].filter((part) => !!part && part.trim().length > 0).join(' · ');

  return (
    <>
      <div
        className={`song-row ${isCurrent ? 'active' : ''}`}
        onClick={() => play(song, queue)}
        onContextMenu={openMenu}
        title={`${song.name}${song.singers ? ` · ${song.singers}` : ''}`}
      >
        <div className="song-row__index">
          {isCurrent && isPlaying ? (
            <PlayingBars />
          ) : isCurrent ? (
            <span style={{ color: 'var(--accent)' }}>{index + 1}</span>
          ) : (
            index + 1
          )}
        </div>
        <div className="song-row__cover">
          {song.cover_url ? <img src={song.cover_url} alt="" loading="lazy" /> : <MusicNote2Regular />}
        </div>
        <div className="song-row__main">
          <div className="song-row__name">
            <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>{song.name}</span>
            {song.source_label ? <span className="badge">{song.source_label}</span> : null}
          </div>
          <div className="song-row__meta">{meta || '未知歌手'}</div>
        </div>
        <div className="song-row__duration">{song.duration || durationText(song.duration_s)}</div>
        <div className={`song-row__actions ${liked || favorited ? 'pinned' : ''}`}>
          <button
            className={`row-icon ${liked ? 'liked' : ''}`}
            title={liked ? '取消喜欢' : '喜欢'}
            aria-label={liked ? '取消喜欢' : '喜欢'}
            onClick={(event) => {
              event.stopPropagation();
              void toggleLike(song);
            }}
          >
            {liked ? <HeartFilled /> : <HeartRegular />}
          </button>
          {showFavorite ? (
            <button
              className={`row-icon ${favorited ? 'favorited' : ''}`}
              title={favorited ? '取消收藏' : '收藏'}
              aria-label={favorited ? '取消收藏' : '收藏'}
              onClick={(event) => {
                event.stopPropagation();
                void toggleFavorite(song);
              }}
            >
              {favorited ? <StarFilled /> : <StarRegular />}
            </button>
          ) : null}
          <button
            className="row-icon"
            title="添加到歌单"
            aria-label="添加到歌单"
            onClick={(event) => {
              event.stopPropagation();
              setPickerOpen(true);
            }}
          >
            <AddRegular />
          </button>
        </div>
      </div>

      {menu
        ? createPortal(
            <div
              className="context-menu"
              style={{ left: menu.x, top: menu.y }}
              onClick={(event) => event.stopPropagation()}
              onMouseDown={(event) => event.stopPropagation()}
            >
              <div className="context-label">{song.name}</div>
              <button
                className="context-item"
                onClick={() => {
                  setMenu(null);
                  play(song, queue);
                }}
              >
                <PlayRegular /> 播放
              </button>
              <button
                className="context-item"
                onClick={() => {
                  setMenu(null);
                  playNext(song);
                }}
              >
                <ArrowNextRegular /> 下一首播放
              </button>
              <div className="context-sep" />
              <button
                className="context-item"
                onClick={() => {
                  setMenu(null);
                  void toggleLike(song);
                }}
              >
                {liked ? <HeartFilled /> : <HeartRegular />} {liked ? '取消喜欢' : '喜欢'}
              </button>
              <button
                className="context-item"
                onClick={() => {
                  setMenu(null);
                  void toggleFavorite(song);
                }}
              >
                {favorited ? <StarFilled /> : <StarRegular />} {favorited ? '取消收藏' : '收藏'}
              </button>
              <button
                className="context-item"
                onClick={() => {
                  setMenu(null);
                  setPickerOpen(true);
                }}
              >
                <AddRegular /> 添加到歌单…
              </button>
              {onRemove ? (
                <>
                  <div className="context-sep" />
                  <button
                    className="context-item danger"
                    onClick={() => {
                      setMenu(null);
                      onRemove(song);
                    }}
                  >
                    <DeleteRegular /> {removeLabel ?? '移除'}
                  </button>
                </>
              ) : null}
            </div>,
            document.body,
          )
        : null}

      {pickerOpen ? <PlaylistPicker song={song} onClose={() => setPickerOpen(false)} /> : null}
    </>
  );
}
