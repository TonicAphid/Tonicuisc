import { getCurrentWindow } from '@tauri-apps/api/window';

/// 自绘窗口按钮。标题栏 `decorations: false` 后由这里接管最小化/最大化/关闭。
export default function WindowControls() {
  const win = getCurrentWindow();

  return (
    <div className="win-controls">
      <button className="win-control" onClick={() => void win.minimize()} title="最小化" aria-label="最小化">
        <span className="win-glyph win-glyph--min" />
      </button>
      <button className="win-control" onClick={() => void win.toggleMaximize()} title="最大化" aria-label="最大化">
        <span className="win-glyph win-glyph--max" />
      </button>
      <button
        className="win-control win-control--close"
        onClick={() => void win.close()}
        title="关闭"
        aria-label="关闭"
      >
        <span className="win-glyph win-glyph--close" />
      </button>
    </div>
  );
}
