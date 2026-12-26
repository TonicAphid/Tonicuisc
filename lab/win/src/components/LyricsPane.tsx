import { Fragment, useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import type { CSSProperties, PointerEvent as ReactPointerEvent, WheelEvent as ReactWheelEvent } from 'react';
import { MusicNote2Regular } from '@fluentui/react-icons';
import { buildTimeline, rowIndexAt } from '../lib/lyrics';
import type { LyricRow, LyricToken } from '../lib/lyrics';
import { playbackTime, usePlayerStore } from '../stores/player';

/// 和 iOS 对齐：当前行停在视口偏上的 22%，整块内容一起平滑移动。
const ANCHOR_RATIO = 0.22;
/// 用户手动翻看后多久交还给播放（毫秒）。
const RESUME_DELAY = 3000;

export default function LyricsPane() {
  const current = usePlayerStore((state) => state.current);
  const lyricLines = usePlayerStore((state) => state.lyrics);
  const loading = usePlayerStore((state) => state.lyricsLoading);
  const offset = usePlayerStore((state) => state.lyricsOffset);
  const playing = usePlayerStore((state) => state.playing);
  const seek = usePlayerStore((state) => state.seek);

  const rows = useMemo(() => buildTimeline(lyricLines), [lyricLines]);

  const [active, setActive] = useState(-1);
  const [tops, setTops] = useState<number[]>([]);
  const [height, setHeight] = useState(0);
  const [browse, setBrowse] = useState(0);
  const [browsing, setBrowsing] = useState(false);
  const [staggered, setStaggered] = useState(true);
  const [dragging, setDragging] = useState(false);

  const viewportRef = useRef<HTMLDivElement>(null);
  const innerRef = useRef<HTMLDivElement>(null);
  const rowRefs = useRef<Array<HTMLDivElement | null>>([]);
  const activeRef = useRef(-1);
  const anchorRef = useRef<number | null>(null);
  const browseRef = useRef(0);
  const resumeRef = useRef<number | undefined>(undefined);
  const dragRef = useRef<{ y: number; base: number; moved: boolean } | null>(null);
  const suppressClick = useRef(false);

  activeRef.current = active;
  browseRef.current = browse;

  // MARK: 行高测量

  const measure = useCallback(() => {
    const viewport = viewportRef.current;
    if (!viewport) return;
    setHeight(viewport.clientHeight);
    setTops(rows.map((_, index) => rowRefs.current[index]?.offsetTop ?? 0));
  }, [rows]);

  useLayoutEffect(() => {
    measure();
  }, [rows, measure]);

  useEffect(() => {
    const viewport = viewportRef.current;
    const inner = innerRef.current;
    if (!viewport || !inner) return;
    const observer = new ResizeObserver(() => measure());
    observer.observe(viewport);
    observer.observe(inner);
    return () => observer.disconnect();
  }, [measure]);

  // MARK: 换歌重置

  useEffect(() => {
    activeRef.current = -1;
    anchorRef.current = null;
    setActive(-1);
    setBrowse(0);
    setBrowsing(false);
    setStaggered(true);
    if (resumeRef.current) window.clearTimeout(resumeRef.current);
  }, [current?.id]);

  // MARK: 60Hz 跟随播放找当前行（只在换行时写 state）

  useEffect(() => {
    if (rows.length === 0) {
      activeRef.current = -1;
      setActive(-1);
      return;
    }

    let raf = 0;
    let lastTick = 0;
    const tick = (now: number) => {
      raf = requestAnimationFrame(tick);
      // 暂停时 4Hz 就够，避免空转。
      if (!playing && now - lastTick < 200) return;
      lastTick = now;

      const index = rowIndexAt(rows, playbackTime() + offset);
      if (index === activeRef.current) return;

      const previous = activeRef.current;
      activeRef.current = index;
      setActive(index);
      if (previous >= 0 && index >= 0) {
        // 跳得太远时别做整屏级联波浪。
        setStaggered(Math.abs(index - previous) <= 3);
      }
    };

    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [rows, offset, playing]);

  useEffect(
    () => () => {
      if (resumeRef.current) window.clearTimeout(resumeRef.current);
    },
    [],
  );

  // MARK: 手动翻看

  const clampBrowse = useCallback(
    (value: number) => {
      if (tops.length === 0) return 0;
      const cur = Math.min(Math.max(anchorRef.current ?? activeRef.current, 0), tops.length - 1);
      const last = tops[tops.length - 1] ?? 0;
      return Math.min(Math.max(value, tops[cur] - last), tops[cur]);
    },
    [tops],
  );

  const beginBrowse = () => {
    if (anchorRef.current === null) {
      anchorRef.current = Math.max(activeRef.current, 0);
      setBrowsing(true);
    }
    if (resumeRef.current) window.clearTimeout(resumeRef.current);
  };

  const scheduleResume = () => {
    if (resumeRef.current) window.clearTimeout(resumeRef.current);
    resumeRef.current = window.setTimeout(() => {
      anchorRef.current = null;
      setBrowsing(false);
      setBrowse(0);
    }, RESUME_DELAY);
  };

  const onWheel = (event: ReactWheelEvent<HTMLDivElement>) => {
    if (rows.length === 0) return;
    beginBrowse();
    setBrowse((value) => clampBrowse(value + event.deltaY));
    scheduleResume();
  };

  const onPointerDown = (event: ReactPointerEvent<HTMLDivElement>) => {
    if (event.button !== 0) return;
    event.currentTarget.setPointerCapture(event.pointerId);
    suppressClick.current = false;
    dragRef.current = { y: event.clientY, base: browseRef.current, moved: false };
  };

  const onPointerMove = (event: ReactPointerEvent<HTMLDivElement>) => {
    const drag = dragRef.current;
    if (!drag) return;
    const delta = event.clientY - drag.y;
    if (!drag.moved) {
      if (Math.abs(delta) < 4) return;
      drag.moved = true;
      suppressClick.current = true;
      beginBrowse();
      setDragging(true);
    }
    setBrowse(clampBrowse(drag.base + delta));
  };

  const endDrag = () => {
    const drag = dragRef.current;
    dragRef.current = null;
    if (!drag?.moved) return;
    setDragging(false);
    scheduleResume();
  };

  const onLineClick = (row: LyricRow) => {
    if (suppressClick.current) {
      suppressClick.current = false;
      return;
    }
    if (row.kind === 'interlude') return;
    if (resumeRef.current) window.clearTimeout(resumeRef.current);
    anchorRef.current = null;
    setBrowsing(false);
    setBrowse(0);
    seek(Math.max(row.start - offset, 0));
  };

  // MARK: 渲染

  if (!current) {
    return (
      <div className="lyrics-empty">
        <MusicNote2Regular style={{ fontSize: 26 }} />
        <span>播放一首歌，这里会显示歌词</span>
      </div>
    );
  }

  if (rows.length === 0) {
    return (
      <div className="lyrics-empty">
        {loading ? (
          <>
            <span className="boot-spinner" style={{ width: 18, height: 18, borderWidth: 2 }} />
            <span>歌词加载中…</span>
          </>
        ) : (
          <>
            <MusicNote2Regular style={{ fontSize: 26 }} />
            <span>这首歌暂时没有歌词</span>
          </>
        )}
      </div>
    );
  }

  const cur = Math.min(Math.max(anchorRef.current ?? active, 0), rows.length - 1);
  const shift = height * ANCHOR_RATIO - (tops[cur] ?? 0) + browse;
  const innerStyle: CSSProperties = {
    transform: `translate3d(0, ${shift}px, 0)`,
    transition:
      dragging || browsing ? 'none' : 'transform 620ms cubic-bezier(0.16, 1, 0.3, 1)',
  };

  return (
    <div className="lyrics">
      <div
        className="lyrics__viewport"
        ref={viewportRef}
        onWheel={onWheel}
        onPointerDown={onPointerDown}
        onPointerMove={onPointerMove}
        onPointerUp={endDrag}
        onPointerCancel={endDrag}
      >
        <div className="lyrics__inner" ref={innerRef} style={innerStyle}>
          {rows.map((row, index) => (
            <div
              key={row.id}
              className="lyric-row-wrap"
              ref={(element) => {
                rowRefs.current[index] = element;
              }}
            >
              <LyricRowView
                row={row}
                relative={index - active}
                isActive={index === active}
                browsing={browsing}
                staggered={staggered}
                offset={offset}
                onTap={() => onLineClick(row)}
              />
            </div>
          ))}
        </div>
      </div>
    </div>
  );
}

// MARK: - 一行

interface RowProps {
  row: LyricRow;
  relative: number;
  isActive: boolean;
  browsing: boolean;
  staggered: boolean;
  offset: number;
  onTap: () => void;
}

function LyricRowView({ row, relative, isActive, browsing, staggered, offset, onTap }: RowProps) {
  if (row.kind === 'interlude') {
    return (
      <div className={`lyric-row lyric-row--interlude ${isActive ? 'is-active' : ''}`}>
        {isActive ? <ActiveInterlude row={row} offset={offset} /> : null}
      </div>
    );
  }

  const scale = isActive || browsing ? 1 : 0.92;
  const opacity = isActive || browsing ? 1 : Math.max(0.4, 1 - 0.14 * Math.abs(relative));
  const blur = isActive || browsing ? 0 : Math.min(0.8 + 0.7 * Math.max(Math.abs(relative) - 1, 0), 4);
  const delay = staggered && relative > 0 ? Math.min(relative, 8) * 40 : 0;

  return (
    <div
      className={`lyric-row ${isActive ? 'is-active' : ''} ${row.isBackgroundVocal ? 'lyric-row--bg-vocal' : ''}`}
      style={{
        transform: `scale(${scale})`,
        opacity,
        filter: blur > 0.05 ? `blur(${blur}px)` : undefined,
        transitionDelay: delay ? `${delay}ms` : undefined,
      }}
      onClick={onTap}
    >
      <div className="lyric-tokens">
        {isActive ? (
          <ActiveTokens row={row} offset={offset} />
        ) : (
          row.tokens.map((token, index) => (
            <Fragment key={index}>
              <span className="lyric-token">
                <span className="lyric-token__base">{token.text}</span>
              </span>
              {token.spaceAfter ? <span className="lyric-space" /> : null}
            </Fragment>
          ))
        )}
      </div>
      {row.translation ? <div className="lyric-translation">{row.translation}</div> : null}
    </div>
  );
}

// MARK: - 当前行：逐帧扫光

function ActiveTokens({ row, offset }: { row: LyricRow; offset: number }) {
  const playing = usePlayerStore((state) => state.playing);
  const elapsed = usePlayerStore((state) => state.elapsed);
  const [time, setTime] = useState(() => playbackTime() + offset);

  useEffect(() => {
    if (!playing) return;
    let raf = 0;
    const tick = () => {
      setTime(playbackTime() + offset);
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [playing, offset]);

  const now = playing ? time : elapsed + offset;

  return (
    <>
      {row.tokens.map((token, index) => (
        <Fragment key={index}>
          <Token token={token} progress={tokenProgress(token, now)} />
          {token.spaceAfter ? <span className="lyric-space" /> : null}
        </Fragment>
      ))}
    </>
  );
}

function tokenProgress(token: LyricToken, time: number): number {
  const span = token.end - token.start;
  if (span <= 0.001) return time >= token.start ? 1 : 0;
  return Math.min(Math.max((time - token.start) / span, 0), 1);
}

function Token({ token, progress }: { token: LyricToken; progress: number }) {
  const p = Math.min(Math.max(progress, 0), 1);
  // smoothstep：起步和收尾都柔和一点。
  const eased = p * p * (3 - 2 * p);
  const lift = -2.5 * eased;

  // 对称窄羽化：以真实进度 p 为中心，拉长音紧咬人声不超前。
  const feather = 0.24;
  const half = feather * 0.5;
  const solid = Math.min(Math.max(p - half, 0), 1);
  const clear = Math.min(Math.max(p + half, 0), 1);
  const mask = `linear-gradient(90deg, #000 ${solid * 100}%, transparent ${clear * 100}%)`;

  return (
    <span
      className="lyric-token"
      style={{ transform: lift ? `translateY(${lift}px)` : undefined }}
    >
      <span className="lyric-token__base">{token.text}</span>
      {p > 0 ? (
        <span
          className="lyric-token__fill"
          style={{ WebkitMaskImage: mask, maskImage: mask }}
        >
          {token.text}
        </span>
      ) : null}
    </span>
  );
}

// MARK: - 间奏三点（与 Apple 端对齐：错峰轻弹进场 + 液态相位呼吸 + 临唱蓄力收束）

function backOut(t: number): number {
  const p = Math.min(Math.max(t, 0), 1);
  const c1 = 1.70158;
  const c3 = c1 + 1;
  const inv = p - 1;
  return 1 + c3 * inv * inv * inv + c1 * inv * inv;
}

function ActiveInterlude({ row, offset }: { row: LyricRow; offset: number }) {
  const playing = usePlayerStore((state) => state.playing);
  const elapsed = usePlayerStore((state) => state.elapsed);
  const [time, setTime] = useState(() => playbackTime() + offset);

  useEffect(() => {
    if (!playing) return;
    let raf = 0;
    const tick = () => {
      setTime(playbackTime() + offset);
      raf = requestAnimationFrame(tick);
    };
    raf = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(raf);
  }, [playing, offset]);

  const now = playing ? time : elapsed + offset;
  const total = Math.max(row.end - row.start, 0.1);
  const elapsedInRow = Math.max(now - row.start, 0);
  const fraction = Math.min(Math.max(elapsedInRow / total, 0), 1);
  const remaining = Math.max(row.end - now, 0);

  const exitWindow = Math.min(0.65, total * 0.45);
  const anticSpan = exitWindow * 0.38;
  const shrinkSpan = Math.max(exitWindow - anticSpan, 0.05);

  let exitScale = 1;
  let exitOpacity = 1;
  if (remaining < shrinkSpan) {
    const u = Math.min(Math.max(remaining / shrinkSpan, 0), 1);
    const smooth = u * u * (3 - 2 * u);
    exitScale = 0.32 + 0.82 * smooth;
    exitOpacity = smooth;
  } else if (remaining < exitWindow) {
    const u = Math.min(Math.max((exitWindow - remaining) / Math.max(anticSpan, 0.05), 0), 1);
    exitScale = 1 + 0.14 * Math.sin(u * Math.PI * 0.5);
  }

  return (
    <div
      className="lyric-interlude"
      style={{
        transform: `scale(${exitScale})`,
        transformOrigin: 'center center',
        opacity: exitOpacity,
      }}
    >
      {[0, 1, 2].map((index) => {
        const dotEnterT = Math.min(Math.max((elapsedInRow - index * 0.08) / 0.36, 0), 1);
        const dotEnterScale = backOut(dotEnterT);
        const dotEnterOpacity = Math.min(Math.max(dotEnterT * 1.4, 0), 1);

        const raw = Math.min(Math.max(fraction * 3 - index, 0), 1);
        const lit = raw * raw * (3 - 2 * raw);

        const phase = (now * 2 * Math.PI) / 2.2 - index * 0.65;
        const wave = Math.sin(phase);
        const breathe = 1 + (0.05 + 0.1 * lit) * wave;
        const floatY = -(0.8 + 1.4 * lit) * wave;

        const scale = Math.max(0.01, dotEnterScale * (0.86 + 0.18 * lit) * breathe);
        const opacity = dotEnterOpacity * (0.24 + 0.74 * lit);

        return (
          <span
            key={index}
            className="lyric-dot"
            style={{
              opacity,
              transform: `translateY(${floatY.toFixed(2)}px) scale(${scale.toFixed(3)})`,
              boxShadow: lit > 0.05 ? `0 0 ${(7 * lit).toFixed(1)}px rgba(255, 255, 255, ${(0.45 * lit).toFixed(2)})` : 'none',
            }}
          />
        );
      })}
    </div>
  );
}
