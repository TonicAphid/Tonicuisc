import { create } from 'zustand';
import { api } from '../lib/api';
import type { LibraryKind, LibrarySummary, Song } from '../types';
import { useSessionStore } from './session';
import { toast } from './toast';

interface LibraryState {
  counts: Record<string, number>;
  likeIds: string[];
  favoriteIds: string[];
  lists: Partial<Record<LibraryKind, Song[]>>;
  listLoading: Partial<Record<LibraryKind, boolean>>;
  summaryLoaded: boolean;

  refreshSummary: () => Promise<void>;
  loadList: (kind: LibraryKind) => Promise<void>;
  isLiked: (song: Song) => boolean;
  isFavorite: (song: Song) => boolean;
  toggleLike: (song: Song) => Promise<void>;
  toggleFavorite: (song: Song) => Promise<void>;
  clearHistory: () => Promise<void>;
  reset: () => void;
}

function ensureAuth(): boolean {
  const session = useSessionStore.getState();
  if (!session.authenticated) {
    session.openLogin();
    return false;
  }
  return true;
}

export const useLibraryStore = create<LibraryState>((set, get) => ({
  counts: {},
  likeIds: [],
  favoriteIds: [],
  lists: {},
  listLoading: {},
  summaryLoaded: false,

  async refreshSummary() {
    if (!useSessionStore.getState().authenticated) return;
    try {
      const summary = await api.get<LibrarySummary>('/api/library/summary');
      set({
        counts: summary.counts ?? {},
        likeIds: summary.like_ids ?? [],
        favoriteIds: summary.favorite_ids ?? [],
        summaryLoaded: true,
      });
    } catch {
      // 摘要失败不打断页面，具体列表请求会再报错
    }
  },

  async loadList(kind) {
    if (!ensureAuth()) return;
    set({ listLoading: { ...get().listLoading, [kind]: true } });
    try {
      const result = await api.get<{ items: Song[] }>(`/api/library/${kind}`, { query: { limit: 1000 } });
      set({
        lists: { ...get().lists, [kind]: result.items ?? [] },
        listLoading: { ...get().listLoading, [kind]: false },
      });
    } catch (error) {
      set({ listLoading: { ...get().listLoading, [kind]: false } });
      toast(`加载失败：${(error as Error).message}`, 'error');
    }
  },

  isLiked(song) {
    return get().likeIds.includes(song.id);
  },
  isFavorite(song) {
    return get().favoriteIds.includes(song.id);
  },

  async toggleLike(song) {
    if (!ensureAuth()) return;
    const liked = get().likeIds.includes(song.id);
    const previousIds = get().likeIds;
    const nextIds = liked ? previousIds.filter((id) => id !== song.id) : [...previousIds, song.id];
    set({ likeIds: nextIds });

    try {
      if (liked) {
        await api.delete(`/api/library/like/${encodeURIComponent(song.id)}`);
      } else {
        await api.post('/api/library/like', { song_id: song.id });
      }
      await get().refreshSummary();
      if (liked) {
        const list = get().lists.like;
        if (list) {
          set({ lists: { ...get().lists, like: list.filter((item) => item.id !== song.id) } });
        }
      }
    } catch (error) {
      set({ likeIds: previousIds });
      toast(`${liked ? '取消喜欢' : '喜欢'}失败：${(error as Error).message}`, 'error');
    }
  },

  async toggleFavorite(song) {
    if (!ensureAuth()) return;
    const favorite = get().favoriteIds.includes(song.id);
    const previousIds = get().favoriteIds;
    const nextIds = favorite ? previousIds.filter((id) => id !== song.id) : [...previousIds, song.id];
    set({ favoriteIds: nextIds });

    try {
      if (favorite) {
        await api.delete(`/api/library/favorite/${encodeURIComponent(song.id)}`);
      } else {
        await api.post('/api/library/favorite', { song_id: song.id });
      }
      await get().refreshSummary();
      if (favorite) {
        const list = get().lists.favorite;
        if (list) {
          set({ lists: { ...get().lists, favorite: list.filter((item) => item.id !== song.id) } });
        }
      }
    } catch (error) {
      set({ favoriteIds: previousIds });
      toast(`${favorite ? '取消收藏' : '收藏'}失败：${(error as Error).message}`, 'error');
    }
  },

  async clearHistory() {
    if (!ensureAuth()) return;
    try {
      await api.delete('/api/library/history');
      set({
        lists: { ...get().lists, history: [] },
        counts: { ...get().counts, history: 0 },
      });
      toast('历史播放已清空', 'success');
    } catch (error) {
      toast(`清空失败：${(error as Error).message}`, 'error');
    }
  },

  reset() {
    set({
      counts: {},
      likeIds: [],
      favoriteIds: [],
      lists: {},
      listLoading: {},
      summaryLoaded: false,
    });
  },
}));
