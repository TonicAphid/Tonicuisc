use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::extract::{Path, Request, State};
use axum::http::{header, HeaderMap, HeaderName, HeaderValue, StatusCode};
use axum::response::{IntoResponse, Response};
use axum::routing::{any, get};
use axum::{Json, Router};
use serde::Deserialize;
use tower_http::cors::CorsLayer;

use crate::{AppState, CachedDirect};

const CACHE_TTL: Duration = Duration::from_secs(300);
/// 服务端「有整首」的判定结果缓存：命中久一点，未命中短一点。
const SERVER_HIT_TTL: Duration = Duration::from_secs(300);
const SERVER_MISS_TTL: Duration = Duration::from_secs(30);
const MAX_API_BODY: usize = 16 * 1024 * 1024;
const DEFAULT_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 \
     (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";

/// `/api/url/{id}` 的返回：直链 + 播放它需要的请求头（Referer / Cookie 等）。
#[derive(Clone, Deserialize, Default)]
pub struct DirectInfo {
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub headers: HashMap<String, String>,
    #[serde(default)]
    pub ext: String,
}

#[derive(Clone)]
struct Shared {
    state: Arc<AppState>,
    token: String,
}

pub fn router(state: Arc<AppState>, token: String) -> Router {
    Router::new()
        .route("/s/{token}/health", get(health))
        .route("/s/{token}/api/{*path}", any(api_proxy))
        .route("/s/{token}/audio/{*id}", get(audio_proxy))
        .layer(CorsLayer::permissive())
        .with_state(Shared { state, token })
}

fn json_error(status: StatusCode, message: impl Into<String>) -> Response {
    (status, Json(serde_json::json!({ "detail": message.into() }))).into_response()
}

fn forbid() -> Response {
    json_error(StatusCode::FORBIDDEN, "网关 token 不匹配")
}

fn authorized(shared: &Shared, token: &str) -> bool {
    token == shared.token
}

async fn snapshot(state: &AppState) -> (String, String) {
    let config = state.config.read().await;
    (config.base_url.clone(), config.api_key.clone())
}

/// 拼 `{base}/{kind}/{id}`。基地址以 `/` 结尾时 `push` 会多留一个空段，
/// 所以先 `pop_if_empty`，否则上游收到的是 `/api/url//...`。
fn endpoint(base: &str, kind: &str, id: &str) -> Option<reqwest::Url> {
    let mut url = reqwest::Url::parse(&format!("{}/{kind}/", base.trim_end_matches('/'))).ok()?;
    url.path_segments_mut()
        .ok()?
        .pop_if_empty()
        .push(id.trim_start_matches('/'));
    Some(url)
}

fn api_key_headers(key: &str) -> HeaderMap {
    let mut headers = HeaderMap::new();
    if !key.is_empty() {
        if let Ok(value) = HeaderValue::from_str(key) {
            headers.insert(HeaderName::from_static("x-api-key"), value);
        }
    }
    headers.insert(header::USER_AGENT, HeaderValue::from_static(DEFAULT_UA));
    headers
}

/// 服务端本地有没有整首（`HEAD /api/cache/{id}`，只拿状态码，不拉数据）。
///
/// 结果记在内存里，避免 `<audio>` 每次 Range 请求都打一次 HEAD；
/// 命中 5 分钟、未命中 30 秒——刚 POST 补过就能很快用上。
async fn server_cached(state: &AppState, id: &str) -> bool {
    if let Ok(cache) = state.server_cache.lock() {
        if let Some((at, hit)) = cache.get(id) {
            let ttl = if *hit { SERVER_HIT_TTL } else { SERVER_MISS_TTL };
            if at.elapsed() < ttl {
                return *hit;
            }
        }
    }

    let (base, key) = snapshot(state).await;
    if base.is_empty() {
        return false;
    }
    let Some(url) = endpoint(&base, "api/cache", id) else {
        return false;
    };
    let mut builder = state.http.head(url).timeout(Duration::from_secs(8));
    if !key.is_empty() {
        builder = builder.header("X-API-Key", key);
    }
    let hit = matches!(
        builder.send().await,
        Ok(response) if response.status() == StatusCode::OK
    );

    if let Ok(mut cache) = state.server_cache.lock() {
        cache.insert(id.to_string(), (Instant::now(), hit));
    }
    hit
}

/// 让服务端也存一份（后台跑，不挡播放）。
///
/// 202 排队 / 200 已有 / 409 正在中转 / 404 不认识，都算正常答案，
/// 所以只对 200 记成「已命中」，其余不写缓存表。
fn spawn_warm_server_cache(state: &Arc<AppState>, id: &str) {
    let state = state.clone();
    let id = id.to_string();
    tokio::spawn(async move {
        let (base, key) = snapshot(&state).await;
        if base.is_empty() {
            return;
        }
        let Some(url) = endpoint(&base, "api/cache", &id) else {
            return;
        };
        let mut builder = state.http.post(url).timeout(Duration::from_secs(10));
        if !key.is_empty() {
            builder = builder.header("X-API-Key", key);
        }
        if let Ok(response) = builder.send().await {
            if response.status() == StatusCode::OK {
                if let Ok(mut cache) = state.server_cache.lock() {
                    cache.insert(id, (Instant::now(), true));
                }
            }
        }
    });
}

// ------------------------------------------------------------------ 健康检查
async fn health(State(shared): State<Shared>, Path(token): Path<String>) -> Response {
    if !authorized(&shared, &token) {
        return forbid();
    }
    let (base, _key) = snapshot(&shared.state).await;
    if base.is_empty() {
        return json_error(StatusCode::SERVICE_UNAVAILABLE, "还没有配置服务器地址");
    }
    let url = format!("{}/health", base.trim_end_matches('/'));
    match shared
        .state
        .http
        .get(url)
        .timeout(Duration::from_secs(8))
        .send()
        .await
    {
        Ok(response) => forward_buffered(response).await,
        Err(error) => json_error(StatusCode::BAD_GATEWAY, format!("连接服务器失败：{error}")),
    }
}

// ------------------------------------------------------------------ API 透传
async fn api_proxy(
    State(shared): State<Shared>,
    Path((token, path)): Path<(String, String)>,
    request: Request,
) -> Response {
    if !authorized(&shared, &token) {
        return forbid();
    }
    let (base, key) = snapshot(&shared.state).await;
    if base.is_empty() {
        return json_error(StatusCode::SERVICE_UNAVAILABLE, "还没有配置服务器地址");
    }

    let method = request.method().clone();
    let query = request.uri().query().map(str::to_string);
    let content_type = request.headers().get(header::CONTENT_TYPE).cloned();
    let body = match axum::body::to_bytes(request.into_body(), MAX_API_BODY).await {
        Ok(bytes) => bytes,
        Err(_) => return json_error(StatusCode::BAD_REQUEST, "请求体读取失败"),
    };

    let mut url = match reqwest::Url::parse(&format!(
        "{}/api/{}",
        base.trim_end_matches('/'),
        path.trim_start_matches('/')
    )) {
        Ok(url) => url,
        Err(error) => return json_error(StatusCode::BAD_GATEWAY, format!("地址拼接失败：{error}")),
    };
    if let Some(query) = query {
        url.set_query(Some(&query));
    }

    let upstream_method = match reqwest::Method::from_bytes(method.as_str().as_bytes()) {
        Ok(value) => value,
        Err(_) => return json_error(StatusCode::METHOD_NOT_ALLOWED, "不支持的请求方法"),
    };

    let mut builder = shared
        .state
        .http
        .request(upstream_method, url)
        .timeout(Duration::from_secs(60));
    if !key.is_empty() {
        builder = builder.header("X-API-Key", key);
    }
    if let Some(content_type) = content_type {
        builder = builder.header(header::CONTENT_TYPE, content_type);
    }
    if !body.is_empty() {
        builder = builder.body(body);
    }

    match builder.send().await {
        Ok(response) => forward_buffered(response).await,
        Err(error) => json_error(StatusCode::BAD_GATEWAY, format!("连接服务器失败：{error}")),
    }
}

async fn forward_buffered(response: reqwest::Response) -> Response {
    let status = StatusCode::from_u16(response.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let content_type = response.headers().get(header::CONTENT_TYPE).cloned();
    let bytes = match response.bytes().await {
        Ok(bytes) => bytes,
        Err(error) => return json_error(StatusCode::BAD_GATEWAY, format!("读取响应失败：{error}")),
    };
    let mut headers = HeaderMap::new();
    if let Some(content_type) = content_type {
        headers.insert(header::CONTENT_TYPE, content_type);
    }
    (status, headers, bytes).into_response()
}

// ------------------------------------------------------------------ 音频缓存

const KNOWN_EXTS: [&str; 6] = ["mp3", "m4a", "flac", "aac", "wav", "ogg"];
const MIN_CACHE_BYTES: u64 = 64 * 1024;

/// 缓存文件名带扩展名（决定 Content-Type），但查的时候不知道是哪一种，挨个试。
fn find_cached(id: &str) -> Option<(std::path::PathBuf, String)> {
    for ext in KNOWN_EXTS {
        let path = crate::cache::path_for(id, ext);
        if crate::cache::lookup(&path).is_some() {
            return Some((path, ext.to_string()));
        }
    }
    None
}

fn content_type(ext: &str) -> &'static str {
    match ext {
        "mp3" => "audio/mpeg",
        "m4a" | "aac" => "audio/mp4",
        "flac" => "audio/flac",
        "wav" => "audio/wav",
        "ogg" => "audio/ogg",
        _ => "application/octet-stream",
    }
}

fn header_value(text: &str) -> HeaderValue {
    HeaderValue::from_str(text).unwrap_or(HeaderValue::from_static("0"))
}

/// 只认单区间：`bytes=0-` 和 `bytes=a-b`，够 `<audio>` 拖动用了。
fn parse_range(value: &str, total: u64) -> Option<(u64, u64)> {
    let spec = value.trim().strip_prefix("bytes=")?;
    let (start, end) = spec.split_once('-')?;
    let start: u64 = start.trim().parse().ok()?;
    if start >= total {
        return None;
    }
    let end = match end.trim() {
        "" => total - 1,
        text => text.parse::<u64>().ok()?.min(total - 1),
    };
    if end < start {
        return None;
    }
    Some((start, end))
}

async fn serve_cached(path: &std::path::Path, ext: &str, range: Option<&str>) -> Response {
    let owned = path.to_path_buf();
    let data = match tokio::task::spawn_blocking(move || std::fs::read(owned)).await {
        Ok(Ok(bytes)) => bytes,
        _ => return json_error(StatusCode::INTERNAL_SERVER_ERROR, "读取缓存失败"),
    };
    let total = data.len() as u64;
    if total == 0 {
        return json_error(StatusCode::INTERNAL_SERVER_ERROR, "缓存文件为空");
    }

    let mut headers = HeaderMap::new();
    headers.insert(header::CONTENT_TYPE, HeaderValue::from_static(content_type(ext)));
    headers.insert(header::ACCEPT_RANGES, HeaderValue::from_static("bytes"));

    if let Some((start, end)) = range.and_then(|value| parse_range(value, total)) {
        headers.insert(
            header::CONTENT_RANGE,
            header_value(&format!("bytes {}-{}/{}", start, end, total)),
        );
        headers.insert(
            header::CONTENT_LENGTH,
            header_value(&(end - start + 1).to_string()),
        );
        let body = Body::from(data[start as usize..=end as usize].to_vec());
        return (StatusCode::PARTIAL_CONTENT, headers, body).into_response();
    }

    headers.insert(header::CONTENT_LENGTH, header_value(&total.to_string()));
    (StatusCode::OK, headers, Body::from(data)).into_response()
}

fn spawn_prefetch(
    client: reqwest::Client,
    url: String,
    headers: HeaderMap,
    ext: String,
    id: String,
    limit_mb: u64,
) {
    tokio::spawn(async move {
        let path = crate::cache::path_for(&id, &ext);
        if crate::cache::lookup(&path).is_some() {
            return;
        }
        let Ok(response) = send_follow(&client, &url, &headers, None).await else {
            return;
        };
        if !response.status().is_success() {
            return;
        }
        if let Some(mime) = response
            .headers()
            .get(header::CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
        {
            // 音源偶尔 200 返回一张错误页，别把它当音频存下来
            if mime.starts_with("text/") {
                return;
            }
        }
        let Ok(bytes) = response.bytes().await else {
            return;
        };
        if (bytes.len() as u64) < MIN_CACHE_BYTES {
            return;
        }
        if crate::cache::write_atomic(&path, &bytes).is_ok() {
            crate::cache::prune(limit_mb);
        }
    });
}

// ------------------------------------------------------------------ 音频代理
async fn audio_proxy(
    State(shared): State<Shared>,
    Path((token, id)): Path<(String, String)>,
    request_headers: HeaderMap,
) -> Response {
    if !authorized(&shared, &token) {
        return forbid();
    }
    // 裁掉通配捕获可能带的前导 `/`，后续拼 URL 时还要避开末尾斜杠造成的双斜杠。
    let id = id.trim_start_matches('/').to_string();
    // `<audio>` 每次都会带 Range（首次是 bytes=0-），必须原样透传才能拖动进度。
    let range = request_headers
        .get(header::RANGE)
        .and_then(|value| value.to_str().ok())
        .map(str::to_string);

    let (cache_enabled, cache_limit_mb) = {
        let config = shared.state.config.read().await;
        (config.cache_enabled, config.cache_limit_mb)
    };

    // 命中本机缓存就直接发文件：不用解析直链，断网也能听
    if cache_enabled {
        if let Some((path, ext)) = find_cached(&id) {
            return serve_cached(&path, &ext, range.as_deref()).await;
        }
    }

    // 再看服务端：自己的服务器（上传带宽够），命中就直接发它存好的整首，
    // 不用解析直链，也不怕 CDN 链接过期。这里不看缓存开关——读的是已有文件，不额外占带宽。
    if server_cached(&shared.state, &id).await {
        let (base, key) = snapshot(&shared.state).await;
        if let Some(url) = endpoint(&base, "api/cache", &id) {
            let headers = api_key_headers(&key);
            if let Ok(response) =
                send_follow(&shared.state.http, url.as_str(), &headers, range.as_deref()).await
            {
                if response.status().is_success() {
                    // 服务端已经在发文件了，本机不再下一份，免得同一首歌走两遍出口
                    return forward_audio(response);
                }
            }
            // 刚好被淘汰 / 服务端暂时不可用 → 继续走直链
        }
    }

    if let Some(info) = direct_info(&shared.state, &id).await {
        if !info.url.is_empty() {
            let mut headers = HeaderMap::new();
            for (name, value) in &info.headers {
                let Ok(name) = HeaderName::from_bytes(name.as_bytes()) else {
                    continue;
                };
                if name == header::HOST || name == header::CONTENT_LENGTH {
                    continue;
                }
                let Ok(value) = HeaderValue::from_str(value) else {
                    continue;
                };
                headers.insert(name, value);
            }
            if !headers.contains_key(header::USER_AGENT) {
                headers.insert(header::USER_AGENT, HeaderValue::from_static(DEFAULT_UA));
            }
            if !headers.contains_key(header::ACCEPT) {
                headers.insert(header::ACCEPT, HeaderValue::from_static("*/*"));
            }
            let ext = if info.ext.is_empty() {
                "mp3".to_string()
            } else {
                info.ext.clone()
            };
            match send_follow(&shared.state.http, &info.url, &headers, range.as_deref()).await {
                Ok(response) if response.status().is_success() => {
                    // 播放照常流式转发，缓存另开一个请求悄悄存——只对直链做，
                    // 走中转的话是服务器那 3M 出口，再下一份纯属浪费
                    if cache_enabled {
                        spawn_prefetch(
                            shared.state.http.clone(),
                            info.url.clone(),
                            headers.clone(),
                            ext.clone(),
                            id.clone(),
                            cache_limit_mb,
                        );
                        // 顺手让服务端也存一份：换设备（手机端 / 另一台电脑）下次直接走 /api/cache
                        spawn_warm_server_cache(&shared.state, &id);
                    }
                    return forward_audio(response);
                }
                _ => {
                    // 直连失败（链接过期 / 那台 CDN 不认这台机器）→ 回退服务器中转
                }
            }
        }
    }

    relay(&shared.state, &id, range.as_deref()).await
}

/// 解析并缓存 CDN 直链；解析不出来就返回 `None`，由上层回退中转。
async fn direct_info(state: &AppState, id: &str) -> Option<DirectInfo> {
    {
        let cache = state.direct_cache.lock().ok()?;
        if let Some(entry) = cache.get(id) {
            if entry.at.elapsed() < CACHE_TTL {
                return Some(entry.info.clone());
            }
        }
    }

    let (base, key) = snapshot(state).await;
    if base.is_empty() {
        return None;
    }
    let url = endpoint(&base, "api/url", id)?;

    let mut builder = state.http.get(url).timeout(Duration::from_secs(25));
    if !key.is_empty() {
        builder = builder.header("X-API-Key", key);
    }
    let response = builder.send().await.ok()?;
    if !response.status().is_success() {
        return None;
    }
    let info = response.json::<DirectInfo>().await.ok()?;
    if info.url.is_empty() {
        return None;
    }

    if let Ok(mut cache) = state.direct_cache.lock() {
        cache.insert(
            id.to_string(),
            CachedDirect {
                at: Instant::now(),
                info: info.clone(),
            },
        );
    }
    Some(info)
}

/// 回退：让服务端自己中转（`?relay=1` 跳过 302，避免来回跳同一个坏直链）。
async fn relay(state: &AppState, id: &str, range: Option<&str>) -> Response {
    let (base, key) = snapshot(state).await;
    if base.is_empty() {
        return json_error(StatusCode::SERVICE_UNAVAILABLE, "还没有配置服务器地址");
    }
    let Some(mut url) = endpoint(&base, "api/stream", id) else {
        return json_error(StatusCode::BAD_GATEWAY, "地址拼接失败");
    };
    url.query_pairs_mut().append_pair("relay", "1");

    let headers = api_key_headers(&key);

    match send_follow(&state.http, url.as_str(), &headers, range).await {
        Ok(response) => forward_audio(response),
        Err(error) => json_error(StatusCode::BAD_GATEWAY, format!("音频中转失败：{error}")),
    }
}

/// 手动跟随 3xx：保留调用方给的头（Referer / Cookie / Range）。
async fn send_follow(
    client: &reqwest::Client,
    start: &str,
    headers: &HeaderMap,
    range: Option<&str>,
) -> Result<reqwest::Response, String> {
    let mut url = reqwest::Url::parse(start).map_err(|error| error.to_string())?;
    for _ in 0..6 {
        let mut builder = client.get(url.clone()).headers(headers.clone());
        if let Some(range) = range {
            builder = builder.header(header::RANGE, range);
        }
        let response = builder.send().await.map_err(|error| error.to_string())?;
        if response.status().is_redirection() {
            if let Some(location) = response
                .headers()
                .get(header::LOCATION)
                .and_then(|value| value.to_str().ok())
            {
                url = url.join(location).map_err(|error| error.to_string())?;
                continue;
            }
        }
        return Ok(response);
    }
    Err("重定向次数过多".to_string())
}

/// 流式转发音频：保留 200/206、Content-Range 等，body 不落内存。
fn forward_audio(response: reqwest::Response) -> Response {
    let status = StatusCode::from_u16(response.status().as_u16()).unwrap_or(StatusCode::BAD_GATEWAY);
    let mut headers = HeaderMap::new();
    for name in [
        header::CONTENT_TYPE,
        header::CONTENT_LENGTH,
        header::CONTENT_RANGE,
        header::ACCEPT_RANGES,
        header::CACHE_CONTROL,
    ] {
        if let Some(value) = response.headers().get(&name) {
            headers.insert(name, value.clone());
        }
    }
    headers
        .entry(header::CACHE_CONTROL)
        .or_insert(HeaderValue::from_static("no-store"));
    let body = Body::from_stream(response.bytes_stream());
    (status, headers, body).into_response()
}
