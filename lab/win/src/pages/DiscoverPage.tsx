import { useCallback, useEffect, useState } from 'react';
import { ArrowClockwiseRegular, PlayRegular } from '@fluentui/react-icons';
import { api } from '../lib/api';
import type { RecommendPage, Song } from '../types';
import { usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';
import SongList from '../components/SongList';

function greeting(): string {
  const hour = new Date().getHours();
  if (hour < 6) return '夜深了';
  if (hour < 11) return '早上好';
  if (hour < 14) return '中午好';
  if (hour < 18) return '下午好';
  return '晚上好';
}

export default function DiscoverPage() {
  const [items, setItems] = useState<Song[]>([]);
  const [pool, setPool] = useState(0);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const playAll = usePlayerStore((state) => state.playAll);
  const authenticated = useSessionStore((state) => state.authenticated);

  const load = useCallback(async () => {
    setLoading(true);
    setError(null);
    try {
      const page = await api.get<RecommendPage>('/api/recommend', { query: { limit: 30 } });
      setItems(page.items ?? []);
      setPool(page.pool ?? 0);
    } catch (loadError) {
      setError((loadError as Error).message);
      setItems([]);
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => {
    void load();
  }, [load, authenticated]);

  return (
    <div className="page">
      <section className="hero">
        <div className="hero__glow" />
        <div className="hero__eyebrow">{greeting()}</div>
        <h1 className="hero__title">今天听点什么？</h1>
        <p className="hero__sub">从公共曲库里随机挑出的热门歌曲，每次换一批都不一样。</p>
        <div className="hero__actions">
          <button
            className="btn primary"
            onClick={() => {
              if (items.length === 0) {
                toast('还没有可播放的推荐', 'error');
                return;
              }
              playAll(items);
            }}
            disabled={items.length === 0}
          >
            <PlayRegular /> 播放全部
          </button>
          <button className="btn" onClick={() => void load()} disabled={loading}>
            <ArrowClockwiseRegular /> {loading ? '正在换…' : '换一批'}
          </button>
          {pool > 0 ? <span className="hero__stat">曲库约 {pool} 首可推荐</span> : null}
        </div>
      </section>

      <section className="section">
        <div className="section-head">
          <h2 className="section-title">为你推荐</h2>
          <span className="muted" style={{ fontSize: 12 }}>
            {items.length > 0 ? `${items.length} 首` : ''}
          </span>
        </div>
        <SongList
          items={items}
          loading={loading}
          error={error}
          onRetry={() => void load()}
          emptyTitle="暂时没有推荐"
          emptyHint="曲库还比较空，先去搜索几首歌，听一听之后推荐会更准。"
          showFavorite
        />
      </section>
    </div>
  );
}
