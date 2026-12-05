use std::fs;
use std::path::Path;

use serde::{Deserialize, Serialize};

const KEYRING_SERVICE: &str = "com.tonicuisc.win";
const KEYRING_USER: &str = "api_key";

/// 运行时的服务器配置：base_url 落盘，api_key 只在内存 + Windows 凭据管理器里。
#[derive(Clone, Default)]
pub struct ServerConfig {
    pub base_url: String,
    pub api_key: String,
    /// 边听边存
    pub cache_enabled: bool,
    /// 缓存上限（MB）
    pub cache_limit_mb: u64,
}

fn cache_enabled_default() -> bool {
    true
}

fn cache_limit_default() -> u64 {
    512
}

#[derive(Serialize, Deserialize, Default)]
struct StoredSettings {
    #[serde(default)]
    base_url: String,
    #[serde(default = "cache_enabled_default")]
    cache_enabled: bool,
    #[serde(default = "cache_limit_default")]
    cache_limit_mb: u64,
}

fn defaults() -> StoredSettings {
    StoredSettings {
        base_url: String::new(),
        cache_enabled: cache_enabled_default(),
        cache_limit_mb: cache_limit_default(),
    }
}

fn read(path: &Path) -> StoredSettings {
    let Ok(text) = fs::read_to_string(path) else {
        return defaults();
    };
    serde_json::from_str::<StoredSettings>(&text).unwrap_or_else(|_| defaults())
}

fn write(path: &Path, settings: &StoredSettings) -> Result<(), String> {
    let text = serde_json::to_string_pretty(settings).map_err(|error| error.to_string())?;
    fs::write(path, text).map_err(|error| error.to_string())
}

pub fn load_base_url(path: &Path) -> String {
    read(path).base_url
}

pub fn save_base_url(path: &Path, base_url: &str) -> Result<(), String> {
    let mut settings = read(path);
    settings.base_url = base_url.to_string();
    write(path, &settings)
}

/// 缓存开关与上限。整个 settings.json 一起读写，免得把别的字段冲掉。
pub fn load_cache(path: &Path) -> (bool, u64) {
    let settings = read(path);
    (settings.cache_enabled, settings.cache_limit_mb.max(1))
}

pub fn save_cache(path: &Path, enabled: bool, limit_mb: u64) -> Result<(), String> {
    let mut settings = read(path);
    settings.cache_enabled = enabled;
    settings.cache_limit_mb = limit_mb;
    write(path, &settings)
}

fn entry() -> Result<keyring::Entry, String> {
    keyring::Entry::new(KEYRING_SERVICE, KEYRING_USER).map_err(|error| error.to_string())
}

pub fn load_api_key() -> Option<String> {
    entry().ok()?.get_password().ok()
}

pub fn save_api_key(key: &str) -> Result<(), String> {
    entry()?.set_password(key).map_err(|error| error.to_string())
}

pub fn delete_api_key() -> Result<(), String> {
    entry()?
        .delete_credential()
        .map_err(|error| error.to_string())
}
