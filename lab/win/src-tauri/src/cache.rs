use std::path::{Path, PathBuf};
use std::time::SystemTime;

/// 音频缓存。
///
/// 目录固定在 **安装目录下的 `temp/audio`**：便携版解压到哪儿缓存就跟到哪儿。
/// 装进 `Program Files` 时那里不可写，就退回系统临时目录，功能不受影响。
pub fn root() -> PathBuf {
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            let target = dir.join("temp").join("audio");
            if std::fs::create_dir_all(&target).is_ok() {
                return target;
            }
        }
    }
    let fallback = std::env::temp_dir().join("tonicuisc-audio");
    let _ = std::fs::create_dir_all(&fallback);
    fallback
}

fn sanitize(text: &str) -> String {
    text.chars()
        .map(|c| if c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.') { c } else { '_' })
        .collect()
}

pub fn path_for(id: &str, ext: &str) -> PathBuf {
    let name = sanitize(id);
    if ext.is_empty() {
        root().join(name)
    } else {
        root().join(format!("{name}.{}", sanitize(ext)))
    }
}

/// 命中返回文件长度；半截 / 空文件（上次下载中途被杀）当作没命中并删掉。
pub fn lookup(path: &Path) -> Option<u64> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() < 64 * 1024 {
        let _ = std::fs::remove_file(path);
        return None;
    }
    Some(meta.len())
}

pub fn write_atomic(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let tmp = path.with_file_name(format!(
        "{}.part",
        path.file_name().unwrap_or_default().to_string_lossy()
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
