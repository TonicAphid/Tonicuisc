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
}

#[derive(Serialize, Deserialize, Default)]
struct StoredSettings {
    base_url: String,
}

pub fn load_base_url(path: &Path) -> String {
    let Ok(text) = fs::read_to_string(path) else {
        return String::new();
    };
    serde_json::from_str::<StoredSettings>(&text)
        .map(|settings| settings.base_url)
        .unwrap_or_default()
}

pub fn save_base_url(path: &Path, base_url: &str) -> Result<(), String> {
    let payload = StoredSettings {
        base_url: base_url.to_string(),
    };
    let text = serde_json::to_string_pretty(&payload).map_err(|error| error.to_string())?;
    fs::write(path, text).map_err(|error| error.to_string())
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
