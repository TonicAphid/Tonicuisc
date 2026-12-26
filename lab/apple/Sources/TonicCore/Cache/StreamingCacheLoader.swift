import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// 边播边存：播放器和缓存共用**同一条**下载。
///
/// 以前的做法是 `AVPlayer` 自己拉一遍，`AudioCache` 再另开一条连接拉一遍——
/// 同一首歌第一次播放就是两份流量，蜂窝网络下直接翻倍，弱网下两条连接还互相抢带宽。
///
/// 这里换成接管 `AVPlayer` 的数据请求（`AVAssetResourceLoaderDelegate`）：
///
/// ```
/// 服务器 ──一条 GET──▶ 临时文件（顺序追加）──▶ 按 AVPlayer 要的字节区间读出来喂给它
///                          │
///                          └─ 下完且校验通过 ─▶ AudioCache（下次直接放本机）
/// ```
///
/// - **顺序下载（pump）**：从头到尾一条连接，数据落到临时文件；
/// - **按需读取**：AVPlayer 要哪段字节，就从临时文件里读哪段给它。已经下好的部分随便 seek；
/// - **远处的请求单独走 Range**：m4a 的 `moov` 在文件末尾、或者用户拖到还没下到的位置时，
///   为这个请求单独开一条 Range 连接直接转发（不进缓存，pump 照常继续）；
/// - **任何环节出问题都不拖垮播放**：加载器报错 → `AudioPlayer` 退回普通播放（不缓存）。
///
/// 所有可变状态只在 `queue` 上读写：`AVAssetResourceLoader` 的回调、`URLSession` 的回调
/// 都被指定到这条串行队列，所以不用加锁。
final class StreamingCacheLoader: NSObject, AVAssetResourceLoaderDelegate, URLSessionDataDelegate, @unchecked Sendable {
    /// 自定义 scheme：只有换成它，`AVPlayer` 才会来问我们要数据，而不是自己去连网。
    static let scheme = "tonicstream"

    let queue = DispatchQueue(label: "com.tonicuisc.streaming-loader", qos: .userInitiated)

    // MARK: 构造参数

    private let originalURL: URL
    private let headers: [String: String]
    private let songID: String
    private let fallbackExt: String
    private let cache: AudioCache

    private var session: URLSession!

    // MARK: 内容信息（来自 pump 的响应头）

    private var contentLength: Int64?
    private var contentMime: String?
    private var supportsRange = false
    /// 给 AVPlayer 的类型标识。要先收到文件头几个字节、嗅探出真实格式才能确定。
    private var typeIdentifier: String?

    // MARK: pump（顺序下载整首）

    private var pump: URLSessionDataTask?
    private var tempURL: URL?
    private var writer: FileHandle?
    private var reader: FileHandle?
    private var downloaded: Int64 = 0
    private var pumpFinished = false
    private var pumpError: Error?
    /// 后台切歌/锁屏时连接容易被系统或 CDN 中断：记录续传起点与重试次数，支持 Range 自动续传。
    private var pumpResumeOffset: Int64 = 0
    private var pumpRetries = 0
    private static let maxPumpRetries = 5
    private static let retryDelays: [TimeInterval] = [0.5, 1.2, 2.5, 4.0, 6.0]

    // MARK: AVPlayer 的请求

    private final class Pending {
        let request: AVAssetResourceLoadingRequest
        var infoDone = false
        var finished = false
        var rangeTask: URLSessionDataTask?

        init(_ request: AVAssetResourceLoadingRequest) {
            self.request = request
        }
    }

    private var pending: [Pending] = []
    private var rangeTasks: [Int: Pending] = [:]
    private var invalidated = false

    /// 请求的起点比已下载的位置远出这么多，就单独开 Range 连接，而不是干等 pump（弱网 512KB 更灵敏）。
    private static let nearWindow: Int64 = 512 * 1024
    private static let chunkSize: Int64 = 128 * 1024

    init(originalURL: URL, headers: [String: String], songID: String, ext: String, cache: AudioCache) {
        self.originalURL = originalURL
        self.headers = headers
        self.songID = songID
        self.fallbackExt = ext
        self.cache = cache
        super.init()

        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue

        let configuration = URLSessionConfiguration.default
        // 声明为音视频流服务：防止 App 进后台后被 iOS 网络调度器大幅限速或挂起；
        // 弱网 / 低数据模式下同样允许播放音频流，不静默卡死。
        configuration.networkServiceType = .avStreaming
        configuration.waitsForConnectivity = true
        configuration.allowsExpensiveNetworkAccess = true
        configuration.allowsConstrainedNetworkAccess = true
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = ["User-Agent": AppInfo.userAgent]
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: operations)
    }

    /// 真实地址 → 自定义 scheme 地址。
    static func streamingURL(for url: URL) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        components.scheme = scheme
        return components.url
    }

    /// 换歌 / 停止时必须调用：取消下载、关文件、删掉没下完的临时文件。
    /// （`AVAssetResourceLoader` 对代理只是弱引用，`URLSession` 对代理却是强引用——不调用就泄漏。）
    func invalidate() {
        queue.async { [self] in
            guard !invalidated else { return }
            invalidated = true
            pump?.cancel()
            for item in pending {
                item.rangeTask?.cancel()
            }
            session.invalidateAndCancel()
            try? writer?.close()
            try? reader?.close()
            writer = nil
            reader = nil
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
            tempURL = nil
            pending.removeAll()
            rangeTasks.removeAll()
        }
    }

    // MARK: - AVAssetResourceLoaderDelegate

    func resourceLoader(
        _ resourceLoader: AVAssetResourceLoader,
        shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest
    ) -> Bool {
        guard !invalidated, loadingRequest.request.url?.scheme == Self.scheme else { return false }
        startPumpIfNeeded()
        pending.append(Pending(loadingRequest))
        process()
        return true
    }

    func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel loadingRequest: AVAssetResourceLoadingRequest) {
        guard let index = pending.firstIndex(where: { $0.request === loadingRequest }) else { return }
        let item = pending.remove(at: index)
        cancelRange(of: item)
    }

    // MARK: - 请求处理

    private func makeRequest() -> URLRequest {
        var request = URLRequest(url: originalURL)
        if originalURL.scheme?.lowercased() == "https" {
            request.assumesHTTP3Capable = true
        }
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    private func startPumpIfNeeded() {
        guard pump == nil, !pumpFinished, pumpError == nil else { return }
        pumpResumeOffset = 0
        pumpRetries = 0
        let task = session.dataTask(with: makeRequest())
        task.priority = URLSessionTask.highPriority
        pump = task
        task.resume()
    }

    /// 弱网/后台下载连接意外断开时，若服务器支持 Range，按退避间隔无感续传，避免瞬时断网瞬间烧光重试次数。
    private func tryResumePump() -> Bool {
        guard !invalidated,
              supportsRange,
              let length = contentLength,
              downloaded > 0,
              downloaded < length,
              writer != nil,
              pumpRetries < Self.maxPumpRetries else {
            return false
        }
        let attemptIndex = pumpRetries
        pumpRetries += 1
        let delay = attemptIndex < Self.retryDelays.count ? Self.retryDelays[attemptIndex] : 4.0
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.invalidated, !self.pumpFinished, self.writer != nil else { return }
            self.pumpResumeOffset = self.downloaded
            var request = self.makeRequest()
            request.setValue("bytes=\(self.downloaded)-", forHTTPHeaderField: "Range")
            let task = self.session.dataTask(with: request)
            task.priority = URLSessionTask.highPriority
            self.pump = task
            task.resume()
        }
        return true
    }

    /// 把所有挂起的请求往前推一步。数据到了 / 响应头到了 / 请求新来了，都走这里。
    private func process() {
        for item in pending {
            advance(item)
        }
        pending.removeAll { $0.finished }
    }

    private func advance(_ item: Pending) {
        let request = item.request
        if request.isCancelled || request.isFinished {
            item.finished = true
            cancelRange(of: item)
            return
        }

        // ① 内容信息：总长度、格式、支不支持按字节区间取
        if let info = request.contentInformationRequest, !item.infoDone {
            guard let length = contentLength, let type = typeIdentifier else {
                failIfUnrecoverable(item)
                return
            }
            info.contentType = type
            info.contentLength = length
            info.isByteRangeAccessSupported = supportsRange
            item.infoDone = true
        }

        // ② 数据
        guard let data = request.dataRequest else {
            // 只要内容信息
            if item.infoDone {
                request.finishLoading()
                item.finished = true
            }
            return
        }
        guard let length = contentLength else {
            failIfUnrecoverable(item)
            return
        }

        // 这个请求已经交给 Range 连接在转发了
        if item.rangeTask != nil { return }

        let end = data.requestsAllDataToEndOfResource
            ? length
            : min(data.requestedOffset + Int64(data.requestedLength), length)

        if data.currentOffset >= end {
            request.finishLoading()
            item.finished = true
            return
        }

        // 已经下好的部分：从临时文件读出来喂给 AVPlayer
        if data.currentOffset < downloaded {
            if let failure = serveFromFile(data, until: end) {
                fail(item, failure)
                return
            }
            if data.currentOffset >= end {
                request.finishLoading()
                item.finished = true
                return
            }
        }

        // 还差的部分：pump 还没下到这里
        let offset = data.currentOffset
        if pumpError != nil || pumpFinished {
            // pump 已经不可能再补数据了（出错）：能走 Range 就走 Range，不行才报错
            if supportsRange {
                startRange(for: item, from: offset, to: end)
            } else {
                fail(item, pumpError ?? URLError(.networkConnectionLost))
            }
        } else if supportsRange, offset - downloaded > Self.nearWindow {
            // 拖到很远的地方 / m4a 去读文件末尾的 moov：别干等 pump
            startRange(for: item, from: offset, to: end)
        }
        // 否则就等 pump 下过来，下一块数据到了会再进 process()
    }

    /// 从临时文件里按 AVPlayer 要的区间读数据。成功返回 nil，失败返回错误。
    private func serveFromFile(_ data: AVAssetResourceLoadingDataRequest, until end: Int64) -> Error? {
        guard let reader else { return nil }
        while data.currentOffset < end, data.currentOffset < downloaded {
            let offset = data.currentOffset
            let count = Int(min(Self.chunkSize, end - offset, downloaded - offset))
            do {
                try reader.seek(toOffset: UInt64(offset))
                guard let chunk = try reader.read(upToCount: count), !chunk.isEmpty else { return nil }
                data.respond(with: chunk)
            } catch {
                return error
            }
        }
        return nil
    }

    private func startRange(for item: Pending, from offset: Int64, to end: Int64) {
        guard item.rangeTask == nil, end > offset else { return }
        var request = makeRequest()
        request.setValue("bytes=\(offset)-\(end - 1)", forHTTPHeaderField: "Range")
        let task = session.dataTask(with: request)
        task.priority = URLSessionTask.highPriority
        item.rangeTask = task
        rangeTasks[task.taskIdentifier] = item
        task.resume()
    }

    private func cancelRange(of item: Pending) {
        guard let task = item.rangeTask else { return }
        rangeTasks.removeValue(forKey: task.taskIdentifier)
        item.rangeTask = nil
        task.cancel()
    }

    private func fail(_ item: Pending, _ error: Error) {
        if !item.request.isFinished, !item.request.isCancelled {
            item.request.finishLoading(with: error)
        }
        item.finished = true
        cancelRange(of: item)
    }

    /// 连内容信息都拿不到，而且 pump 已经挂了：这个请求没救了。
    private func failIfUnrecoverable(_ item: Pending) {
        if let pumpError {
            fail(item, pumpError)
        }
    }

    // MARK: - URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        guard !invalidated else {
            completionHandler(.cancel)
            return
        }
        if dataTask === pump {
            handlePumpResponse(response, completionHandler)
        } else {
            handleRangeResponse(dataTask, response, completionHandler)
        }
    }

    private func handlePumpResponse(_ response: URLResponse, _ completion: (URLSession.ResponseDisposition) -> Void) {
        func abort(_ error: Error) {
            pumpError = error
            completion(.cancel)
            process()
        }

        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            abort(URLError(.badServerResponse))
            return
        }
        // 音源偶尔会 200 返回一张错误页，别当音频喂给播放器
        if let mime = http.mimeType, AudioCache.isNonAudio(mime) {
            abort(URLError(.cannotDecodeContentData))
            return
        }

        // 断点续传响应：校验 206 与起始字节，直接继续往已打开的 writer 追加即可
        if pumpResumeOffset > 0 {
            guard http.statusCode == 206,
                  let got = http.value(forHTTPHeaderField: "Content-Range"),
                  let gotStart = Self.contentRangeStart(of: got),
                  gotStart == pumpResumeOffset,
                  writer != nil else {
                abort(URLError(.badServerResponse))
                return
            }
            completion(.allow)
            return
        }

        // 不知道总长度 / 带了压缩编码：没法回答 AVPlayer 的「内容信息」，也没法校验完整性
        guard http.expectedContentLength > 0, http.value(forHTTPHeaderField: "Content-Encoding") == nil else {
            abort(URLError(.dataLengthExceedsMaximum))
            return
        }

        contentLength = http.expectedContentLength
        contentMime = http.mimeType
        supportsRange = http.value(forHTTPHeaderField: "Accept-Ranges")?.lowercased().contains("bytes") ?? false

        let url = FileManager.default.temporaryDirectory.appending(path: "tonic-stream-\(UUID().uuidString).part")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else {
            abort(URLError(.cannotCreateFile))
            return
        }
        tempURL = url
        writer = handle
        completion(.allow)
    }

    /// 重定向到别的主机时，把 `X-API-Key` 摘掉：它是设备长期凭证，只该发给我们自己的服务端。
    /// （Foundation 只会在跨域时剥 `Authorization`，自定义头会原样带过去。）
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        var next = request
        let sameHost = request.url?.host?.lowercased() == originalURL.host?.lowercased()
            && request.url?.scheme?.lowercased() == originalURL.scheme?.lowercased()
        if !sameHost {
            for key in headers.keys where key.caseInsensitiveCompare("X-API-Key") == .orderedSame {
                next.setValue(nil, forHTTPHeaderField: key)
            }
        }
        completionHandler(next)
    }

    private func handleRangeResponse(
        _ task: URLSessionDataTask,
        _ response: URLResponse,
        _ completion: (URLSession.ResponseDisposition) -> Void
    ) {
        guard let item = rangeTasks[task.taskIdentifier] else {
            completion(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completion(.cancel)
            fail(item, URLError(.badServerResponse))
            process()
            return
        }
        if http.statusCode == 206 {
            // 起点对不上就别要：错位的数据喂给播放器只会得到乱码。
            if let expected = task.originalRequest?.value(forHTTPHeaderField: "Range"),
               let start = Self.rangeStart(of: expected),
               let got = http.value(forHTTPHeaderField: "Content-Range"),
               let gotStart = Self.contentRangeStart(of: got),
               gotStart != start {
                completion(.cancel)
                fail(item, URLError(.badServerResponse))
                process()
                return
            }
            completion(.allow)
        } else if http.statusCode == 200 {
            // 服务器无视了 Range，把整个文件又发了一遍：别要了，以后也别再试 Range，
            // 这个请求老老实实等 pump 下过来。
            supportsRange = false
            cancelRange(of: item)
            completion(.cancel)
            process()
        } else {
            completion(.cancel)
            fail(item, URLError(.badServerResponse))
            process()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !invalidated else { return }

        if dataTask === pump {
            guard let writer else { return }
            do {
                try writer.write(contentsOf: data)
            } catch {
                pumpError = error
                dataTask.cancel()
                process()
                return
            }
            downloaded += Int64(data.count)
            pumpRetries = 0
            if reader == nil, let tempURL {
                reader = try? FileHandle(forReadingFrom: tempURL)
            }
            if typeIdentifier == nil, downloaded >= 12 {
                sniffType()
            }
            process()
        } else if let item = rangeTasks[dataTask.taskIdentifier] {
            let request = item.request
            guard !request.isCancelled, !request.isFinished, let dataRequest = request.dataRequest else {
                dataTask.cancel()
                return
            }
            dataRequest.respond(with: data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !invalidated else { return }

        if task === pump {
            if let error {
                if (error as NSError).code != NSURLErrorCancelled, tryResumePump() {
                    return
                }
                pumpError = error
            } else if let length = contentLength, downloaded < length, tryResumePump() {
                // 服务器提前 EOF 断开但未报错：尝试从断点续传
                return
            } else {
                finishPump()
            }
            process()
        } else if let item = rangeTasks.removeValue(forKey: task.taskIdentifier) {
            item.rangeTask = nil
            if let error {
                // 因为请求被取消 / 退回 pump 而主动 cancel 的不算错
                if (error as NSError).code != NSURLErrorCancelled {
                    fail(item, error)
                }
            } else if !item.request.isFinished, !item.request.isCancelled {
                item.request.finishLoading()
                item.finished = true
            }
            process()
        }
    }

    // MARK: - pump 收尾

    private func finishPump() {
        pumpFinished = true
        try? writer?.close()
        writer = nil
        // 文件小到不足 12 字节时 `didReceive` 里没嗅探过，补一次，不然「内容信息」请求会一直挂着
        if typeIdentifier == nil { sniffType() }

        guard let length = contentLength, downloaded == length, let temp = tempURL else {
            // 比声明的短：连接被掐断但没报错。不缓存，已经下好的部分还能继续喂给播放器，
            // 超出的部分由 `advance` 走 Range 或报错。
            pumpError = URLError(.networkConnectionLost)
            return
        }

        // 所有权交给缓存：之后 `invalidate` 不会再去删它。
        // `reader` 还开着，文件被 move 之后照样能读，不影响正在放的这首。
        tempURL = nil
        let cache = self.cache
        let songID = self.songID
        let fallbackExt = Self.fileExtension(forTypeIdentifier: typeIdentifier) ?? self.fallbackExt
        let mime = contentMime
        Task.detached(priority: .utility) {
            _ = await cache.commit(
                temp: temp,
                songID: songID,
                fallbackExt: fallbackExt,
                mime: mime,
                expectedLength: length
            )
        }
    }

    // MARK: - 格式嗅探

    /// `bytes=123-456` → 123
    static func rangeStart(of header: String) -> Int64? {
        guard let eq = header.firstIndex(of: "="), let dash = header.firstIndex(of: "-"), eq < dash else { return nil }
        return Int64(header[header.index(after: eq)..<dash].trimmingCharacters(in: .whitespaces))
    }

    /// `bytes 123-456/789` → 123
    static func contentRangeStart(of header: String) -> Int64? {
        guard let space = header.firstIndex(of: " "), let dash = header.firstIndex(of: "-"), space < dash else { return nil }
        return Int64(header[header.index(after: space)..<dash].trimmingCharacters(in: .whitespaces))
    }

    /// 靠文件头认格式，而不是信 Content-Type / `Song.ext`。
    ///
    /// 自定义 loader 必须给 AVPlayer 一个准确的类型标识：普通 URL 播放时系统会自己嗅探，
    /// 走了 loader 就得我们说了算，flac 被标成 mp3 就是一声不响。
    private func sniffType() {
        guard let reader, (try? reader.seek(toOffset: 0)) != nil,
              let head = try? reader.read(upToCount: 12) else { return }
        typeIdentifier = Self.detectTypeIdentifier(head: head, mime: contentMime, ext: fallbackExt)
    }

    static func detectTypeIdentifier(head: Data, mime: String?, ext: String) -> String {
        let bytes = [UInt8](head)

        if bytes.count >= 4 {
            if bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 {  // fLaC
                return "org.xiph.flac"
            }
            if bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46 {  // RIFF
                return "com.microsoft.waveform-audio"
            }
            if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {  // ID3
                return "public.mp3"
            }
        }
        if bytes.count >= 8, bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 {  // ....ftyp
            return "com.apple.m4a-audio"
        }
        if bytes.count >= 2, bytes[0] == 0xFF {
            // ADTS（AAC）：0xFFF1 / 0xFFF9；其余 0xFFEx / 0xFFFx 当 MP3 帧头
            if bytes[1] & 0xF6 == 0xF0 { return "public.aac-audio" }
            if bytes[1] & 0xE0 == 0xE0 { return "public.mp3" }
        }

        // 认不出来：退回响应头 / 扩展名
        if let mime, let type = UTType(mimeType: mime), type.conforms(to: .audio) {
            return type.identifier
        }
        switch ext.lowercased() {
        case "m4a": return "com.apple.m4a-audio"
        case "aac": return "public.aac-audio"
        case "flac": return "org.xiph.flac"
        case "wav": return "com.microsoft.waveform-audio"
        default: return "public.mp3"
        }
    }

    static func fileExtension(forTypeIdentifier identifier: String?) -> String? {
        switch identifier {
        case "org.xiph.flac": return "flac"
        case "com.microsoft.waveform-audio": return "wav"
        case "com.apple.m4a-audio": return "m4a"
        case "public.aac-audio": return "aac"
        case "public.mp3": return "mp3"
        default: return nil
        }
    }
}
