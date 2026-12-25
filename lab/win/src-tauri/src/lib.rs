mod cache;
mod commands;
mod config;
mod gateway;

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use tauri::Manager;
use tokio::sync::RwLock;

/// 网关解析出来的 CDN 直链缓存项：直链本身带过期时间，只记 5 分钟。
pub struct CachedDirect {
    pub at: Instant,
    pub info: gateway::DirectInfo,
}

/// 进程内共享状态：服务器配置（可热更新）+ 复用的 HTTP 客户端 + 直链缓存。
pub struct AppState {
    pub config: RwLock<config::ServerConfig>,
    pub http: reqwest::Client,
    pub direct_cache: Mutex<HashMap<String, CachedDirect>>,
    /// 服务端「本地有没有整首」的判定结果：(查询时刻, 是否命中)。
    /// 命中记 5 分钟，未命中只记 30 秒——刚补过缓存就能尽快用上。
    pub server_cache: Mutex<HashMap<String, (Instant, bool)>>,
}

/// 前端初始化时拿这个拼网关基址。
#[derive(Clone, serde::Serialize)]
pub struct GatewayInfo {
    pub port: u16,
    pub token: String,
}

fn random_token() -> String {
    use rand::RngCore;
    let mut bytes = [0u8; 32];
    rand::thread_rng().fill_bytes(&mut bytes);
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .setup(|app| {
            let config_dir = app
                .path()
                .app_config_dir()
                .map_err(|error| format!("读取配置目录失败：{error}"))?;
            std::fs::create_dir_all(&config_dir)
                .map_err(|error| format!("创建配置目录失败（{}）：{error}", config_dir.display()))?;
            let settings_path = config_dir.join("settings.json");
            let base_url = config::load_base_url(&settings_path);
            let api_key = config::load_api_key().unwrap_or_default();
            let (cache_enabled, cache_limit_mb) = config::load_cache(&settings_path);

            // 不自动跟随重定向：音频链路上 3xx 必须自己跟，才能把 Referer / Cookie
            // 带到跳转后的地址（reqwest 默认会丢掉这些头）。
            let http = reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .connect_timeout(Duration::from_secs(15))
                .build()
                .map_err(|error| format!("创建 HTTP 客户端失败：{error}"))?;

            let state = Arc::new(AppState {
                config: RwLock::new(config::ServerConfig {
                    base_url,
                    api_key,
                    cache_enabled,
                    cache_limit_mb,
                }),
                http,
                direct_cache: Mutex::new(HashMap::new()),
                server_cache: Mutex::new(HashMap::new()),
            });

            let token = random_token();
            let (listener, port) = tauri::async_runtime::block_on(async {
                let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
                let port = listener.local_addr()?.port();
                Ok::<_, std::io::Error>((listener, port))
            })
            .map_err(|error| format!("绑定本地网关失败：{error}"))?;

            app.manage(GatewayInfo {
                port,
                token: token.clone(),
            });
            app.manage(state.clone());

            let router = gateway::router(state, token);
            tauri::async_runtime::spawn(async move {
                if let Err(error) = axum::serve(listener, router).await {
                    eprintln!("[gateway] 本地网关退出：{error}");
                }
            });

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            commands::gateway_info,
            commands::boot_state,
            commands::set_base_url,
            commands::save_api_key,
            commands::clear_api_key,
            commands::open_url,
            commands::apply_window_theme,
            commands::cache_report,
            commands::set_cache_enabled,
            commands::set_cache_limit,
            commands::clear_audio_cache,
            commands::load_cached_lyric,
            commands::save_cached_lyric,
            commands::clear_lyrics_cache,
        ])
        .run(tauri::generate_context!())
        .expect("Tonicuisc 启动失败");
}
