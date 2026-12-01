import { invoke } from '@tauri-apps/api/core';
import { create } from 'zustand';
import { ApiError, api, setUnauthorizedHandler } from '../lib/api';
import type { Account, BootState, DeviceInfo } from '../types';
import { toast } from './toast';

export type ThemeMode = 'system' | 'light' | 'dark';
export type ServerStatus = 'unknown' | 'checking' | 'online' | 'offline';

interface SessionState {
  ready: boolean;
  baseUrl: string;
  authenticated: boolean;
  authEnabled: boolean;
  account: Account | null;
  devices: DeviceInfo[];
  serverStatus: ServerStatus;
  serverError: string | null;
  themeMode: ThemeMode;
  resolvedTheme: 'light' | 'dark';
  loginOpen: boolean;
  osVersion: string;
  appVersion: string;
  deviceName: string;

  boot: () => Promise<void>;
  openLogin: () => void;
  closeLogin: () => void;
  setThemeMode: (mode: ThemeMode) => void;
  syncSystemTheme: () => void;
  checkServer: () => Promise<boolean>;
  setBaseUrl: (url: string) => Promise<boolean>;
  loginWithKey: (key: string) => Promise<boolean>;
  afterDeviceLogin: () => Promise<boolean>;
  refreshMe: () => Promise<Account | null>;
  refreshDevices: () => Promise<void>;
  revokeDevice: (id: string) => Promise<void>;
  signOut: () => Promise<void>;
  markSignedOut: () => void;
}

function readThemeMode(): ThemeMode {
  const saved = localStorage.getItem('tonicuisc.theme');
  return saved === 'light' || saved === 'dark' || saved === 'system' ? saved : 'system';
}

function systemTheme(): 'light' | 'dark' {
  return window.matchMedia?.('(prefers-color-scheme: dark)').matches ? 'dark' : 'light';
}

const initialThemeMode = readThemeMode();

function normalizeBaseUrl(input: string): string | null {
  let value = input.trim();
  if (!value) return null;
  if (!/^https?:\/\//i.test(value)) {
    value = `http://${value}`;
  }
  try {
    const url = new URL(value);
    if (!url.hostname) return null;
    return `${url.protocol}//${url.host}${url.pathname.replace(/\/+$/, '')}`;
  } catch {
    return null;
  }
}

export const useSessionStore = create<SessionState>((set, get) => ({
  ready: false,
  baseUrl: '',
  authenticated: false,
  authEnabled: true,
  account: null,
  devices: [],
  serverStatus: 'unknown',
  serverError: null,
  themeMode: initialThemeMode,
  resolvedTheme: initialThemeMode === 'system' ? systemTheme() : initialThemeMode,
  loginOpen: false,
  osVersion: '',
  appVersion: '',
  deviceName: 'Windows',

  async boot() {
    try {
      const info = await invoke<BootState>('boot_state');
      set({
        baseUrl: info.base_url,
        osVersion: info.os_version,
        appVersion: info.app_version,
        deviceName: info.device_name || 'Windows',
      });

      if (info.base_url) {
        const online = await get().checkServer();
        if (online && get().authEnabled) {
          if (info.has_key) await get().refreshMe();
          else set({ loginOpen: true });
        }
      }
    } catch (error) {
      toast(`启动失败：${(error as Error).message}`, 'error');
    } finally {
      set({ ready: true });
    }
  },

  openLogin() {
    set({ loginOpen: true });
  },
  closeLogin() {
    set({ loginOpen: false });
  },

  setThemeMode(mode) {
    localStorage.setItem('tonicuisc.theme', mode);
    const resolved = mode === 'system' ? systemTheme() : mode;
    set({ themeMode: mode, resolvedTheme: resolved });
    invoke('apply_window_theme', { dark: resolved === 'dark' }).catch(() => {});
  },

  syncSystemTheme() {
    if (get().themeMode !== 'system') return;
    set({ resolvedTheme: systemTheme() });
  },

  async checkServer() {
    if (!get().baseUrl) {
      set({ serverStatus: 'unknown', serverError: null });
      return false;
    }
    set({ serverStatus: 'checking', serverError: null });
    try {
      const health = await api.get<{ status?: string; auth?: string }>('/health', { timeoutMs: 8000 });
      const authEnabled = health?.auth !== 'disabled';
      set({ serverStatus: 'online', authEnabled });
      if (!authEnabled) {
        // 服务端关掉了鉴权：所有数据归到 local 账户，不需要登录
        set({
          authenticated: true,
          account: {
            device_id: 'local',
            device_name: '本机',
            username: '本地账户',
            user_id: 'local',
            created_at: null,
            last_seen: null,
          },
        });
      }
      return true;
    } catch (error) {
      const message = error instanceof ApiError ? error.detail : (error as Error).message;
      set({ serverStatus: 'offline', serverError: message });
      return false;
    }
  },

  async setBaseUrl(input) {
    const normalized = normalizeBaseUrl(input);
    if (!normalized) {
      toast('地址格式不对，示例：192.168.1.10:8000', 'error');
      return false;
    }
    try {
      await invoke('set_base_url', { url: normalized });
      set({ baseUrl: normalized, serverStatus: 'checking', serverError: null });
      const online = await get().checkServer();
      if (online && get().authenticated) {
        await get().refreshMe();
      }
      return online;
    } catch (error) {
      toast(`保存地址失败：${(error as Error).message}`, 'error');
      return false;
    }
  },

  async loginWithKey(key) {
    const trimmed = key.trim();
    if (!trimmed) return false;
    try {
      await invoke('save_api_key', { key: trimmed });
      const account = await api.get<Account>('/api/me');
      set({ authenticated: true, account, loginOpen: false });
      return true;
    } catch (error) {
      invoke('clear_api_key').catch(() => {});
      const message = error instanceof ApiError ? error.detail : (error as Error).message;
      toast(`登录失败：${message}`, 'error');
      return false;
    }
  },

  async afterDeviceLogin() {
    try {
      const account = await api.get<Account>('/api/me');
      set({ authenticated: true, account, loginOpen: false, serverStatus: 'online' });
      return true;
    } catch (error) {
      const message = error instanceof ApiError ? error.detail : (error as Error).message;
      toast(`登录状态校验失败：${message}`, 'error');
      return false;
    }
  },

  async refreshMe() {
    if (!get().baseUrl) return null;
    try {
      const account = await api.get<Account>('/api/me');
      set({ authenticated: true, account });
      return account;
    } catch (error) {
      if (error instanceof ApiError && error.status === 401) {
        get().markSignedOut();
      }
      return null;
    }
  },

  async refreshDevices() {
    if (!get().authenticated) return;
    try {
      const result = await api.get<{ items: DeviceInfo[] }>('/api/devices');
      set({ devices: result.items ?? [] });
    } catch (error) {
      toast(`设备列表加载失败：${(error as Error).message}`, 'error');
    }
  },

  async revokeDevice(id) {
    try {
      await api.delete(`/api/devices/${encodeURIComponent(id)}`);
      set({ devices: get().devices.filter((device) => device.id !== id) });
      toast('设备已吊销', 'success');
    } catch (error) {
      toast(`吊销失败：${(error as Error).message}`, 'error');
    }
  },

  async signOut() {
    if (!get().authEnabled) {
      toast('当前服务器未启用鉴权，不需要退出登录');
      return;
    }
    try {
      await invoke('clear_api_key');
    } catch {
      // 凭据管理器不可用时也允许退出，至少清掉内存里的 key
    }
    set({ authenticated: false, account: null, devices: [] });
  },

  markSignedOut() {
    if (!get().authEnabled) return;
    invoke('clear_api_key').catch(() => {});
    set({ authenticated: false, account: null, devices: [] });
  },
}));

setUnauthorizedHandler(() => {
  useSessionStore.getState().markSignedOut();
});
