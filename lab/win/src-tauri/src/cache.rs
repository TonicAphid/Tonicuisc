use std::path::{Path, PathBuf};
use std::time::SystemTime;

const MAX_LYRICS_FILES: usize = 1000;

/// 缓存根目录：优先安装目录下的 `temp/`（便携版跟着目录走），不可写时退回系统临时目录。
fn base_dir(sub: &str) -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            let target = dir.join("temp").join(sub);
            if std::fs::create_dir_all(&target).is_ok() {
                return target;
            }
        }
    }
    let fallback = std::env::temp_dir().join(format!("tonicuisc-{sub}"));
    let _ = std::fs::create_dir_all(&fallback);
    fallback
}

/// 音频缓存目录。
pub fn root() -> PathBuf {
    base_dir("audio")
}

/// 歌词磁盘缓存目录。
pub fn lyrics_root() -> PathBuf {
    base_dir("lyrics")
}

/// FNV-1a 64 位稳定哈希，用于非常规字符 ID 的防碰撞后缀。
fn stable_hash(text: &str) -> String {
    let mut hash: u64 = 0xcbf29ce484222325;
    for byte in text.as_bytes() {
        hash ^= *byte as u64;
        hash = hash.wrapping_mul(0x100000001b3);
    }
    format!("{hash:x}")
}

fn safe_stem(text: &str) -> String {
    let colon_fixed = text.replace(':', "_");
    let mut safe: String = colon_fixed
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.') {
                c
            } else {
                '_'
            }
        })
        .collect();
    if safe != colon_fixed {
        safe.push('-');
        safe.push_str(&stable_hash(text));
    }
    if safe.is_empty() || safe.starts_with('.') {
        safe.insert(0, '_');
    }
    safe
}

pub fn path_for(id: &str, ext: &str) -> PathBuf {
    let name = safe_stem(id);
    let clean_ext: String = ext
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect();
    if clean_ext.is_empty() {
        root().join(name)
    } else {
        root().join(format!("{name}.{clean_ext}"))
    }
}

pub fn lyric_path_for(id: &str) -> PathBuf {
    lyrics_root().join(format!("{}.json", safe_stem(id)))
}

/// 校验文件前 64 字节是否为标准未加密音频头（拦截加密格式或错误页污染本机缓存）。
pub fn is_valid_audio_header(head: &[u8]) -> bool {
    if head.len() < 4 {
        return false;
    }
    let check = |b: &[u8]| -> bool {
        if b.len() < 4 {
            return false;
        }
        if b.starts_with(b"fLaC") || b.starts_with(b"ID3") || b.starts_with(b"OggS") {
            return true;
        }
        if b[0] == 0xFF && (b[1] & 0xE0) == 0xE0 {
            return true;
        }
        if b.len() >= 8 && &b[4..8] == b"ftyp" {
            return true;
        }
        if b.len() >= 12 && b.starts_with(b"RIFF") && &b[8..12] == b"WAVE" {
            return true;
        }
        false
    };
    if check(head) {
        return true;
    }
    let trimmed = head.iter().position(|&x| x != 0).map(|i| &head[i..]).unwrap_or(&[]);
    check(trimmed)
}

/// 命中返回文件长度；半截 / 空文件 / 非法音频头当作没命中并自动删除。
pub fn lookup(path: &Path) -> Option<u64> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() < 64 * 1024 {
        let _ = std::fs::remove_file(path);
        return None;
    }
    let mut head = [0u8; 64];
    let n = std::fs::File::open(path)
        .and_then(|mut f| std::io::Read::read(&mut f, &mut head))
        .unwrap_or(0);
    if !is_valid_audio_header(&head[..n]) {
        let _ = std::fs::remove_file(path);
        return None;
    }
    Some(meta.len())
}

pub fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    let tmp = path.with_file_name(format!(
        "{}.{}.part",
        path.file_name().unwrap_or_default().to_string_lossy(),
        std::process::id()
    ));
    std::fs::write(&tmp, bytes)?;
    std::fs::rename(&tmp, path)
}

pub fn stats() -> (usize, u64) {
    let mut count = 0;
    let mut bytes = 0;
    if let Ok(entries) = std::fs::read_dir(root()) {
        for entry in entries.flatten() {
            let path = entry.path();
            if let Some(name) = path.file_name() {
                if name.to_string_lossy().ends_with(".part") {
                    continue;
                }
            }
            if let Ok(meta) = entry.metadata() {
                if meta.is_file() {
                    count += 1;
                    bytes += meta.len();
                }
            }
        }
    }
    (count, bytes)
}

pub fn clear() -> Result<(), String> {
    let dir = root();
    let entries = std::fs::read_dir(&dir).map_err(|error| error.to_string())?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_file() {
            let _ = std::fs::remove_file(&path);
        }
    }
    Ok(())
}

/// 超过上限就按修改时间从老到新删。
pub fn prune(limit_mb: u64) {
    if limit_mb == 0 {
        return;
    }
    let limit = limit_mb * 1024 * 1024;
    let Ok(entries) = std::fs::read_dir(root()) else {
        return;
    };

    let mut files: Vec<(SystemTime, u64, PathBuf)> = Vec::new();
    let mut total = 0u64;
    for entry in entries.flatten() {
        let Ok(meta) = entry.metadata() else { continue };
        if !meta.is_file() {
            continue;
        }
        let at = meta.modified().unwrap_or(SystemTime::UNIX_EPOCH);
        total += meta.len();
        files.push((at, meta.len(), entry.path()));
    }
    if total <= limit {
        return;
    }

    files.sort_by(|a, b| a.0.cmp(&b.0));
    for (_, size, path) in files {
        if total <= limit {
            break;
        }
        if std::fs::remove_file(&path).is_ok() {
            total = total.saturating_sub(size);
        }
    }
}

// ------------------------------------------------------------------ 歌词缓存

pub fn load_lyric(id: &str) -> Option<String> {
    let path = lyric_path_for(id);
    let text = std::fs::read_to_string(&path).ok()?;
    if text.trim().is_empty() {
        let _ = std::fs::remove_file(&path);
        return None;
    }
    Some(text)
}

pub fn save_lyric(id: &str, json: &str) -> Result<(), String> {
    if json.trim().is_empty() {
        return Ok(());
    }
    let path = lyric_path_for(id);
    write_atomic(&path, json.as_bytes()).map_err(|e| e.to_string())?;
    prune_lyrics();
    Ok(())
}

pub fn clear_lyrics() -> Result<(), String> {
    let dir = lyrics_root();
    let entries = std::fs::read_dir(&dir).map_err(|error| error.to_string())?;
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_file() {
            let _ = std::fs::remove_file(&path);
        }
    }
    Ok(())
}

fn prune_lyrics() {
    let Ok(entries) = std::fs::read_dir(lyrics_root()) else {
        return;
    };
    let mut files: Vec<(SystemTime, PathBuf)> = entries
        .flatten()
        .filter_map(|e| {
            let meta = e.metadata().ok()?;
            if !meta.is_file() {
                return None;
            }
            Some((meta.modified().unwrap_or(SystemTime::UNIX_EPOCH), e.path()))
        })
        .collect();
    if files.len() <= MAX_LYRICS_FILES {
        return;
    }
    files.sort_by(|a, b| a.0.cmp(&b.0));
    let drop_count = files.len() - MAX_LYRICS_FILES;
    for (_, path) in files.into_iter().take(drop_count) {
        let _ = std::fs::remove_file(path);
    }
}
