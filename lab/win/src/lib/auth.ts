import { api } from './api';

const ALPHABET = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';

function randomBytes(length: number): Uint8Array {
  const bytes = new Uint8Array(length);
  crypto.getRandomValues(bytes);
  return bytes;
}

/// 设备码：8 位字母数字，中间加一横，例如 `A1B1-C1D1`。
export function generateUserCode(): string {
  const bytes = randomBytes(8);
  let code = '';
  for (const byte of bytes) {
    code += ALPHABET[byte % ALPHABET.length];
  }
  return `${code.slice(0, 4)}-${code.slice(4)}`;
}

export function generatePollSecret(): string {
  return Array.from(randomBytes(24))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('');
}

export interface DeviceStartResult {
  user_code: string;
  expires_in: number;
  login_path: string;
}

export function startDeviceLogin(userCode: string, pollSecret: string, name: string, deviceId?: string) {
  return api.post<DeviceStartResult>('/api/device/start', {
    user_code: userCode,
    poll_secret: pollSecret,
    name,
    device_id: deviceId ?? '',
  });
}

export type DeviceStatus = 'pending' | 'approved' | 'denied' | 'expired' | 'claimed';

export interface DeviceStatusResult {
  status: DeviceStatus;
  api_key?: string;
}

export function fetchDeviceStatus(userCode: string, pollSecret: string) {
  return api.post<DeviceStatusResult>('/api/device/status', {
    user_code: userCode,
    poll_secret: pollSecret,
  });
}
