import { useCallback, useEffect, useState } from 'react';
import { AddRegular, CheckmarkRegular, DismissRegular, FolderRegular } from '@fluentui/react-icons';
import { api } from '../lib/api';
import type { Playlist, Song } from '../types';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';
import CreatePlaylistDialog from './CreatePlaylistDialog';
import { EmptyState, ErrorState, LoadingRows } from './StateViews';

interface Props {
  song: Song;
  onClose: () => void;
}

export default function PlaylistPicker({ song, onClose }: Props) {
  const authenticated = useSessionStore((state) => state.authenticated);
  const openLogin = useSessionStore((state) => state.openLogin);

  const [playlists, setPlaylists] = useState<Playlist[]>([]);
  const [memberIds, setMemberIds] = useState<Set<string>>(new Set());
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [busyId, setBusyId] = useState<string | null>(null);
  const [createOpen, setCreateOpen] = useState(false);

  const load = useCallback(async () => {
    if (!useSessionStore.getState().authenticated) {
      setLoading(false);
      return;
    }
    setLoading(true);
    setError('');
    try {
      const result = await api.get<{ items: Playlist[] }>('/api/playlists');
      const items = result.items ?? [];
      // 列表接口不带歌曲，逐个取详情才能标出“已经在里面”
      const detailed = await Promise.all(
        items.map(async (playlist) => {
          try {
            return await api.get<Playlist>(`/api/playlists/${encodeURIComponent(playlist.id)}`);
          } catch {
            return playlist;
          }
        }),
      );
      setPlaylists(detailed);
      setMemberIds(
        new Set(
          detailed
            .filter((playlist) => (playlist.items ?? []).some((item) => item.id === song.id))
            .map((playlist) => playlist.id),
        ),
      );
    } catch (loadError) {
      setError((loadError as Error).message);
    } finally {
      setLoading(false);
    }
  }, [song.id]);

  useEffect(() => {
    void load();
  }, [load]);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape' && !createOpen) onClose();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [onClose, createOpen]);

  const toggle = async (playlist: Playlist) => {
    if (busyId) return;
    const member = memberIds.has(playlist.id);
    setBusyId(playlist.id);
    try {
      if (member) {
        await api.delete(`/api/playlists/${encodeURIComponent(playlist.id)}/items/${encodeURIComponent(song.id)}`);
        setMemberIds((previous) => {
          const next = new Set(previous);
          next.delete(playlist.id);
          return next;
        });
        toast(`已从「${playlist.name}」移除`, 'success');
      } else {
        await api.post(`/api/playlists/${encodeURIComponent(playlist.id)}/items`, { song_id: song.id });
        setMemberIds((previous) => new Set(previous).add(playlist.id));
        toast(`已添加到「${playlist.name}」`, 'success');
      }
    } catch (toggleError) {
      toast(`${member ? '移除' : '添加'}失败：${(toggleError as Error).message}`, 'error');
    } finally {
      setBusyId(null);
    }
  };

  const handleCreated = async (playlist: Playlist) => {
    try {
      await api.post(`/api/playlists/${encodeURIComponent(playlist.id)}/items`, { song_id: song.id });
      toast(`已添加到「${playlist.name}」`, 'success');
    } catch (createdError) {
      toast(`添加失败：${(createdError as Error).message}`, 'error');
    }
    await load();
  };

  return (
    <>
      <div
        className="overlay"
        onMouseDown={(event) => {
          if (event.target === event.currentTarget) onClose();
        }}
      >
        <div className="dialog" role="dialog" aria-modal="true" aria-label="添加到歌单">
          <div className="dialog-head">
            <span style={{ display: 'inline-flex', fontSize: 18 }}>
              <FolderRegular />
            </span>
            <h2 className="dialog-title">添加到歌单</h2>
            <button className="icon-button" onClick={onClose} aria-label="关闭">
              <DismissRegular />
            </button>
          </div>
          <div className="dialog-body">
            <div className="hint">
              歌曲：<strong>{song.name}</strong>
            </div>

            {!authenticated ? (
              <EmptyState
                icon={<FolderRegular />}
                title="登录后才能管理歌单"
                hint="歌单保存在你的账户下，先登录再回来添加。"
                action={
                  <button
                    className="btn primary"
                    onClick={() => {
                      onClose();
                      openLogin();
                    }}
                  >
                    去登录
                  </button>
                }
              />
            ) : loading ? (
              <LoadingRows rows={3} />
            ) : error ? (
              <ErrorState message={error} onRetry={() => void load()} />
            ) : playlists.length === 0 ? (
              <EmptyState
                icon={<FolderRegular />}
                title="还没有歌单"
                hint="新建一个歌单，把这首歌放进去。"
                action={
                  <button className="btn primary" onClick={() => setCreateOpen(true)}>
                    <AddRegular /> 新建歌单
                  </button>
                }
              />
            ) : (
              <div className="playlist-list">
                {playlists.map((playlist) => {
                  const member = memberIds.has(playlist.id);
                  return (
                    <button
                      key={playlist.id}
                      className="playlist-row"
                      style={{ border: 'none', background: 'transparent', textAlign: 'left', width: '100%' }}
                      onClick={() => void toggle(playlist)}
                      disabled={busyId === playlist.id}
                    >
                      <span
                        className="playlist-cover"
                        style={
                          member
                            ? { background: 'var(--accent)', color: '#fff' }
                            : undefined
                        }
                      >
                        {member ? <CheckmarkRegular /> : <FolderRegular />}
                      </span>
                      <span className="playlist-info">
                        <span className="playlist-name">
                          {playlist.name}
                          {playlist.public ? <span className="playlist-badge">公开</span> : null}
                        </span>
                        <span className="playlist-meta">
                          {playlist.count} 首{member ? ' · 已在这个歌单里' : ''}
                        </span>
                      </span>
                      <span className="hint">{busyId === playlist.id ? '处理中…' : member ? '移除' : '添加'}</span>
                    </button>
                  );
                })}
              </div>
            )}
          </div>
          <div className="dialog-foot">
            <button className="btn ghost" onClick={onClose}>
              关闭
            </button>
            {authenticated ? (
              <button className="btn primary" onClick={() => setCreateOpen(true)}>
                <AddRegular /> 新建歌单
              </button>
            ) : null}
          </div>
        </div>
      </div>

      <CreatePlaylistDialog
        open={createOpen}
        onClose={() => setCreateOpen(false)}
        onCreated={(playlist) => void handleCreated(playlist)}
      />
    </>
  );
}
