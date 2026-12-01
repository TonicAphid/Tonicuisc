import { invoke } from '@tauri-apps/api/core';

export interface GatewayInfo {
  port: number;
  token: string;
}

let info: GatewayInfo | null = null;

/// 本地网关由 Rust 在启动时拉起：127.0.0.1 随机端口 + 随机 token。
/// 前端所有 HTTP（包括音频）都从这里走，天然绕过 CORS，也不用在 JS 里长期持有 API Key。
export async function initGateway(): Promise<GatewayInfo> {
  if (!info) {
    info = await invoke<GatewayInfo>('gateway_info');
  }
  return info;
}

export function gatewayBase(): string {
  if (!info) {
    throw new Error('网关尚未初始化');
  }
  return `http://127.0.0.1:${info.port}/s/${info.token}`;
}

export function audioUrl(songId: string): string {
  return `${gatewayBase()}/audio/${encodeURIComponent(songId)}`;
}
