import { useCallback, useEffect, useState } from 'react';
import { PersonRegular, SettingsRegular, SignOutRegular } from '@fluentui/react-icons';
import { useNavigate } from 'react-router-dom';
import { api } from '../lib/api';
import { dateTime } from '../lib/format';
import type { ListenHeatmap } from '../types';
import { useLibraryStore } from '../stores/library';
import { usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';
import Heatmap from '../components/Heatmap';

export default function ProfilePage() {
  const navigate = useNavigate();
  const authenticated = useSessionStore((state) => state.authenticated);
  const authEnabled = useSessionStore((state) => state.authEnabled);
  const account = useSessionStore((state) => state.account);
  const openLogin = useSessionStore((state) => state.openLogin);
  const signOut = useSessionStore((state) => state.signOut);
  const playing = usePlayerStore((state) => state.playing);

  const [data, setData] = useState<ListenHeatmap | null>(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState<string | null>(null);

  const load = useCallback(
    async (silent = false) => {
      if (!authenticated) return;
      if (!silent) setLoading(true);
      try {
        const result = await api.get<ListenHeatmap>('/api/stats/heatmap', { query: { days: 200 } });
        setData(result);
        setError(null);
      } catch (loadError) {
        if (!silent) setError((loadError as Error).message);
      } finally {
        if (!silent) setLoading(false);
      }
    },
    [authenticated],
  );

  useEffect(() => {
    if (!authenticated) {
      setData(null);
      setError(null);
      setLoading(false);
      return;
    }
    void load();
  }, [authenticated, load]);

  // 播放中 10 秒静默刷新；页面隐藏 / 暂停时不轮询
  useEffect(() => {
    if (!authenticated || !playing) return;
    const timer = window.setInterval(() => {
      if (document.visibilityState === 'visible') void load(true);
    }, 10_000);
    return () => window.clearInterval(timer);
  }, [authenticated, playing, load]);

  useEffect(() => {
    const onFocus = () => {
      if (authenticated) void load(true);
    };
    window.addEventListener('focus', onFocus);
    return () => window.removeEventListener('focus', onFocus);
  }, [authenticated, load]);

  const username = account?.username || account?.device_name || '未登录';
  const initial = (account?.username || account?.device_name || '?').trim().charAt(0).toUpperCase() || '?';

  return (
    <div className="page">
      <section className="profile-card">
        <div className="avatar">{authenticated ? initial : <PersonRegular />}</div>
        <div className="profile-info">
          <div className="profile-name">{authenticated ? username : '未登录'}</div>
          <div className="profile-meta">
            {authenticated ? (
              <>
                <span>设备：{account?.device_name || 'Windows'}</span>
                <span>账户：{account?.user_id ? `${account.user_id.slice(0, 8)}…` : '—'}</span>
                <span>加入：{dateTime(account?.created_at)}</span>
              </>
            ) : (
              <span>登录后可以看到账户信息和听歌热力图。</span>
            )}
          </div>
        </div>
        <div className="profile-actions">
          <button className="btn" onClick={() => navigate('/settings')}>
            <SettingsRegular /> 设置
          </button>
          {authenticated ? (
            authEnabled ? (
              <button
                className="btn danger"
                onClick={() => {
                  if (!window.confirm('确定退出登录吗？本机保存的 API Key 会被清除。')) return;
                  void signOut().then(() => {
                    useLibraryStore.getState().reset();
                    toast('已退出登录', 'success');
                  });
                }}
              >
                <SignOutRegular /> 退出登录
              </button>
            ) : null
          ) : (
            <button className="btn primary" onClick={openLogin}>
              登录
            </button>
          )}
        </div>

        {authenticated ? (
          <div className="kv-list">
            <div className="kv">
              <div className="kv__k">设备 ID</div>
              <div className="kv__v mono">{account?.device_id || '—'}</div>
            </div>
            <div className="kv">
              <div className="kv__k">用户 ID</div>
              <div className="kv__v mono">{account?.user_id || '—'}</div>
            </div>
            <div className="kv">
              <div className="kv__k">最近在线</div>
              <div className="kv__v">{dateTime(account?.last_seen)}</div>
            </div>
          </div>
        ) : null}
      </section>

      {authenticated ? (
        <Heatmap data={data} loading={loading} error={error} onRetry={() => void load()} />
      ) : (
        <section className="panel panel-pad">
          <div className="empty-state">
            <div className="empty-icon">
              <PersonRegular />
            </div>
            <div className="empty-title">登录后开始记录听歌时长</div>
            <div className="empty-hint">账户累计、连续天数、单日最多和 26 周热力图都会显示在这里。</div>
            <button className="btn primary" style={{ marginTop: 8 }} onClick={openLogin}>
              登录
            </button>
          </div>
        </section>
      )}
    </div>
  );
}
