import { useEffect, useState } from 'react';
import { DismissRegular, FolderRegular } from '@fluentui/react-icons';
import { api } from '../lib/api';
import type { Playlist } from '../types';
import { toast } from '../stores/toast';

interface Props {
  open: boolean;
  onClose: () => void;
  onCreated?: (playlist: Playlist) => void;
}

export default function CreatePlaylistDialog({ open, onClose, onCreated }: Props) {
  const [name, setName] = useState('');
  const [description, setDescription] = useState('');
  const [isPublic, setIsPublic] = useState(false);
  const [busy, setBusy] = useState(false);

  useEffect(() => {
    if (open) return;
    setName('');
    setDescription('');
    setIsPublic(false);
    setBusy(false);
  }, [open]);

  useEffect(() => {
    if (!open) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, onClose]);

  if (!open) return null;

  const submit = async () => {
    const trimmed = name.trim();
    if (!trimmed || busy) return;
    setBusy(true);
    try {
      const playlist = await api.post<Playlist>('/api/playlists', {
        name: trimmed,
        description: description.trim(),
        public: isPublic,
      });
      toast(`歌单「${trimmed}」已创建`, 'success');
      onCreated?.(playlist);
      onClose();
    } catch (error) {
      toast(`创建失败：${(error as Error).message}`, 'error');
    } finally {
      setBusy(false);
    }
  };

  return (
    <div
      className="overlay"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) onClose();
      }}
    >
      <div className="dialog" role="dialog" aria-modal="true" aria-label="新建歌单">
        <div className="dialog-head">
          <span style={{ display: 'inline-flex', fontSize: 18 }}>
            <FolderRegular />
          </span>
          <h2 className="dialog-title">新建歌单</h2>
          <button className="icon-button" onClick={onClose} aria-label="关闭">
            <DismissRegular />
          </button>
        </div>
        <div className="dialog-body">
          <div className="field">
            <label htmlFor="playlist-name">名称</label>
            <input
              id="playlist-name"
              className="text-input"
              placeholder="例如：通勤路上"
              maxLength={60}
              value={name}
              autoFocus
              onChange={(event) => setName(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === 'Enter') void submit();
              }}
            />
          </div>
          <div className="field">
            <label htmlFor="playlist-desc">简介（可选）</label>
            <textarea
              id="playlist-desc"
              className="text-input textarea"
              placeholder="给这个歌单写一句话"
              maxLength={300}
              value={description}
              onChange={(event) => setDescription(event.target.value)}
            />
          </div>
          <label className="switch">
            <input type="checkbox" checked={isPublic} onChange={(event) => setIsPublic(event.target.checked)} />
            <span className="switch-track" />
            <span>公开歌单（其他人可以在公开歌单里搜到）</span>
          </label>
        </div>
        <div className="dialog-foot">
          <button className="btn ghost" onClick={onClose} disabled={busy}>
            取消
          </button>
          <button className="btn primary" onClick={() => void submit()} disabled={busy || !name.trim()}>
            {busy ? '创建中…' : '创建'}
          </button>
        </div>
      </div>
    </div>
  );
}
