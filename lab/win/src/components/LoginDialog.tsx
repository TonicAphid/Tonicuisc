import { useEffect, useState } from 'react';
import { invoke } from '@tauri-apps/api/core';
import { CopyRegular, DismissRegular, OpenRegular } from '@fluentui/react-icons';
import { ApiError } from '../lib/api';
import { fetchDeviceStatus, generatePollSecret, generateUserCode, startDeviceLogin } from '../lib/auth';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';

type Tab = 'device' | 'key';
type DevicePhase = 'starting' | 'waiting' | 'approved' | 'failed' | 'expired';

export default function LoginDialog() {
  const open = useSessionStore((state) => state.loginOpen);
  const authenticated = useSessionStore((state) => state.authenticated);
  const baseUrl = useSessionStore((state) => state.baseUrl);
  const closeLogin = useSessionStore((state) => state.closeLogin);
  const loginWithKey = useSessionStore((state) => state.loginWithKey);

  const [tab, setTab] = useState<Tab>('device');
  const [code, setCode] = useState('');
  const [phase, setPhase] = useState<DevicePhase>('starting');
  const [message, setMessage] = useState('');
  const [restartKey, setRestartKey] = useState(0);
  const [key, setKey] = useState('');
  const [busy, setBusy] = useState(false);

  // 关掉弹窗时把所有临时状态清干净，下次打开是全新的设备码
  useEffect(() => {
    if (open) return;
    setTab('device');
    setCode('');
    setPhase('starting');
    setMessage('');
    setKey('');
    setBusy(false);
  }, [open]);

  // Esc 关闭
  useEffect(() => {
    if (!open) return;
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === 'Escape') closeLogin();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [open, closeLogin]);

  // 设备码：生成 → 打开浏览器 → 每 2 秒轮询；关弹窗 / 切 Tab 自动停
  useEffect(() => {
    if (!open || authenticated || tab !== 'device') return;

    let cancelled = false;
    let timer: number | undefined;
    const userCode = generateUserCode();
    const pollSecret = generatePollSecret();

    const stop = () => {
      if (timer !== undefined) {
        window.clearInterval(timer);
        timer = undefined;
      }
    };

    const poll = async () => {
      try {
        const result = await fetchDeviceStatus(userCode, pollSecret);
        if (cancelled) return;
        if (result.status === 'approved' && result.api_key) {
          stop();
          setPhase('approved');
          try {
            await invoke('save_api_key', { key: result.api_key });
          } catch (error) {
            setPhase('failed');
            setMessage(`凭据保存失败：${(error as Error).message}`);
            return;
          }
          const ok = await useSessionStore.getState().afterDeviceLogin();
          if (ok) toast('登录成功', 'success');
          else {
            setPhase('failed');
            setMessage('登录成功，但读取账户信息失败，请重试');
          }
          return;
        }
        if (result.status === 'denied') {
          stop();
          setPhase('failed');
          setMessage('这次登录请求被拒绝了');
        } else if (result.status === 'expired') {
          stop();
          setPhase('expired');
          setMessage('设备码已过期，重新生成一个');
        } else if (result.status === 'claimed') {
          stop();
          setPhase('failed');
          setMessage('设备码已经被使用，重新生成一个');
        }
      } catch (error) {
        if (cancelled) return;
        // 网络抖动继续轮询；明确的 4xx 才终止
        if (error instanceof ApiError && error.status >= 400 && error.status < 500) {
          stop();
          setPhase('failed');
          setMessage(error.detail);
        }
      }
    };

    const start = async () => {
      setCode(userCode);
      setPhase('starting');
      setMessage('');
      const session = useSessionStore.getState();
      try {
        const result = await startDeviceLogin(
          userCode,
          pollSecret,
          session.deviceName,
          session.account?.device_id ?? undefined,
        );
        if (cancelled) return;
        setCode(result.user_code);
        setPhase('waiting');
        invoke('open_url', {
          url: `${baseUrl}/login?code=${encodeURIComponent(result.user_code)}`,
        }).catch(() => {
          // 打开浏览器失败不阻塞：下面还有“在浏览器中打开”按钮和可复制的设备码
        });
        timer = window.setInterval(() => {
          void poll();
        }, 2000);
      } catch (error) {
        if (cancelled) return;
        setPhase('failed');
        setMessage(error instanceof ApiError ? error.detail : (error as Error).message);
      }
    };

    void start();
    return () => {
      cancelled = true;
      stop();
    };
  }, [open, authenticated, tab, baseUrl, restartKey]);

  if (!open || authenticated) return null;

  const openInBrowser = () => {
    if (!code) return;
    invoke('open_url', { url: `${baseUrl}/login?code=${encodeURIComponent(code)}` }).catch((error) => {
      toast(`打开浏览器失败：${(error as Error).message}`, 'error');
    });
  };

  const copyCode = () => {
    if (!code) return;
    navigator.clipboard
      .writeText(code)
      .then(() => toast('设备码已复制', 'success'))
      .catch(() => toast('复制失败，请手动选中复制', 'error'));
  };

  const submitKey = async () => {
    if (!key.trim() || busy) return;
    setBusy(true);
    const ok = await loginWithKey(key);
    setBusy(false);
    if (ok) toast('登录成功', 'success');
  };

  return (
    <div
      className="overlay"
      onMouseDown={(event) => {
        if (event.target === event.currentTarget) closeLogin();
      }}
    >
      <div className="dialog" role="dialog" aria-modal="true" aria-label="登录 Tonicuisc">
        <div className="dialog-head">
          <h2 className="dialog-title">登录 Tonicuisc</h2>
          <button className="icon-button" onClick={closeLogin} aria-label="关闭">
            <DismissRegular />
          </button>
        </div>
        <div className="dialog-body">
          <div className="tabs">
            <button className={`tab ${tab === 'device' ? 'active' : ''}`} onClick={() => setTab('device')}>
              设备码登录
            </button>
            <button className={`tab ${tab === 'key' ? 'active' : ''}`} onClick={() => setTab('key')}>
              使用 API Key
            </button>
          </div>

          {tab === 'device' ? (
            <>
              <div className="login-code">
                <span className="hint">在浏览器里核对下面的设备码</span>
                <span className="login-code__value">{code || '生成中…'}</span>
                <div className="inline-row">
                  <button className="btn small primary" onClick={openInBrowser} disabled={!code}>
                    <OpenRegular /> 在浏览器中打开
                  </button>
                  <button className="btn small" onClick={copyCode} disabled={!code}>
                    <CopyRegular /> 复制
                  </button>
                </div>
              </div>
              <ol className="login-steps">
                <li>浏览器会打开服务器登录页，确认设备码一致。</li>
                <li>用你的账户批准这次登录。</li>
                <li>回到这里，登录状态会自动完成。</li>
              </ol>
              <div className="hint">
                {phase === 'starting' ? '正在创建登录请求…' : null}
                {phase === 'waiting' ? '等待浏览器确认，每 2 秒自动检查一次…' : null}
                {phase === 'approved' ? '已批准，正在读取账户…' : null}
                {message ? <div className="warn-note" style={{ marginTop: 8 }}>{message}</div> : null}
              </div>
              {phase === 'failed' || phase === 'expired' ? (
                <button className="btn" onClick={() => setRestartKey((value) => value + 1)}>
                  重新生成设备码
                </button>
              ) : null}
            </>
          ) : (
            <div className="key-form">
              <div className="field">
                <label htmlFor="login-key">API Key</label>
                <input
                  id="login-key"
                  className="text-input"
                  type="password"
                  placeholder="粘贴服务端给你的 API Key"
                  value={key}
                  spellCheck={false}
                  onChange={(event) => setKey(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === 'Enter') void submitKey();
                  }}
                />
              </div>
              <p className="hint" style={{ margin: 0 }}>
                适合没有浏览器可用、或者服务端已直接给你 Key 的情况。Key 会存进 Windows 凭据管理器。
              </p>
              <div className="row">
                <button className="btn primary" onClick={() => void submitKey()} disabled={busy || !key.trim()}>
                  {busy ? '登录中…' : '登录'}
                </button>
              </div>
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
