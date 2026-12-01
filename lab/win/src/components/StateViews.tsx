import type { ReactNode } from 'react';
import { WarningRegular } from '@fluentui/react-icons';

export function LoadingRows({ rows = 6 }: { rows?: number }) {
  return (
    <div className="song-list" aria-busy="true">
      {Array.from({ length: rows }).map((_, index) => (
        <div className="skeleton-row" key={index}>
          <div className="skeleton" style={{ width: 18, height: 12, margin: '0 auto' }} />
          <div className="skeleton" style={{ width: 42, height: 42, borderRadius: 9 }} />
          <div style={{ display: 'flex', flexDirection: 'column', gap: 6 }}>
            <div className="skeleton" style={{ width: `${52 + ((index * 13) % 30)}%`, height: 12 }} />
            <div className="skeleton" style={{ width: `${30 + ((index * 7) % 20)}%`, height: 10 }} />
          </div>
          <div className="skeleton" style={{ width: 40, height: 10 }} />
        </div>
      ))}
    </div>
  );
}

export function PageLoading({ label = '加载中…' }: { label?: string }) {
  return (
    <div className="empty-state">
      <strong className="empty-title">{label}</strong>
      <span className="empty-hint">正在从服务器读取数据，请稍候。</span>
    </div>
  );
}

export function EmptyState({
  icon,
  title,
  hint,
  action,
}: {
  icon?: ReactNode;
  title: string;
  hint?: string;
  action?: ReactNode;
}) {
  return (
    <div className="empty-state">
      {icon ? <div className="empty-icon">{icon}</div> : null}
      <div className="empty-title">{title}</div>
      {hint ? <div className="empty-hint">{hint}</div> : null}
      {action ? <div style={{ marginTop: 8 }}>{action}</div> : null}
    </div>
  );
}

export function ErrorState({ message, onRetry }: { message: string; onRetry?: () => void }) {
  return (
    <div className="error-state">
      <div className="error-icon">
        <WarningRegular />
      </div>
      <div className="empty-title">出了点问题</div>
      <div className="empty-hint">{message}</div>
      {onRetry ? (
        <button className="btn small" style={{ marginTop: 8 }} onClick={onRetry}>
          重试
        </button>
      ) : null}
    </div>
  );
}
