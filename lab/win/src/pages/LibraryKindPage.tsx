import { useEffect } from 'react';
import { HeartRegular, HistoryRegular, PersonRegular, PlayRegular, StarRegular } from '@fluentui/react-icons';
import { useParams } from 'react-router-dom';
import type { LibraryKind } from '../types';
import { useLibraryStore } from '../stores/library';
import { usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import SongList from '../components/SongList';
import { EmptyState, ErrorState } from '../components/StateViews';

const META: Record<LibraryKind, { title: string; emptyTitle: string; emptyHint: string }> = {
  like: {
    title: '我喜欢',
    emptyTitle: '还没有喜欢的歌',
    emptyHint: '在搜索结果或列表里点一下红心，就会出现在这里。',
  },
  favorite: {
    title: '收藏',
    emptyTitle: '还没有收藏的歌',
    emptyHint: '收藏适合放“留着慢慢听”的歌，和红心互不影响。',
  },
  history: {
    title: '历史播放',
    emptyTitle: '还没有播放记录',
    emptyHint: '播放过的歌会自动记录在这里。',
  },
};

const ICONS = { like: <HeartRegular />, favorite: <StarRegular />, history: <HistoryRegular /> };

function asKind(value: string | undefined): LibraryKind | null {
  return value === 'like' || value === 'favorite' || value === 'history' ? value : null;
}

export default function LibraryKindPage() {
  const { kind: rawKind } = useParams<{ kind: string }>();
  const kind = asKind(rawKind);
  const authenticated = useSessionStore((state) => state.authenticated);
  const openLogin = useSessionStore((state) => state.openLogin);

  const lists = useLibraryStore((state) => state.lists);
  const items = (kind ? lists[kind] : undefined) ?? [];
  const loading = useLibraryStore((state) => (kind ? state.listLoading[kind] : false)) ?? false;
  const loadList = useLibraryStore((state) => state.loadList);
  const clearHistory = useLibraryStore((state) => state.clearHistory);
  const playAll = usePlayerStore((state) => state.playAll);

  useEffect(() => {
    if (!kind || !authenticated) return;
    void loadList(kind);
  }, [kind, authenticated, loadList]);

  if (!kind) {
    return (
      <div className="page">
        <ErrorState message="未知的列表类型。" />
      </div>
    );
  }

  const meta = META[kind];

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1 className="page-title">{meta.title}</h1>
          <div className="page-sub">
            {loading ? '正在读取…' : `${items.length} 首`}
          </div>
        </div>
        <div className="page-actions">
          <button className="btn primary" onClick={() => playAll(items)} disabled={items.length === 0}>
            <PlayRegular /> 播放全部
          </button>
          {kind === 'history' ? (
            <button
              className="btn danger"
              disabled={items.length === 0}
              onClick={() => {
                if (window.confirm('确定清空全部历史播放吗？这个操作不能撤销。')) {
                  void clearHistory();
                }
              }}
            >
              清空
            </button>
          ) : null}
        </div>
      </div>

      {!authenticated ? (
        <section className="panel panel-pad">
          <EmptyState
            icon={<PersonRegular />}
            title="登录后才有这个列表"
            hint="列表保存在账户里，登录后即可查看。"
            action={
              <button className="btn primary" onClick={openLogin}>
                登录
              </button>
            }
          />
        </section>
      ) : (
        <SongList
          items={items}
          loading={loading}
          emptyTitle={meta.emptyTitle}
          emptyHint={meta.emptyHint}
          showFavorite
        />
      )}
    </div>
  );
}
