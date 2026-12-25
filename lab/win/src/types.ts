export interface Song {
  id: string;
  source: string;
  source_label: string;
  root_source: string;
  name: string;
  singers: string;
  album: string;
  ext: string;
  duration: string;
  duration_s: number;
  file_size: string;
  cover_url: string | null;
  has_lyric: boolean;
}

export interface SearchPage {
  keyword: string;
  total: number;
  offset: number;
  has_more: boolean;
  elapsed: number;
  items: Song[];
}

export interface RecommendPage {
  items: Song[];
  source: string;
  pool: number;
}

export interface Account {
  device_id: string | null;
  device_name: string | null;
  username: string | null;
  user_id: string | null;
  created_at: number | null;
  last_seen: number | null;
}

export interface DeviceInfo {
  id: string;
  name?: string | null;
  username?: string | null;
  user_id?: string | null;
  created_at?: number | null;
  last_seen?: number | null;
  revoked?: boolean;
  current?: boolean;
  blocked?: boolean;
}

export type LibraryKind = 'like' | 'favorite' | 'history';

export interface LibrarySummary {
  counts: Record<string, number>;
  like_ids: string[];
  favorite_ids: string[];
}

export interface LibraryList {
  kind: string;
  total: number;
  items: Song[];
}

export interface Playlist {
  id: string;
  name: string;
  description: string;
  cover?: string;
  owner: string;
  public: boolean;
  mine: boolean;
  count: number;
  created_at?: number | null;
  updated_at?: number | null;
  items?: Song[];
}

export interface ImportJob {
  id: string;
  status: 'queued' | 'running' | 'done' | 'failed' | 'cancelled' | string;
  source_name?: string;
  playlist_id?: string | null;
  playlist_name?: string;
  total: number;
  done: number;
  matched: number;
  missed: number;
  error?: string | null;
}

export interface HeatmapDay {
  date: string;
  seconds: number;
}

export interface ListenHeatmap {
  days: number;
  total_seconds: number;
  peak_seconds: number;
  streak_days: number;
  items: HeatmapDay[];
}

export type PlaybackMode = 'sequential' | 'repeatAll' | 'repeatOne' | 'shuffle';

export interface BootState {
  base_url: string;
  has_key: boolean;
  platform: string;
  os_version: string;
  app_version: string;
  device_name: string;
}

export interface LyricWord {
  s: number;
  e: number;
  t: string;
  r?: string;
}

export interface LyricLine {
  start: number;
  /// 增强歌词才有：整行结束时间（秒）。纯 LRC 由解析器按下一行补齐。
  end?: number;
  text: string;
  translation?: string;
  roman?: string;
  words?: LyricWord[];
}

export interface EnhancedLyric {
  ready: boolean;
  offset_ms?: number;
  lines: Array<{
    start: number;
    end?: number;
    text: string;
    translation?: string;
    roman?: string;
    words?: LyricWord[];
  }>;
}
