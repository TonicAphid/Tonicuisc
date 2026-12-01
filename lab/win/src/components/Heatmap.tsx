import { useMemo } from 'react';
import { durationText, keyOfDate } from '../lib/format';
import type { ListenHeatmap } from '../types';
import { ErrorState } from './StateViews';

const CAP_SECONDS = 12 * 3600;

function levelOf(seconds: number): number {
  if (seconds <= 0) return 0;
  const ratio = Math.min(1, seconds / CAP_SECONDS);
  if (ratio < 0.08) return 1;
  if (ratio < 0.2) return 2;
  if (ratio < 0.45) return 3;
  if (ratio < 0.8) return 4;
  return 5;
}

const WEEKDAYS = ['', '一', '', '三', '', '五', ''];

interface Props {
  data: ListenHeatmap | null;
  loading?: boolean;
  error?: string | null;
  onRetry?: () => void;
}

export default function Heatmap({ data, loading = false, error = null, onRetry }: Props) {
  const grid = useMemo(() => {
    const today = new Date();
    today.setHours(0, 0, 0, 0);
    const start = new Date(today);
    start.setDate(start.getDate() - (25 * 7 + today.getDay()));

    const values = new Map<string, number>();
    for (const item of data?.items ?? []) {
      values.set(item.date, item.seconds);
    }

    const cells: Array<{ key: string; seconds: number; future: boolean; label: string }> = [];
    for (let index = 0; index < 26 * 7; index += 1) {
      const date = new Date(start);
      date.setDate(start.getDate() + index);
      const key = keyOfDate(date);
      const seconds = values.get(key) ?? 0;
      const future = date.getTime() > today.getTime();
      cells.push({
        key,
        seconds,
        future,
        label: `${date.getMonth() + 1} 月 ${date.getDate()} 日 · ${
          seconds > 0 ? durationText(seconds) : '没有听歌'
        }`,
      });
    }
    return { cells, todayKey: keyOfDate(today), values };
  }, [data]);

  const todaySeconds = grid.values.get(grid.todayKey) ?? 0;

  return (
    <section className="panel panel-pad">
      <div className="section-head" style={{ marginBottom: 14 }}>
        <h2 className="section-title">听歌热力图</h2>
        <span className="hint" style={{ marginLeft: 'auto' }}>
          近 26 周 · 单日封顶 12 小时
        </span>
      </div>

      {error ? (
        <ErrorState message={error} onRetry={onRetry} />
      ) : !data ? (
        <div className="hint" style={{ padding: '24px 0' }}>
          {loading ? '正在读取听歌统计…' : '登录后开始记录听歌时长。'}
        </div>
      ) : (
        <>
          <div className="stat-grid">
            <div className="stat">
              <div className="stat__value">{durationText(data.total_seconds)}</div>
              <div className="stat__label">账户累计</div>
            </div>
            <div className="stat">
              <div className="stat__value">{durationText(todaySeconds)}</div>
              <div className="stat__label">今天</div>
            </div>
            <div className="stat">
              <div className="stat__value">{data.streak_days} 天</div>
              <div className="stat__label">连续听歌</div>
            </div>
            <div className="stat">
              <div className="stat__value">{durationText(data.peak_seconds)}</div>
              <div className="stat__label">单日最多</div>
            </div>
          </div>

          <div className="heatmap">
            <div className="heatmap__weekdays">
              {WEEKDAYS.map((label, index) => (
                <span key={index}>{label}</span>
              ))}
            </div>
            <div className="heatmap__scroll">
              <div className="heatmap__grid">
                {grid.cells.map((cell) => (
                  <div
                    key={cell.key}
                    className={`heat-cell level-${levelOf(cell.seconds)} ${cell.future ? 'future' : ''}`}
                    title={cell.future ? '' : cell.label}
                  />
                ))}
              </div>
            </div>
          </div>

          <div className="row" style={{ marginTop: 12 }}>
            <span className="hint">每格一天，颜色越深听得越久。</span>
            <div className="heatmap__legend">
              少
              {[0, 1, 2, 3, 4, 5].map((level) => (
                <span key={level} className={`legend-cell heat-cell level-${level}`} style={{ width: 11, height: 11 }} />
              ))}
              多
            </div>
          </div>
          <div className="hint" style={{ marginTop: 8 }}>
            累计按账户统计，包含其他已登录客户端；播放中约每 20 秒同步一次，这一页每 10 秒静默刷新。
          </div>
        </>
      )}
    </section>
  );
}
