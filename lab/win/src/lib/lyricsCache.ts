import { invoke } from '@tauri-apps/api/core';
import type { EnhancedLyric } from '../types';

const MAX_MEMORY = 64;
const memory = new Map<string, EnhancedLyric>();

function remember(songId: string, lyric: EnhancedLyric): void {
  memory.delete(songId);
  memory.set(songId, lyric);
  while (memory.size > MAX_MEMORY) {
    const oldest = memory.keys().next().value;
    if (oldest !== undefined) memory.delete(oldest);
    else break;
  }
}

export async function loadCachedLyric(songId: string): Promise<EnhancedLyric | null> {
  const hit = memory.get(songId);
  if (hit) {
    remember(songId, hit);
    return hit;
  }
  try {
    const raw = await invoke<string | null>('load_cached_lyric', { id: songId });
    if (!raw) return null;
    const parsed = JSON.parse(raw) as EnhancedLyric;
    if (parsed && parsed.ready && Array.isArray(parsed.lines) && parsed.lines.length > 0) {
      remember(songId, parsed);
      return parsed;
    }
  } catch {
    // 浏览器预览模式或磁盘读取失败时静默回退网络
  }
  return null;
}

export async function saveCachedLyric(songId: string, lyric: EnhancedLyric): Promise<void> {
  if (!lyric.ready || !Array.isArray(lyric.lines) || lyric.lines.length === 0) return;
  remember(songId, lyric);
  try {
    await invoke('save_cached_lyric', { id: songId, json: JSON.stringify(lyric) });
  } catch {
    // 写入失败不影响当前展示
  }
}

export async function clearLyricsCache(): Promise<void> {
  memory.clear();
  try {
    await invoke('clear_lyrics_cache');
  } catch {
    // ignore
  }
}
