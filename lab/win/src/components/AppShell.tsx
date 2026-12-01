import { useEffect, useRef, useState } from 'react';
import type { FormEvent, MouseEvent as ReactMouseEvent } from 'react';
import { ArrowLeftRegular, DismissRegular, SearchRegular } from '@fluentui/react-icons';
import { getCurrentWindow } from '@tauri-apps/api/window';
import { Outlet, useLocation, useNavigate } from 'react-router-dom';
import { usePlayerStore } from '../stores/player';
import { useSessionStore } from '../stores/session';
import NowPlayingPane from './NowPlayingPane';
import PlayerBar from './PlayerBar';
import Sidebar from './Sidebar';
import WindowControls from './WindowControls';

export default function AppShell() {
  const location = useLocation();
  const navigate = useNavigate();
  const paneOpen = usePlayerStore((state) => state.paneOpen);
  const pathname = location.pathname;
  const canGoBack = /^\/(library|playlists)\/.+/.test(pathname) || pathname === '/settings';

  const [term, setTerm] = useState('');
  const searchRef = useRef<HTMLInputElement>(null);

  // 标题栏搜索框与 /search?q= 保持同步
  useEffect(() => {
    if (!location.pathname.startsWith('/search')) return;
    const query = new URLSearchParams(location.search).get('q') ?? '';
    setTerm((previous) => (previous === query ? previous : query));
  }, [location.pathname, location.search]);

  useEffect(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      const element = event.target as HTMLElement | null;
      const typing = !!element?.closest('input, textarea, select, [contenteditable="true"]');
      const onButton = !!element?.closest('button');

      if (event.key === ' ' && !typing && !onButton) {
        event.preventDefault();
        usePlayerStore.getState().toggle();
        return;
      }

      if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === 'f') {
        event.preventDefault();
        searchRef.current?.focus();
        searchRef.current?.select();
        return;
      }

      if (!typing && (event.ctrlKey || event.metaKey) && event.key === 'ArrowLeft') {
        event.preventDefault();
        usePlayerStore.getState().prev();
        return;
      }

      if (!typing && (event.ctrlKey || event.metaKey) && event.key === 'ArrowRight') {
        event.preventDefault();
        usePlayerStore.getState().next();
        return;
      }

      if (event.key === 'Escape') {
        const session = useSessionStore.getState();
        if (session.loginOpen) {
          session.closeLogin();
          return;
        }
        if (usePlayerStore.getState().paneOpen) {
          usePlayerStore.getState().togglePane();
        }
      }
    };

    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, []);

  const submitSearch = (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const query = term.trim();
    if (!query) return;
    navigate(`/search?q=${encodeURIComponent(query)}`);
  };

  // 双击空白处最大化；按钮/输入框上的双击不触发
  const onTitlebarDoubleClick = (event: ReactMouseEvent<HTMLElement>) => {
    const target = event.target as HTMLElement;
    if (target.closest('button, input, form, a')) return;
    void getCurrentWindow().toggleMaximize();
  };

  return (
    <div className="app-shell" data-pane={paneOpen ? 'true' : 'false'}>
      <Sidebar />

      <div className="workspace">
        <header className="titlebar" data-tauri-drag-region onDoubleClick={onTitlebarDoubleClick}>
          {canGoBack ? (
            <button className="icon-button" onClick={() => navigate(-1)} title="返回">
              <ArrowLeftRegular />
            </button>
          ) : null}

          <form className="titlebar__search" onSubmit={submitSearch} role="search">
            <SearchRegular style={{ color: 'var(--text-3)', fontSize: 15 }} />
            <input
              ref={searchRef}
              value={term}
              placeholder="搜索歌曲、歌手或专辑（Ctrl+F）"
              spellCheck={false}
              aria-label="搜索"
              onChange={(event) => setTerm(event.target.value)}
            />
            {term ? (
              <button
                type="button"
                className="icon-button"
                style={{ width: 22, height: 22, fontSize: 12 }}
                onClick={() => {
                  setTerm('');
                  searchRef.current?.focus();
                }}
                aria-label="清空搜索"
              >
                <DismissRegular />
              </button>
            ) : null}
          </form>

          <div className="titlebar__spacer" />
          <WindowControls />
        </header>

        <main className="content">
          <Outlet />
        </main>
      </div>

      <NowPlayingPane />
      <PlayerBar />
    </div>
  );
}
