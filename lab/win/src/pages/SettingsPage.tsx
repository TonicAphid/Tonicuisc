import { useEffect, useState } from 'react';
import {
  ArrowSyncRegular,
  CloudRegular,
  DeleteRegular,
  PersonRegular,
  SignOutRegular,
  Speaker2Regular,
} from '@fluentui/react-icons';
import { invoke } from '@tauri-apps/api/core';
import { dateTime, formatBytes } from '../lib/format';
import { clearLyricsCache } from '../lib/lyricsCache';
import type { PlaybackMode } from '../types';
import { useLibraryStore } from '../stores/library';
import { useSessionStore } from '../stores/session';
import type { ThemeMode } from '../stores/session';
import { usePlayerStore } from '../stores/player';
import { toast } from '../stores/toast';

const MODES: Array<{ value: PlaybackMode; label: string }> = [
  { value: 'sequential', label: '顺序播放' },
  { value: 'repeatAll', label: '列表循环' },
  { value: 'repeatOne', label: '单曲循环' },
  { value: 'shuffle', label: '随机播放' },
];

const THEMES: Array<{ value: ThemeMode; label: string }> = [
  { value: 'system', label: '跟随系统' },
  { value: 'light', label: '浅色' },
  { value: 'dark', label: '深色' },
];

const CACHE_LIMITS = [256, 512, 1024, 2048];

interface CacheReport {
  count: number;
  bytes: number;
  path: string;
  enabled: boolean;
  limit_mb: number;
}

const STATUS_TEXT: Record<string, string> = {
  online: '已连接',
  offline: '连接失败',
  checking: '连接中…',
  unknown: '未配置',
};

export default function SettingsPage() {
  const baseUrl = useSessionStore((state) => state.baseUrl);
  const serverStatus = useSessionStore((state) => state.serverStatus);
  const setBaseUrl = useSessionStore((state) => state.setBaseUrl);
  const checkServer = useSessionStore((state) => state.checkServer);
  const authenticated = useSessionStore((state) => state.authenticated);
  const authEnabled = useSessionStore((state) => state.authEnabled);
  const account = useSessionStore((state) => state.account);
  const openLogin = useSessionStore((state) => state.openLogin);
  const loginWithKey = useSessionStore((state) => state.loginWithKey);
  const signOut = useSessionStore((state) => state.signOut);
  const devices = useSessionStore((state) => state.devices);
  const refreshDevices = useSessionStore((state) => state.refreshDevices);
  const revokeDevice = useSessionStore((state) => state.revokeDevice);
  const themeMode = useSessionStore((state) => state.themeMode);
  const setThemeMode = useSessionStore((state) => state.setThemeMode);
  const osVersion = useSessionStore((state) => state.osVersion);
  const appVersion = useSessionStore((state) => state.appVersion);
  const mode = usePlayerStore((state) => state.mode);
  const setMode = usePlayerStore((state) => state.setMode);

  const [url, setUrl] = useState(baseUrl);
  const [saving, setSaving] = useState(false);
  const [testing, setTesting] = useState(false);
  const [latency, setLatency] = useState<number | null>(null);
  const [key, setKey] = useState('');
  const [keyBusy, setKeyBusy] = useState(false);
  const [cache, setCache] = useState<CacheReport | null>(null);

  useEffect(() => {
    setUrl(baseUrl);
  }, [baseUrl]);

  useEffect(() => {
    if (authenticated) void refreshDevices();
  }, [authenticated, refreshDevices]);

  useEffect(() => {
    void refreshCache();
  }, []);

  const refreshCache = async () => {
    try {
      setCache(await invoke<CacheReport>('cache_report'));
    } catch {
      // 网关还没起来的时候读不到，忽略即可
    }
  };

  const toggleCache = async (enabled: boolean) => {
    await invoke('set_cache_enabled', { enabled }).catch(() => {});
    await refreshCache();
  };

  const changeCacheLimit = async (mb: number) => {
    await invoke('set_cache_limit', { mb }).catch(() => {});
    await refreshCache();
  };

  const clearCache = async () => {
    await invoke('clear_audio_cache').catch(() => {});
    await clearLyricsCache();
    toast('音频与歌词缓存已清空', 'success');
    await refreshCache();
  };

  const applyUrl = async () => {
    const trimmed = url.trim();
    if (!trimmed) {
      toast('先填服务器地址', 'error');
      return;
    }
    const candidate = /^https?:\/\//i.test(trimmed) ? trimmed : `http://${trimmed}`;
    try {
      const parsed = new URL(candidate);
      if (!parsed.hostname) throw new Error('missing host');
    } catch {
      toast('地址格式不对，示例：192.168.1.10:8000', 'error');
      return;
    }
    setSaving(true);
    const ok = await setBaseUrl(trimmed);
    setSaving(false);
    toast(ok ? '服务器地址已保存，连接正常' : '地址已保存，但连不上服务器', ok ? 'success' : 'error');
  };

  const testConnection = async () => {
    if (testing) return;
    setTesting(true);
    const started = performance.now();
    const ok = await checkServer();
    const cost = Math.round(performance.now() - started);
    setTesting(false);
    setLatency(ok ? cost : null);
    toast(ok ? `连接正常（${cost} ms）` : '连接失败，检查服务端是否启动', ok ? 'success' : 'error');
  };

  const submitKey = async () => {
    if (!key.trim() || keyBusy) return;
    setKeyBusy(true);
    const ok = await loginWithKey(key);
    setKeyBusy(false);
    if (ok) {
      setKey('');
      toast('登录成功', 'success');
      void refreshDevices();
    }
  };

  return (
    <div className="page">
      <div className="page-header">
        <div>
          <h1 className="page-title">设置</h1>
          <div className="page-sub">服务器、登录、播放与外观</div>
        </div>
      </div>

      <div className="settings-grid">
        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">
              <CloudRegular style={{ marginRight: 6, verticalAlign: -2 }} />
              服务器地址
            </div>
            <div className="settings-desc">
              所有请求（包括音频）都会经过本机网关转发到这台服务器。当前状态：
              <strong> {STATUS_TEXT[serverStatus] ?? '未知'}</strong>
              {latency !== null ? ` · 延迟 ${latency} ms` : ''}
            </div>
            <div className="inline-row" style={{ marginTop: 10 }}>
              <input
                className="text-input"
                style={{ flex: 1, minWidth: 200 }}
                value={url}
                placeholder="http://192.168.1.10:8000"
                spellCheck={false}
                onChange={(event) => setUrl(event.target.value)}
                onKeyDown={(event) => {
                  if (event.key === 'Enter') void applyUrl();
                }}
              />
              <button className="btn primary" onClick={() => void applyUrl()} disabled={saving}>
                {saving ? '保存中…' : '应用'}
              </button>
              <button className="btn" onClick={() => void testConnection()} disabled={testing}>
                {testing ? '测试中…' : '测试连接'}
              </button>
            </div>
          </div>
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">
              <PersonRegular style={{ marginRight: 6, verticalAlign: -2 }} />
              账户
            </div>
            {authenticated ? (
              <div className="settings-desc">
                {authEnabled ? (
                  <>
                    已登录为 <strong>{account?.username || account?.device_name || '未知账户'}</strong>
                    {account?.last_seen ? ` · 最近在线 ${dateTime(account.last_seen)}` : ''}
                  </>
                ) : (
                  <>服务器未启用鉴权，直接使用本地账户（local），不需要登录。</>
                )}
              </div>
            ) : (
              <div className="settings-desc">还没有登录。登录后才有列表、歌单和听歌统计。</div>
            )}
            {!authenticated ? (
              <div className="inline-row" style={{ marginTop: 10, flexWrap: 'wrap' }}>
                <input
                  className="text-input"
                  style={{ flex: 1, minWidth: 220 }}
                  type="password"
                  value={key}
                  placeholder="粘贴 API Key，或直接用设备码登录"
                  spellCheck={false}
                  onChange={(event) => setKey(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === 'Enter') void submitKey();
                  }}
                />
                <button className="btn" onClick={() => void submitKey()} disabled={keyBusy || !key.trim()}>
                  {keyBusy ? '登录中…' : '用 Key 登录'}
                </button>
                <button className="btn primary" onClick={openLogin}>
                  设备码登录
                </button>
              </div>
            ) : null}
          </div>
          {authenticated && authEnabled ? (
            <div className="settings-side">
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
            </div>
          ) : null}
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">
              <Speaker2Regular style={{ marginRight: 6, verticalAlign: -2 }} />
              播放模式
            </div>
            <div className="settings-desc">播放器底部的模式按钮会按同样顺序循环切换。</div>
            <div className="segmented" style={{ marginTop: 10 }}>
              {MODES.map((item) => (
                <button
                  key={item.value}
                  className={`segment ${mode === item.value ? 'active' : ''}`}
                  onClick={() => setMode(item.value)}
                >
                  {item.label}
                </button>
              ))}
            </div>
          </div>
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">
              <ArrowSyncRegular style={{ marginRight: 6, verticalAlign: -2 }} />
              音频缓存
            </div>
            <div className="settings-desc">
              边听边存：本机存一份（弱网 / 断网也能听），同时让服务端也存一份，换设备直接走服务端缓存。
              本机文件在安装目录下的 temp/audio。
              {cache ? ` 当前已缓存 ${cache.count} 首 · ${formatBytes(cache.bytes)}` : ''}
            </div>
            <div className="segmented" style={{ marginTop: 10 }}>
              <button
                className={`segment ${cache?.enabled ? 'active' : ''}`}
                onClick={() => void toggleCache(true)}
              >
                开启
              </button>
              <button
                className={cache && !cache.enabled ? 'segment active' : 'segment'}
                onClick={() => void toggleCache(false)}
              >
                关闭
              </button>
            </div>
            {cache?.enabled ? (
              <div className="segmented" style={{ marginTop: 8 }}>
                {CACHE_LIMITS.map((size) => (
                  <button
                    key={size}
                    className={`segment ${cache.limit_mb === size ? 'active' : ''}`}
                    onClick={() => void changeCacheLimit(size)}
                  >
                    {size} MB
                  </button>
                ))}
              </div>
            ) : null}
            <div className="inline-row" style={{ marginTop: 10, alignItems: 'center' }}>
              <button className="btn" onClick={() => void clearCache()} disabled={!cache || cache.count === 0}>
                清除缓存
              </button>
              <span className="settings-desc" style={{ margin: 0 }}>
                {cache?.path ?? ''}
              </span>
            </div>
          </div>
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">外观主题</div>
            <div className="settings-desc">跟随系统会随 Windows 的深色模式自动切换。</div>
            <div className="segmented" style={{ marginTop: 10 }}>
              {THEMES.map((item) => (
                <button
                  key={item.value}
                  className={`segment ${themeMode === item.value ? 'active' : ''}`}
                  onClick={() => setThemeMode(item.value)}
                >
                  {item.label}
                </button>
              ))}
            </div>
          </div>
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">窗口材质</div>
            <div className="settings-desc">
              当前使用亚克力质感层，Win10 / Win11 表现一致；原生 Mica 需要透明窗口，后续版本再提供。
            </div>
            <div className="segmented" style={{ marginTop: 10 }}>
              <button className="segment active" disabled>
                亚克力（默认）
              </button>
              <button className="segment" disabled title="后续版本提供">
                Mica
              </button>
            </div>
          </div>
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">已登录设备</div>
            <div className="settings-desc">吊销后，那台设备的 API Key 会立即失效。</div>
            {!authenticated ? (
              <div className="hint" style={{ marginTop: 10 }}>
                登录后才能查看设备列表。
              </div>
            ) : !authEnabled ? (
              <div className="hint" style={{ marginTop: 10 }}>
                服务器未启用鉴权，不存在设备配对记录。
              </div>
            ) : devices.length === 0 ? (
              <div className="hint" style={{ marginTop: 10 }}>
                还没有读取到设备，点右侧刷新试试。
              </div>
            ) : (
              <div className="device-list" style={{ marginTop: 10 }}>
                {devices.map((device) => (
                  <div className="device-row" key={device.id}>
                    <span className={`device-dot ${device.current ? 'current' : ''}`} />
                    <span style={{ minWidth: 0 }}>
                      <div style={{ fontWeight: 500 }}>
                        {device.name || device.id}
                        {device.current ? <span className="badge" style={{ marginLeft: 6 }}>本机</span> : null}
                      </div>
                      <div className="hint">
                        {device.username ? `${device.username} · ` : ''}
                        最近在线 {dateTime(device.last_seen)}
                      </div>
                    </span>
                    <span style={{ marginLeft: 'auto' }} />
                    {!device.current ? (
                      <button
                        className="btn small danger"
                        onClick={() => {
                          if (!window.confirm(`吊销设备「${device.name || device.id}」？`)) return;
                          void revokeDevice(device.id);
                        }}
                      >
                        <DeleteRegular /> 吊销
                      </button>
                    ) : null}
                  </div>
                ))}
              </div>
            )}
          </div>
          {authenticated && authEnabled ? (
            <div className="settings-side">
              <button className="btn small" onClick={() => void refreshDevices()}>
                <ArrowSyncRegular /> 刷新
              </button>
            </div>
          ) : null}
        </section>

        <section className="settings-row">
          <div className="settings-main">
            <div className="settings-label">关于</div>
            <div className="about-list" style={{ marginTop: 10 }}>
              <div className="kv">
                <div className="kv__k">客户端版本</div>
                <div className="kv__v">{appVersion || '0.1.0'}</div>
              </div>
              <div className="kv">
                <div className="kv__k">系统</div>
                <div className="kv__v">{osVersion || 'Windows'}</div>
              </div>
              <div className="kv">
                <div className="kv__k">服务器</div>
                <div className="kv__v mono">{baseUrl || '未配置'}</div>
              </div>
            </div>
            <div className="hint" style={{ marginTop: 10 }}>
              Tonicuisc Windows 客户端基于 Tauri 2 构建，音频与接口都走本机网关，API Key 存放在 Windows
              凭据管理器。
            </div>
          </div>
        </section>
      </div>
    </div>
  );
}
