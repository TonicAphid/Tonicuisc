import { useCallback, useEffect, useRef, useState } from 'react';
import type { PointerEvent as ReactPointerEvent } from 'react';
import { formatTime } from '../lib/format';

interface PlayerScrubberProps {
  elapsed: number;
  buffered?: number;
  duration: number;
  chorusTime?: number | null;
  disabled?: boolean;
  immersive?: boolean;
  onSeek: (time: number) => void;
}

/// 现代播放进度条：支持缓冲轨、悬停放大、拖拽预览以及副歌标记点（点击直达副歌）。
export default function PlayerScrubber({
  elapsed,
  buffered = 0,
  duration,
  chorusTime = null,
  disabled = false,
  immersive = false,
  onSeek,
}: PlayerScrubberProps) {
  const trackRef = useRef<HTMLDivElement>(null);
  const [dragging, setDragging] = useState(false);
  const [dragTime, setDragTime] = useState<number | null>(null);

  useEffect(() => {
    if (disabled) {
      setDragging(false);
      setDragTime(null);
    }
  }, [disabled]);

  const timeFromClientX = useCallback(
    (clientX: number): number => {
      const rect = trackRef.current?.getBoundingClientRect();
      if (!rect || rect.width <= 0 || duration <= 0) return 0;
      const ratio = Math.min(Math.max((clientX - rect.left) / rect.width, 0), 1);
      return ratio * duration;
    },
    [duration],
  );

  const onPointerDown = (event: ReactPointerEvent<HTMLDivElement>) => {
    if (disabled || duration <= 0 || event.button !== 0) return;
    event.currentTarget.setPointerCapture(event.pointerId);
    const t = timeFromClientX(event.clientX);
    setDragging(true);
    setDragTime(t);
  };

  const onPointerMove = (event: ReactPointerEvent<HTMLDivElement>) => {
    if (!dragging) return;
    setDragTime(timeFromClientX(event.clientX));
  };

  const finishDrag = (event: ReactPointerEvent<HTMLDivElement>) => {
    if (!dragging) return;
    const t = timeFromClientX(event.clientX);
    setDragging(false);
    setDragTime(null);
    onSeek(t);
  };

  const shown = dragTime ?? elapsed;
  const playPct = duration > 0 ? Math.min(100, Math.max(0, (shown / duration) * 100)) : 0;
  const bufPct = duration > 0 ? Math.min(100, Math.max(playPct, (buffered / duration) * 100)) : 0;
  const chorusPct =
    chorusTime !== null && duration > 0 && chorusTime > 1 && chorusTime < duration - 1
      ? Math.min(98, Math.max(2, (chorusTime / duration) * 100))
      : null;

  return (
    <div
      className={`scrubber ${immersive ? 'scrubber--immersive' : ''} ${dragging ? 'is-dragging' : ''} ${disabled ? 'is-disabled' : ''}`}
      ref={trackRef}
      role="slider"
      tabIndex={disabled ? -1 : 0}
      aria-label="播放进度"
      aria-valuemin={0}
      aria-valuemax={Math.round(duration)}
      aria-valuenow={Math.round(shown)}
      onPointerDown={onPointerDown}
      onPointerMove={onPointerMove}
      onPointerUp={finishDrag}
      onPointerCancel={finishDrag}
    >
      <div className="scrubber__rail">
        <div className="scrubber__buffered" style={{ width: `${bufPct}%` }} />
        <div className="scrubber__fill" style={{ width: `${playPct}%` }} />
        {chorusPct !== null ? (
          <button
            type="button"
            className="scrubber__chorus"
            style={{ left: `${chorusPct}%` }}
            title={`副歌 · ${formatTime(chorusTime!)}（点击跳转）`}
            aria-label={`跳转到副歌 ${formatTime(chorusTime!)}`}
            onPointerDown={(e) => e.stopPropagation()}
            onClick={(e) => {
              e.stopPropagation();
              if (!disabled && chorusTime !== null) onSeek(chorusTime);
            }}
          />
        ) : null}
        <div className="scrubber__thumb" style={{ left: `${playPct}%` }} />
      </div>
    </div>
  );
}
