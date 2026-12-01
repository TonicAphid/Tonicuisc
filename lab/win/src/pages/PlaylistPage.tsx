import { useCallback, useEffect, useState } from 'react';
import { FolderRegular, PersonRegular, PlayRegular } from '@fluentui/react-icons';
import { useParams } from 'react-router-dom';
import { api } from '../lib/api';
import type { Playlist, Song } from '../types';
import { usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';
import SongList from '../components/SongList';
import { EmptyState, ErrorState, PageLoading } from '../components/StateViews';

export default function PlaylistPage() {
  const { id } = useParams<{ id: string }>();
  const authenticated = useSessionStore((state) => state.authenticated);
  const openLogin = useSessionStore((state) => state.openLogin);

  const [playlist, setPlaylist] = useState<Playlist | null>(null);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const playAll = usePlayerStore((state) => state.playAll);

  const load = useCallback(async () => {
    if (!id) return;
    setLoading(true);
    setError(null);
    try {
      const result = await api.get<Playlist>(`/api/playlists/${encodeURIComponent(id)}`);
      setPlaylist(result);
    } catch (loadError) {
      setError((loadError as Error).message);
      setPlaylist(null);
    } finally {
      setLoading(false);
    }
  }, [id]);

  useEffect(() => {
    if (!authenticated) {
      setLoading(false);
      return;
    }
    void load();
  }, [authenticated, load]);

  const removeItem = async (song: Song) => {
    if (!id || !playlist) return;
    if (!window.confirm(`从「${playlist.name}」移除《${song.name}》？`)) return;
    try {
      await api.delete(`/api/playlists/${encodeURIComponent(id)}/items/${encodeURIComponent(song.id)}`);
      setPlaylist({
        ...playlist,
        items: (playlist.items ?? []).filter((item) => item.id !== song.id),
        count: Math.max(0, playlist.count - 1),
      });
      toast('已从歌单移除', 'success');
    } catch (removeError) {
      toast(`移除失败：${(removeError as Error).message}`, 'error');
    }
  };

  if (!authenticated) {
    return (
      <div className="page">
        <section className="panel panel-pad">
          <EmptyState
            icon={<PersonRegular />}
            title="登录后查看歌单"
            hint="歌单保存在你的账户下，登录后即可查看和播放。"
            action={
              <button className="btn primary" onClick={openLogin}>
                登录
              </button>
            }
          />
        </section>
      </div>
    );
  }

  if (loading) {
    return (
      <div className="page">
        <PageLoading label="正在读取歌单…" />
      </div>
    );
  }

  if (error) {
    return (
      <div className="page">
        <ErrorState message={error} onRetry={() => void load()} />
      </div>
    );
  }

  if (!playlist) {
    return (
      <div className="page">
        <EmptyState icon={<FolderRegular />} title="歌单不存在或无权访问" />
      </div>
    );
  }

  const items = playlist.items ?? [];

  return (
    <div className="page">
      <div className="page-header">
        <div className="playlist-cover" style={{ width: 76, height: 76, borderRadius: 20, fontSize: 30 }}>
          <FolderRegular />
        </div>
        <div style={{ minWidth: 0 }}>
          <h1 className="page-title">{playlist.name}</h1>
          <div className="page-sub">
            {playlist.count} 首 · {playlist.public ? '公开歌单' : '私密歌单'}
          </div>
          {playlist.description ? (
            <div className="hint" style={{ marginTop: 4, maxWidth: 560 }}>
              {playlist.description}
            </div>
          ) : null}
        </div>
        <div className="page-actions">
          <button className="btn primary" onClick={() => playAll(items)} disabled={items.length === 0}>
            <PlayRegular /> 播放全部
          </button>
        </div>
      </div>

      <SongList
        items={items}
        emptyTitle="歌单还是空的"
        emptyHint="在歌曲上右键，选择“添加到歌单”，把喜欢的歌放进来。"
        showFavorite
        onRemove={playlist.mine ? (song) => void removeItem(song) : undefined}
        removeLabel="从歌单移除"
      />
    </div>
  );
}
