use std::path::PathBuf;
use std::sync::Arc;

use tauri::{AppHandle, Manager, State, WebviewWindow};

use crate::{cache, config, AppState, GatewayInfo};

#[tauri::command]
pub fn gateway_info(state: State<'_, GatewayInfo>) -> GatewayInfo {
    state.inner().clone()
}

#[derive(serde::Serialize)]
pub struct BootState {
    base_url: String,
    has_key: bool,
    platform: String,
    os_version: String,
    app_version: String,
    device_name: String,
}

#[tauri::command]
pub async fn boot_state(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
) -> Result<BootState, String> {
    let (base_url, has_key) = {
        let config = state.config.read().await;
        (config.base_url.clone(), !config.api_key.is_empty())
    };
    Ok(BootState {
        base_url,
        has_key,
        platform: "Windows".to_string(),
        os_version: format!("Windows · {}", std::env::consts::ARCH),
        app_version: app.package_info().version.to_string(),
        device_name: std::env::var("COMPUTERNAME").unwrap_or_else(|_| "Windows".to_string()),
    })
}

fn settings_path(app: &AppHandle) -> Result<PathBuf, String> {
    app.path()
        .app_config_dir()
        .map(|dir| dir.join("settings.json"))
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub async fn set_base_url(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    url: String,
) -> Result<(), String> {
    let parsed = reqwest::Url::parse(&url).map_err(|_| "地址格式不对".to_string())?;
    if parsed.scheme() != "http" && parsed.scheme() != "https" {
        return Err("只支持 http / https 地址".to_string());
    }
    if parsed.host_str().unwrap_or_default().is_empty() {
        return Err("地址缺少主机名".to_string());
    }
    let normalized = url.trim().trim_end_matches('/').to_string();
    config::save_base_url(&settings_path(&app)?, &normalized)?;
    state.config.write().await.base_url = normalized;
    // 换了服务器，旧服务器解析出的直链一律作废
    if let Ok(mut cache) = state.direct_cache.lock() {
        cache.clear();
    }
    Ok(())
}

#[tauri::command]
pub async fn save_api_key(
    state: State<'_, Arc<AppState>>,
    key: String,
) -> Result<(), String> {
    let trimmed = key.trim().to_string();
    if trimmed.is_empty() {
        return Err("API Key 不能为空".to_string());
    }
    config::save_api_key(&trimmed)?;
    state.config.write().await.api_key = trimmed;
    if let Ok(mut cache) = state.direct_cache.lock() {
        cache.clear();
    }
    Ok(())
}

#[tauri::command]
pub async fn clear_api_key(state: State<'_, Arc<AppState>>) -> Result<(), String> {
    // 凭据不存在时要当作成功，否则退出登录会失败
    let _ = config::delete_api_key();
    state.config.write().await.api_key.clear();
    if let Ok(mut cache) = state.direct_cache.lock() {
        cache.clear();
    }
    Ok(())
}

#[tauri::command]
pub fn open_url(app: AppHandle, url: String) -> Result<(), String> {
    use tauri_plugin_opener::OpenerExt;
    app.opener()
        .open_url(url, None::<&str>)
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn apply_window_theme(window: WebviewWindow, dark: bool) -> Result<(), String> {
    let theme = if dark {
        tauri::Theme::Dark
    } else {
        tauri::Theme::Light
    };
    window.set_theme(Some(theme)).map_err(|error| error.to_string())
}

// ------------------------------------------------------------------ 音频缓存

#[derive(serde::Serialize)]
pub struct CacheReport {
    count: usize,
    bytes: u64,
    path: String,
    enabled: bool,
    limit_mb: u64,
}

#[tauri::command]
pub async fn cache_report(state: State<'_, Arc<AppState>>) -> Result<CacheReport, String> {
    let (enabled, limit_mb) = {
        let config = state.config.read().await;
        (config.cache_enabled, config.cache_limit_mb)
    };
    let (count, bytes) = cache::stats();
    Ok(CacheReport {
        count,
        bytes,
        path: cache::root().display().to_string(),
        enabled,
        limit_mb,
    })
}

#[tauri::command]
pub async fn set_cache_enabled(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    enabled: bool,
) -> Result<(), String> {
    let limit_mb = {
        let config = state.config.read().await;
        config.cache_limit_mb
    };
    config::save_cache(&settings_path(&app)?, enabled, limit_mb)?;
    state.config.write().await.cache_enabled = enabled;
    Ok(())
}

#[tauri::command]
pub async fn set_cache_limit(
    app: AppHandle,
    state: State<'_, Arc<AppState>>,
    mb: u64,
) -> Result<(), String> {
    let limit = mb.max(1);
    let enabled = {
        let config = state.config.read().await;
        config.cache_enabled
    };
    config::save_cache(&settings_path(&app)?, enabled, limit)?;
    state.config.write().await.cache_limit_mb = limit;
    // 上限调小了立刻清一轮
    let _ = tokio::task::spawn_blocking(move || cache::prune(limit)).await;
    Ok(())
}

#[tauri::command]
pub async fn clear_audio_cache() -> Result<(), String> {
    match tokio::task::spawn_blocking(cache::clear).await {
        Ok(result) => result,
        Err(error) => Err(error.to_string()),
    }
}

// ------------------------------------------------------------------ 歌词缓存

#[tauri::command]
pub async fn load_cached_lyric(id: String) -> Option<String> {
    tokio::task::spawn_blocking(move || cache::load_lyric(&id))
        .await
        .ok()
        .flatten()
}

#[tauri::command]
pub async fn save_cached_lyric(id: String, json: String) -> Result<(), String> {
    match tokio::task::spawn_blocking(move || cache::save_lyric(&id, &json)).await {
        Ok(result) => result,
        Err(error) => Err(error.to_string()),
    }
}

#[tauri::command]
pub async fn clear_lyrics_cache() -> Result<(), String> {
    match tokio::task::spawn_blocking(cache::clear_lyrics).await {
        Ok(result) => result,
        Err(error) => Err(error.to_string()),
    }
}
