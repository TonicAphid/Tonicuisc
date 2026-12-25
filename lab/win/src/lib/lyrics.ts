import type { EnhancedLyric, LyricLine, LyricWord } from '../types';

/// LRC 一行可能挂多个时间戳（副歌复用），每个都要生成一条。
const TIME_TAG = /\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]/g;

export function parseLrc(text: string): LyricLine[] {
  const lines: LyricLine[] = [];
  for (const raw of text.split(/\r?\n/)) {
    const tags = [...raw.matchAll(TIME_TAG)];
    if (tags.length === 0) continue;
    const content = raw.replace(TIME_TAG, '').trim();
    if (!content) continue;
    for (const tag of tags) {
      const minutes = Number(tag[1]);
      const seconds = Number(tag[2]);
      const fractionRaw = tag[3] ?? '0';
      const fraction = Number(fractionRaw.padEnd(3, '0').slice(0, 3)) / 1000;
      lines.push({ start: minutes * 60 + seconds + fraction, text: content });
    }
  }
  lines.sort((a, b) => a.start - b.start);
  // 纯 LRC 没有行结束时间：用下一行的开始时间补上，
  // 这样逐字扫光能按整行时长均匀铺开，而不是瞬间扫完。
  for (let index = 0; index < lines.length; index += 1) {
    const next = lines[index + 1];
    lines[index].end = next ? next.start : lines[index].start + 6;
  }
  return lines;
}

export function parseEnhanced(payload: EnhancedLyric): LyricLine[] {
  const lines = payload.lines
    .filter((line) => typeof line.start === 'number' && !!line.text)
    .map((line) => ({
      // 服务端 enhanced 的行时间与逐字时间都是毫秒，这里统一折成秒。
      start: line.start / 1000,
      end: typeof line.end === 'number' ? line.end / 1000 : undefined,
      text: line.text,
      translation: line.translation,
      roman: line.roman,
      words: line.words,
    }))
    .sort((a, b) => a.start - b.start);

  // 少数音源不给行结束时间：用下一行开始时间补，保证扫光有合理时长。
  for (let index = 0; index < lines.length; index += 1) {
    if (lines[index].end === undefined || (lines[index].end ?? 0) <= lines[index].start) {
      lines[index].end = lines[index + 1]?.start ?? lines[index].start + 6;
    }
  }
  return lines;
}

// MARK: - 逐字单元（对齐 iOS LyricTokenizer）

export interface LyricToken {
  text: string;
  /// 秒
  start: number;
  end: number;
  /// 后面跟着一个空格（渲染时补固定宽度空隙）
  spaceAfter: boolean;
}

export interface LyricRow {
  id: number;
  kind: 'line' | 'interlude';
  start: number;
  end: number;
  translation: string;
  tokens: LyricToken[];
  isBackgroundVocal?: boolean;
}

interface RawPiece {
  text: string;
  start: number;
  end: number;
}

const CJK_PATTERN = /[\u2E80-\u9FFF\uF900-\uFAFF\uFF00-\uFFEF]/;

function isCJKChar(char: string): boolean {
  return CJK_PATTERN.test(char);
}

function isPunctuationOnly(text: string): boolean {
  return [...text].every((char) => /\p{P}/u.test(char));
}

/// 这一行真正唱完的时间：整行 `end` 和最后一个字的 `end` 取大。
function effectiveEnd(line: LyricLine): number {
  const lastWord = (line.words ?? []).reduce((max, word) => Math.max(max, word.e / 1000), 0);
  return Math.max(line.end ?? 0, lastWord, line.start);
}

function hasUsableTiming(words?: LyricWord[]): boolean {
  if (!words || words.length === 0) return false;
  if (words.length === 1) return words[0].e > words[0].s;
  return new Set(words.map((word) => word.s)).size > 1;
}

/// 一个 word 里如果有多个字 / 多个词，按字数把它的时长摊开。
function subdivide(text: string, from: number, to: number): RawPiece[] {
  const segments = splitSegments(text);
  const weights = segmentWeights(segments);
  if (weights.filter((weight) => weight > 0).length <= 1) {
    return [{ text, start: from, end: to }];
  }
  return spread(segments, weights, from, to);
}

function refine(line: LyricLine): RawPiece[] {
  const words = line.words ?? [];
  const result: RawPiece[] = [];
  words.forEach((word, index) => {
    let end = word.e;
    if (end <= word.s) {
      end = index + 1 < words.length ? words[index + 1].s : Math.max(effectiveEnd(line) * 1000, word.s);
    }
    result.push(...subdivide(word.t, word.s / 1000, end / 1000));
  });
  return result;
}

function synthesize(line: LyricLine): RawPiece[] {
  const segments = splitSegments(line.text);
  const weights = segmentWeights(segments);
  if (weights.reduce((sum, weight) => sum + weight, 0) <= 0) return [];
  return spread(segments, weights, line.start, Math.max(effectiveEnd(line), line.start + 0.2));
}

/// 切成「一个汉字 / 一个英文词（带尾随空白）」。
function splitSegments(text: string): string[] {
  const segments: string[] = [];
  let buffer = '';

  const flush = () => {
    if (buffer) {
      segments.push(buffer);
      buffer = '';
    }
  };

  for (const char of text) {
    const whitespace = /\s/.test(char);
    if (!whitespace && /\s$/.test(buffer)) flush();

    if (!whitespace && isCJKChar(char)) {
      flush();
      buffer = char;
    } else {
      if (buffer && !/\s$/.test(buffer) && isCJKChar(buffer.slice(-1))) flush();
      buffer += char;
    }
  }
  flush();
  return segments;
}

function segmentWeights(segments: string[]): number[] {
  return segments.map((segment) => {
    const trimmed = segment.trim();
    // 空白和标点不占唱的时间，否则一句话里每个逗号都会拖慢后面的字。
    if (!trimmed || isPunctuationOnly(trimmed)) return 0;
    return [...trimmed].length;
  });
}

function spread(segments: string[], weights: number[], from: number, to: number): RawPiece[] {
  const total = weights.reduce((sum, weight) => sum + weight, 0);
  if (total <= 0) return [];
  let cursor = from;
  return segments.map((segment, index) => {
    const span = ((to - from) * weights[index]) / total;
    const piece = { text: segment, start: cursor, end: cursor + span };
    cursor += span;
    return piece;
  });
}

function tokenize(line: LyricLine): LyricToken[] {
  const raw = hasUsableTiming(line.words) ? refine(line) : synthesize(line);

  interface Piece extends RawPiece {
    spaceAfter: boolean;
  }

  const pieces: Piece[] = [];
  for (const item of raw) {
    const hasLeading = /^\s/.test(item.text);
    const hasTrailing = /\s$/.test(item.text);
    const trimmed = item.text.trim();

    if (hasLeading && pieces.length > 0) {
      pieces[pieces.length - 1].spaceAfter = true;
    }
    if (!trimmed) {
      // 纯空白 / 换气：不占单元，只在前一个字后面留个空。
      if (pieces.length > 0) pieces[pieces.length - 1].spaceAfter = true;
      continue;
    }

    const last = pieces[pieces.length - 1];
    // 标点贴着前一个字：不然换行时会出现一行以「，」开头。
    if (last && !hasLeading && !last.spaceAfter && isPunctuationOnly(trimmed)) {
      last.text += trimmed;
      last.end = Math.max(last.end, item.end);
      last.spaceAfter = hasTrailing;
      continue;
    }

    pieces.push({
      text: trimmed,
      start: item.start,
      end: Math.max(item.end, item.start),
      spaceAfter: hasTrailing,
    });
  }

  return pieces.map((piece) => ({
    text: piece.text,
    start: piece.start,
    end: piece.end,
    spaceAfter: piece.spaceAfter,
  }));
}

// MARK: - 整首时间轴（对齐 iOS LyricsTimeline）

/// 把歌词行拼成「歌词行 + 间奏行」的渲染列表。
/// 前奏超过 3 秒、两句之间空了 5 秒以上，各插一段间奏（三点动画）。
export function buildTimeline(lines: LyricLine[]): LyricRow[] {
  const sorted = lines
    .map((line, index) => ({ line, index }))
    .filter(({ line }) => line.text.trim().length > 0)
    .sort((lhs, rhs) =>
      lhs.line.start !== rhs.line.start ? lhs.line.start - rhs.line.start : lhs.index - rhs.index,
    )
    .map(({ line }) => line);

  const rows: LyricRow[] = [];

  const addInterlude = (start: number, end: number) => {
    rows.push({ id: rows.length, kind: 'interlude', start, end, translation: '', tokens: [] });
  };

  const first = sorted[0];
  if (first && first.start >= 3) addInterlude(0, first.start);

function isBackgroundVocalLine(text: string): boolean {
  const trimmed = text.trim();
  if (trimmed.length < 3) return false;
  return (trimmed.startsWith('(') && trimmed.endsWith(')')) || (trimmed.startsWith('（') && trimmed.endsWith('）'));
}

  sorted.forEach((line, index) => {
    const end = effectiveEnd(line);
    rows.push({
      id: rows.length,
      kind: 'line',
      start: line.start,
      end,
      translation: line.translation ?? '',
      tokens: tokenize(line),
      isBackgroundVocal: isBackgroundVocalLine(line.text),
    });

    const next = sorted[index + 1];
    if (next && next.start - end >= 5) addInterlude(end, next.start);
  });

  return rows;
}

/// 当前行下标（二分查找）；还没到第一行时返回 -1。
export function rowIndexAt(rows: LyricRow[], time: number): number {
  let low = 0;
  let high = rows.length - 1;
  let result = -1;
  while (low <= high) {
    const mid = Math.floor((low + high) / 2);
    if (rows[mid].start <= time + 0.02) {
      result = mid;
      low = mid + 1;
    } else {
      high = mid - 1;
    }
  }
  return result;
}

function normalizeLyricLine(row: LyricRow): string {
  const joined = row.tokens.map((t) => t.text).join('');
  return joined.replace(/[\s\p{P}]+/gu, '').toLowerCase();
}

/// 识别副歌起始时间（秒）：找首次连续重复 >= 2 行、且不在前奏/尾奏的段落起点，
/// 供进度条渲染副歌标记点（与 Apple 端 `LyricsTimeline.chorusTime` 逻辑对齐）。
export function detectChorusTime(rows: LyricRow[], duration = 0): number | null {
  const lines = rows
    .filter((row) => row.kind === 'line')
    .map((row) => ({ start: row.start, norm: normalizeLyricLine(row) }))
    .filter((item) => item.norm.length >= 2);

  if (lines.length < 6) return null;

  const songEnd = duration > 0 ? duration : (rows[rows.length - 1]?.end ?? 0);
  const minStart = Math.max(15, songEnd * 0.12);
  const maxStart = songEnd > 0 ? songEnd * 0.78 : Number.POSITIVE_INFINITY;

  // 找连续两行组成的 bigram 在整首歌里重复出现的首次位置
  const seen = new Map<string, number[]>();
  for (let i = 0; i < lines.length - 1; i += 1) {
    const key = `${lines[i].norm}|${lines[i + 1].norm}`;
    const list = seen.get(key);
    if (list) list.push(i);
    else seen.set(key, [i]);
  }

  let bestStart: number | null = null;
  for (const positions of seen.values()) {
    if (positions.length < 2) continue;
    // 两次出现至少隔 4 行，排除同一段内相邻叠句
    const first = positions[0];
    const hasFarRepeat = positions.some((pos) => pos - first >= 4);
    if (!hasFarRepeat) continue;
    const t = lines[first].start;
    if (t < minStart || t > maxStart) continue;
    if (bestStart === null || t < bestStart) {
      bestStart = t;
    }
  }

  return bestStart;
}
