import { useState } from 'react';
import { MusicNote2Regular } from '@fluentui/react-icons';
import { useSessionStore } from '../stores/session';
import { toast } from '../stores/toast';

/// 首次启动：必须先配置服务器地址，否则所有接口都没有落脚点。
export default function FirstRun() {
  const setBaseUrl = useSessionStore((state) => state.setBaseUrl);
  const openLogin = useSessionStore((state) => state.openLogin);
  const [value, setValue] = useState('');
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');

  const submit = async () => {
    if (!value.trim() || busy) return;
    setBusy(true);
    setMessage('');
    const ok = await setBaseUrl(value);
    setBusy(false);
    if (ok) {
      toast('服务器已连接，请登录', 'success');
      openLogin();
    } else {
      setMessage('连不上这台服务器。确认地址没错（带端口）、服务端已经启动。');
    }
  };

  return (
    <div className="first-run">
      <div className="first-run__card">
        <div className="first-run__logo">
          <MusicNote2Regular />
        </div>
        <h1 className="first-run__title">配置 Tonicuisc 服务器</h1>
        <p className="first-run__hint">
          客户端本身不存音乐，只连接你自建的 Tonicuisc 服务端。填上它的地址，例如
          <span className="mono"> http://192.168.1.10:8000</span>。
        </p>
        <div className="field">
          <label htmlFor="first-run-url">服务器地址</label>
          <div className="first-run__row">
            <input
              id="first-run-url"
              className="text-input"
              placeholder="192.168.1.10:8000"
              value={value}
              autoFocus
              spellCheck={false}
              onChange={(event) => setValue(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === 'Enter') void submit();
              }}
            />
            <button className="btn primary" onClick={() => void submit()} disabled={busy || !value.trim()}>
              {busy ? '连接中…' : '连接'}
            </button>
          </div>
        </div>
        {message ? <div className="warn-note">{message}</div> : null}
        <p className="hint" style={{ margin: 0 }}>
          地址保存在本机配置目录，之后可以在“设置”里修改；API Key 会存进 Windows 凭据管理器。
        </p>
      </div>
    </div>
  );
}
