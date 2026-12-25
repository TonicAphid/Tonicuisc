import { useEffect, useRef, useState } from 'react';
import type { FormEvent } from 'react';
import { CloudArrowDownRegular, DismissRegular } from '@fluentui/react-icons';
import { api } from '../lib/api';
import type { ImportJob } from '../types';
import { toast } from '../stores/toast';

interface ImportPlaylistDialogProps {
  open: boolean;
  onClose: () => void;
  onImported: (playlistId?: string | null) => void;
}

export default function ImportPlaylistDialog({ open, onClose, onImported }: ImportPlaylistDialogProps) {
  const [url, setUrl] = useState('');
  const [name, setName] = useState('');
  const [isPublic, setIsPublic] = useState(false);
  const [submitting, setSubmitting] = useState(false);
  const [job, setJob] = useState<ImportJob | null>(null);
  const [error, setError] = useState<string | null>(null);
  const pollRef = useRef<number | undefined>(undefined);

  useEffect(() => {
    return () => {
      if (pollRef.current) window.clearTimeout(pollRef.current);
    };
  }, []);

  useEffect(() => {
    if (!open) {
      if (pollRef.current) window.clearTimeout(pollRef.current);
      setError(null);
      if (job?.status === 'done' || job?.status === 'failed' || job?.status === 'cancelled') {
        setJob(null);
        setUrl('');
        setName('');
      }
    }
  }, [open, job?.status]);

  if (!open) return null;

  const pollJob = (jobId: string) => {
    pollRef.current = window.setTimeout(async () => {
      try {
        const latest = await api.get<ImportJob>(`/api/import/jobs/${encodeURIComponent(jobId)}`);
        setJob(latest);
        if (latest.status === 'queued' || latest.status === 'running') {
          pollJob(jobId);
          return;
        }
        if (latest.status === 'done') {
          toast(`导入完成：匹配 ${latest.matched} / ${latest.total} 首`, 'success');
          onImported(latest.playlist_id);
        } else if (latest.status === 'failed') {
          setError(latest.error || '导入失败');
        }
      } catch (err) {
        setError((err as Error).message);
      }
    }, 1200);
  };

  const onSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const cleaned = url.trim();
    if (!cleaned) return;
    setSubmitting(true);
    setError(null);
    try {
      const created = await api.post<ImportJob>('/api/import/qq', {
        url: cleaned,
        name: name.trim() || undefined,
        public: isPublic,
      });
      setJob(created);
      pollJob(created.id);
    } catch (err) {
      setError((err as Error).message);
    } finally {
      setSubmitting(false);
    }
  };

  const cancelJob = async () => {
    if (!job) return;
    try {
      await api.delete(`/api/import/jobs/${encodeURIComponent(job.id)}`);
      if (pollRef.current) window.clearTimeout(pollRef.current);
      setJob({ ...job, status: 'cancelled' });
      toast('已取消导入');
    } catch (err) {
      toast((err as Error).message, 'error');
    }
  };

  const running = job && (job.status === 'queued' || job.status === 'running');
  const progressPct = job && job.total > 0 ? Math.min(100, Math.round((job.done / job.total) * 100)) : 0;

  return (
    <div className="modal-backdrop" onClick={() => !running && onClose()}>
      <div className="modal-card" onClick={(e) => e.stopPropagation()} role="dialog" aria-label="导入 QQ 音乐歌单">
        <div className="modal-head">
          <div className="modal-title">
            <CloudArrowDownRegular />
            <span>导入 QQ 音乐歌单</span>
          </div>
          <button className="icon-button" onClick={onClose} aria-label="关闭">
            <DismissRegular />
          </button>
        </div>

        {!job ? (
          <form className="modal-body" onSubmit={onSubmit}>
            <label className="field">
              <span className="field__label">QQ 音乐歌单链接或 ID</span>
              <input
                className="input"
                value={url}
                onChange={(e) => setUrl(e.target.value)}
                placeholder="https://y.qq.com/n/ryqq/playlist/... 或纯数字 ID"
                autoFocus
                required
              />
            </label>
            <label className="field">
              <span className="field__label">歌单名称（可选，留空沿用原名）</span>
              <input
                className="input"
                value={name}
                onChange={(e) => setName(e.target.value)}
                placeholder="例如：开车循环"
              />
            </label>
            <label className="check-row">
              <input type="checkbox" checked={isPublic} onChange={(e) => setIsPublic(e.target.checked)} />
              <span>设为公开歌单（其他用户可在公开歌单中搜到）</span>
            </label>
            {error ? <div className="form-error">{error}</div> : null}
            <div className="modal-actions">
              <button type="button" className="btn" onClick={onClose}>
                取消
              </button>
              <button type="submit" className="btn primary" disabled={submitting || !url.trim()}>
                {submitting ? '正在提交…' : '开始导入'}
              </button>
            </div>
          </form>
        ) : (
          <div className="modal-body">
            <div className="import-status">
              <div className="import-status__title">{job.playlist_name || job.source_name || '正在解析歌单…'}</div>
              <div className="import-status__meta">
                进度 {job.done} / {job.total || '?'} · 已匹配 {job.matched} · 未找到 {job.missed}
              </div>
              <div className="import-bar">
                <div className="import-bar__fill" style={{ width: `${progressPct}%` }} />
              </div>
              {error ? <div className="form-error">{error}</div> : null}
            </div>
            <div className="modal-actions">
              {running ? (
                <button type="button" className="btn" onClick={cancelJob}>
                  取消任务
                </button>
              ) : (
                <button type="button" className="btn primary" onClick={onClose}>
                  完成
                </button>
              )}
            </div>
          </div>
        )}
      </div>
    </div>
  );
}
