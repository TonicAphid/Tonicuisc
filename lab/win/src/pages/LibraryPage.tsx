import { useCallback, useEffect, useState } from 'react';
import {
  AddRegular,
  ChevronRightRegular,
  CloudArrowDownRegular,
  FolderRegular,
  HeartRegular,
  HistoryRegular,
  PersonRegular,
  StarRegular,
} from '@fluentui/react-icons';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { relativeTime } from '../lib/format';
import type { Playlist } from '../types';
import { useLibraryStore } from '../stores/library';
import { useSessionStore } from '../stores/session';
import CreatePlaylistDialog from '../components/CreatePlaylistDialog';
import ImportPlaylistDialog from '../components/ImportPlaylistDialog';
import { EmptyState, ErrorState } from '../components/StateViews';

export default function LibraryPage() {
  const navigate = useNavigate();
  const authenticated = useSessionStore((state) => state.authenticated);
  const openLogin = useSessionStore((state) => state.openLogin);
  const counts = useLibraryStore((state) => state.counts);
  const refreshSummary = useLibraryStore((state) => state.refreshSummary);

  const [playlists, setPlaylists] = useState<Playlist[]>([]);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [createOpen, setCreateOpen] = useState(false);
  const [importOpen, setImportOpen] = useState(false);

  const loadPlaylists = useCallback(async () => {
    if (!useSessionStore.getState().authenticated) {
      setPlaylists([]);
      return;
    }
    setLoading(true);
    setError(null);
    try {
      const result = await api.get<{ items: Playlist[] }>('/api/playlists');
      setPlaylists(result.items ?? []);
    } catch (loadError) {
      setError((loadError as Error).message);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    if (!authenticated) {
      setPlaylists([]);
      return;
    }
    void refreshSummary();
    void loadPlaylists();
  }, [authenticated, refreshSummary, loadPlaylists]);

  const tiles = [
    { kind: 'like', label: '我喜欢', hint: '点过红心的歌', icon: <HeartRegular />, tone: 'like' },
    { kind: 'favorite', label: '收藏', hint: '留着慢慢听', icon: <StarRegular />, tone: 'favorite' },
    { kind: 'history', label: '历史播放', hint: '最近播放过的歌', icon: <HistoryRegular />, tone: 'history' },
  ];

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1 className="page-title">列表</h1>
          <div className="page-sub">喜欢、收藏、历史播放与我的歌单</div>
        </div>
      </div>

      {!authenticated ? (
        <section className="panel panel-pad">
          <EmptyState
            icon={<PersonRegular />}
            title="登录后才有你的列表"
            hint="我喜欢、收藏、历史播放和歌单都保存在账户里，登录后即可查看。"
            action={
              <button className="btn primary" onClick={openLogin}>
                登录
              </button>
            }
          />
        </section>
      ) : (
        <>
          <div className="tiles">
            {tiles.map((tile) => (
              <button
                key={tile.kind}
                type="button"
                className={`tile tile--${tile.tone}`}
                onClick={() => navigate(`/library/${tile.kind}`)}
              >
                <span className="tile__icon">{tile.icon}</span>
                <span className="tile__count">{Number(counts[tile.kind] ?? 0).toLocaleString()}</span>
                <span className="tile__label">{tile.label}</span>
                <span className="tile__hint">{tile.hint}</span>
              </button>
            ))}
          </div>

          <section className="section">
            <div className="section-head">
              <h2 className="section-title">我的歌单</h2>
              <span className="muted" style={{ fontSize: 12 }}>
                {playlists.length > 0 ? `${playlists.length} 个` : ''}
              </span>
              <div className="section-actions">
                <button className="btn small" onClick={() => setImportOpen(true)}>
                  <CloudArrowDownRegular /> 导入 QQ 歌单
                </button>
                <button className="btn small primary" onClick={() => setCreateOpen(true)}>
                  <AddRegular /> 新建歌单
                </button>
              </div>
            </div>

            {error ? (
              <ErrorState message={error} onRetry={() => void loadPlaylists()} />
            ) : loading ? (
              <div className="hint" style={{ padding: 16 }}>
                正在读取歌单…
              </div>
            ) : playlists.length === 0 ? (
              <EmptyState
                icon={<FolderRegular />}
                title="还没有歌单"
                hint="把常听的歌整理成歌单，之后在列表页一眼就能找到。"
                action={
                  <button className="btn primary" onClick={() => setCreateOpen(true)}>
                    <AddRegular /> 新建歌单
                  </button>
                }
              />
            ) : (
              <div className="playlist-list">
                {playlists.map((playlist) => (
                  <button
                    key={playlist.id}
                    type="button"
                    className="playlist-row"
                    onClick={() => navigate(`/playlists/${encodeURIComponent(playlist.id)}`)}
                  >
                    <span className="playlist-cover">
                      {playlist.cover ? <img src={playlist.cover} alt="" /> : <FolderRegular />}
                    </span>
                    <span className="playlist-info">
                      <span className="playlist-name">
                        {playlist.name}
                        <span className="playlist-badge">{playlist.public ? '公开' : '私密'}</span>
                      </span>
                      <span className="playlist-meta">
                        {playlist.count} 首 · {relativeTime(playlist.updated_at)}
                      </span>
                    </span>
                    <ChevronRightRegular style={{ color: 'var(--text-3)' }} />
                  </button>
                ))}
              </div>
            )}
          </section>
        </>
      )}

      <CreatePlaylistDialog
        open={createOpen}
        onClose={() => setCreateOpen(false)}
        onCreated={() => void loadPlaylists()}
      />
      <ImportPlaylistDialog
        open={importOpen}
        onClose={() => setImportOpen(false)}
        onImported={() => void loadPlaylists()}
      />
    </div>
  );
}
