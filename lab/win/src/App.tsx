import { useEffect } from 'react';
import { invoke } from '@tauri-apps/api/core';
import { FluentProvider, webDarkTheme, webLightTheme } from '@fluentui/react-components';
import { MusicNote2Regular } from '@fluentui/react-icons';
import { HashRouter, Navigate, Route, Routes } from 'react-router-dom';
import AppShell from './components/AppShell';
import FirstRun from './components/FirstRun';
import LoginDialog from './components/LoginDialog';
import ToastHost from './components/ToastHost';
import { initGateway } from './lib/gateway';
import DiscoverPage from './pages/DiscoverPage';
import LibraryKindPage from './pages/LibraryKindPage';
import LibraryPage from './pages/LibraryPage';
import PlaylistPage from './pages/PlaylistPage';
import ProfilePage from './pages/ProfilePage';
import SearchPage from './pages/SearchPage';
import SettingsPage from './pages/SettingsPage';
import { useLibraryStore } from './stores/library';
import { initPlayer } from './stores/player';
import { useSessionStore } from './stores/session';
import { toast } from './stores/toast';

export default function App() {
  const ready = useSessionStore((state) => state.ready);
  const baseUrl = useSessionStore((state) => state.baseUrl);
  const authenticated = useSessionStore((state) => state.authenticated);
  const resolvedTheme = useSessionStore((state) => state.resolvedTheme);
  const boot = useSessionStore((state) => state.boot);
  const syncSystemTheme = useSessionStore((state) => state.syncSystemTheme);

  useEffect(() => {
    let cancelled = false;
    const start = async () => {
      try {
        await initGateway();
      } catch (error) {
        toast(`本地网关初始化失败：${(error as Error).message}`, 'error');
        useSessionStore.setState({ ready: true });
        return;
      }
      if (cancelled) return;
      initPlayer();
      await boot();
    };
    void start();
    return () => {
      cancelled = true;
    };
  }, [boot]);

  // 启动时应用上次选择的外观
  useEffect(() => {
    const session = useSessionStore.getState();
    session.setThemeMode(session.themeMode);
  }, []);

  useEffect(() => {
    document.documentElement.dataset.theme = resolvedTheme;
    invoke('apply_window_theme', { dark: resolvedTheme === 'dark' }).catch(() => {});
  }, [resolvedTheme]);

  useEffect(() => {
    const media = window.matchMedia('(prefers-color-scheme: dark)');
    const handler = () => syncSystemTheme();
    media.addEventListener('change', handler);
    return () => media.removeEventListener('change', handler);
  }, [syncSystemTheme]);

  useEffect(() => {
    if (authenticated) void useLibraryStore.getState().refreshSummary();
    else useLibraryStore.getState().reset();
  }, [authenticated]);

  if (!ready) {
    return (
      <div className="boot-screen">
        <div className="boot-logo">
          <MusicNote2Regular />
        </div>
        <div>正在启动 Tonicuisc…</div>
        <div className="boot-spinner" />
      </div>
    );
  }

  return (
    <FluentProvider
      theme={resolvedTheme === 'dark' ? webDarkTheme : webLightTheme}
      style={{ height: '100%', background: 'transparent' }}
    >
      {baseUrl ? (
        <HashRouter>
          <Routes>
            <Route element={<AppShell />}>
              <Route index element={<Navigate to="/discover" replace />} />
              <Route path="/discover" element={<DiscoverPage />} />
              <Route path="/search" element={<SearchPage />} />
              <Route path="/library" element={<LibraryPage />} />
              <Route path="/library/:kind" element={<LibraryKindPage />} />
              <Route path="/playlists/:id" element={<PlaylistPage />} />
              <Route path="/profile" element={<ProfilePage />} />
              <Route path="/settings" element={<SettingsPage />} />
              <Route path="*" element={<Navigate to="/discover" replace />} />
            </Route>
          </Routes>
        </HashRouter>
      ) : (
        <FirstRun />
      )}
      <LoginDialog />
      <ToastHost />
    </FluentProvider>
  );
}
