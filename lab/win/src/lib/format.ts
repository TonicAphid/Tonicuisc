export function formatTime(value: number): string {
  if (!Number.isFinite(value) || value < 0) return '0:00';
  const total = Math.floor(value);
  const minutes = Math.floor(total / 60);
  const seconds = total % 60;
  return `${minutes}:${seconds.toString().padStart(2, '0')}`;
}

/// 热力图统计用的口语化时长：小于 1 小时显示分钟。
export function durationText(seconds: number): string {
  if (!seconds || seconds <= 0) return '0';
  if (seconds >= 3600) {
    const hours = seconds / 3600;
    return hours >= 10 ? `${Math.round(hours)} 小时` : `${hours.toFixed(1)} 小时`;
  }
  return `${Math.max(1, Math.round(seconds / 60))} 分钟`;
}

export function dayKey(date: Date): string {
  const year = date.getFullYear();
  const month = `${date.getMonth() + 1}`.padStart(2, '0');
  const day = `${date.getDate()}`.padStart(2, '0');
  return `${year}${month}${day}`;
}

export function subtitle(song: { singers?: string; album?: string; duration?: string }): string {
  return [song.singers, song.album, song.duration].filter((part) => !!part && part.trim().length > 0).join(' · ');
}

/// 服务端时间戳是秒；展示成 `2026-11-30 21:05`。
export function dateTime(timestamp?: number | null): string {
  if (!timestamp || !Number.isFinite(timestamp)) return '—';
  const date = new Date(timestamp * 1000);
  const pad = (value: number) => `${value}`.padStart(2, '0');
  return `${date.getFullYear()}-${pad(date.getMonth() + 1)}-${pad(date.getDate())} ${pad(date.getHours())}:${pad(date.getMinutes())}`;
}

/// 列表里的“最近更新”：一分钟内显示“刚刚”，其他按天/月粗略显示。
export function relativeTime(timestamp?: number | null): string {
  if (!timestamp || !Number.isFinite(timestamp)) return '—';
  const diff = Date.now() / 1000 - timestamp;
  if (diff < 60) return '刚刚';
  if (diff < 3600) return `${Math.floor(diff / 60)} 分钟前`;
  if (diff < 86400) return `${Math.floor(diff / 3600)} 小时前`;
  if (diff < 86400 * 30) return `${Math.floor(diff / 86400)} 天前`;
  const date = new Date(timestamp * 1000);
  return `${date.getFullYear()}-${`${date.getMonth() + 1}`.padStart(2, '0')}-${`${date.getDate()}`.padStart(2, '0')}`;
}

/// 热力图的 `yyyyMMdd` 键。
export function keyOfDate(date: Date): string {
  return dayKey(date);
}

export function parseDayKey(key: string): Date | null {
  if (!/^\d{8}$/.test(key)) return null;
  const year = Number(key.slice(0, 4));
  const month = Number(key.slice(4, 6));
  const day = Number(key.slice(6, 8));
  const date = new Date(year, month - 1, day);
  return Number.isNaN(date.getTime()) ? null : date;
}

/// 缓存体积：小于 1 GB 用 MB，否则用 GB。
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes <= 0) return '0 MB';
  const mb = bytes / 1024 / 1024;
  if (mb >= 1024) return `${(mb / 1024).toFixed(1)} GB`;
  return `${mb >= 100 ? Math.round(mb) : mb.toFixed(1)} MB`;
}
