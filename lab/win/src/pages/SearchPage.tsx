import { useCallback, useEffect, useRef, useState } from 'react';
import { SearchRegular } from '@fluentui/react-icons';
import { useNavigate, useSearchParams } from 'react-router-dom';
import { api } from '../lib/api';
import type { SearchPage as SearchResponse, Song } from '../types';
import { EmptyState, ErrorState, LoadingRows } from '../components/StateViews';
import SongList from '../components/SongList';

const RECENT_KEY = 'tonicuisc.recentSearches';

function readRecent(): string[] {
  try {
    const raw = localStorage.getItem(RECENT_KEY);
    const parsed = raw ? JSON.parse(raw) : [];
    return Array.isArray(parsed) ? parsed.filter((item) => typeof item === 'string').slice(0, 10) : [];
  } catch {
    return [];
  }
}

export default function SearchPage() {
  const [params] = useSearchParams();
  const navigate = useNavigate();
  // 搜索词统一来自标题栏搜索框写入的 ?q=
  const query = (params.get('q') ?? '').trim();

  const [submitted, setSubmitted] = useState('');
  const [items, setItems] = useState<Song[]>([]);
  const [total, setTotal] = useState(0);
  const [elapsed, setElapsed] = useState(0);
  const [hasMore, setHasMore] = useState(false);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [searched, setSearched] = useState(false);
  const [recent, setRecent] = useState<string[]>(readRecent);

  const offsetRef = useRef(0);
  const controllerRef = useRef<AbortController | null>(null);
  const sentinelRef = useRef<HTMLDivElement>(null);

  const pushRecent = useCallback((term: string) => {
    setRecent((previous) => {
      const next = [term, ...previous.filter((item) => item !== term)].slice(0, 10);
      localStorage.setItem(RECENT_KEY, JSON.stringify(next));
      return next;
    });
  }, []);

  const runSearch = useCallback(
    async (term: string, append = false) => {
      const queryKeyword = term.trim();
      if (!queryKeyword) return;

      const controller = new AbortController();
      controllerRef.current?.abort();
      controllerRef.current = controller;

      const offset = append ? offsetRef.current : 0;
      if (!append) {
        offsetRef.current = 0;
        setSearched(true);
        setSubmitted(queryKeyword);
        setItems([]);
        setError(null);
        setHasMore(false);
      }
      setLoading(true);

      try {
        const page = await api.get<SearchResponse>('/api/search', {
          query: { keyword: queryKeyword, offset, limit: 40 },
          signal: controller.signal,
        });
        if (controllerRef.current !== controller) return;
        setItems((previous) => (append ? [...previous, ...(page.items ?? [])] : page.items ?? []));
        setTotal(page.total ?? 0);
        setElapsed(page.elapsed ?? 0);
        setHasMore(Boolean(page.has_more));
        offsetRef.current = offset + (page.items?.length ?? 0);
        pushRecent(queryKeyword);
      } catch (searchError) {
        if (controller.signal.aborted || controllerRef.current !== controller) return;
        setError((searchError as Error).message);
      } finally {
        if (controllerRef.current === controller) setLoading(false);
      }
    },
    [pushRecent],
  );

  // 标题栏（或最近搜索）改了 ?q= 就重新搜；清空则回到初始状态
  useEffect(() => {
    if (!query) {
      controllerRef.current?.abort();
      setSearched(false);
      setSubmitted('');
      setItems([]);
      setTotal(0);
      setElapsed(0);
      setHasMore(false);
      setLoading(false);
      setError(null);
      return;
    }
    void runSearch(query);
  }, [query, runSearch]);

  useEffect(() => () => controllerRef.current?.abort(), []);

  useEffect(() => {
    const node = sentinelRef.current;
    if (!node || !searched || !hasMore || loading) return;
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries[0]?.isIntersecting) void runSearch(submitted, true);
      },
      { rootMargin: '240px 0px' },
    );
    observer.observe(node);
    return () => observer.disconnect();
  }, [searched, hasMore, loading, submitted, runSearch]);

  const clearRecent = () => {
    setRecent([]);
    localStorage.removeItem(RECENT_KEY);
  };

  const openTerm = (term: string) => {
    navigate(`/search?q=${encodeURIComponent(term)}`);
  };

  return (
    <div className="page">
      {!searched && recent.length > 0 ? (
        <section className="section">
          <div className="section-head">
            <h2 className="section-title">最近搜索</h2>
            <button className="link-button" style={{ marginLeft: 'auto' }} onClick={clearRecent}>
              清空
            </button>
          </div>
          <div className="chips">
            {recent.map((term) => (
              <button key={term} className="chip" onClick={() => openTerm(term)}>
                {term}
              </button>
            ))}
          </div>
        </section>
      ) : null}

      {searched ? (
        <section className="section">
          {error ? (
            <ErrorState message={error} onRetry={() => void runSearch(submitted)} />
          ) : (
            <>
              <div className="result-head">
                {loading && items.length === 0
                  ? '搜索中…'
                  : items.length > 0
                    ? `共 ${total} 首 · 用时 ${elapsed.toFixed(2)} 秒`
                    : null}
              </div>
              {loading && items.length === 0 ? (
                <LoadingRows rows={7} />
              ) : items.length === 0 ? (
                <EmptyState
                  icon={<SearchRegular />}
                  title={`没有找到“${submitted}”`}
                  hint="换个关键词试试，或者检查服务端的音源是否可用。"
                />
              ) : (
                <>
                  <SongList items={items} showFavorite />
                  {loading ? <div className="hint" style={{ padding: 10 }}>正在加载更多…</div> : null}
                  {hasMore && !loading ? <div ref={sentinelRef} style={{ height: 1 }} /> : null}
                  {!hasMore && items.length > 0 ? (
                    <div className="hint" style={{ padding: 10, textAlign: 'center' }}>
                      没有更多结果了
                    </div>
                  ) : null}
                </>
              )}
            </>
          )}
        </section>
      ) : recent.length === 0 ? (
        <EmptyState
          icon={<SearchRegular />}
          title="搜索你喜欢的歌"
          hint="在顶部搜索框输入歌曲名、歌手或专辑，按回车开始；Ctrl+F 随时回到搜索框。"
        />
      ) : null}
    </div>
  );
}
