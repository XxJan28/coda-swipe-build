import Foundation

/// Downloads a stream the streaming parser could not read into a local file,
/// named for what its first bytes say it is, so the player can open it as a
/// file. Only the few newest downloads are kept; the one playing is among them.
enum WholeFileDownload {
    private static let kept = 3
    /// One song, bounded like an offline download (`OfflineAudio`'s 2 GB):
    /// generous for a long lossless or spatial track, finite against a
    /// server streaming forever into the cache directory.
    static let maximumBytes: Int64 = 2_000_000_000

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        // A server silent this long will not send the file.
        configuration.timeoutIntervalForRequest = StreamAttempts.noDataTimeout
        return URLSession(configuration: configuration)
    }()

    private static var directory: URL {
        let url = CodaDirectories.caches("WholeFilePlayback")
        return url
    }

    static func fetch(_ url: URL) async throws -> URL {
        if ContentDecryption.isEncrypted(url) {
            return try await ContentDecryption.playable(url)
        }
        var request = URLRequest(url: url)
        request.setValue(CustomAudioSource.lxUserAgent, forHTTPHeaderField: "User-Agent")
        let temporary: URL
        let response: URLResponse
        do {
            (temporary, response) = try await CappedDownload.file(request, session: session, limit: maximumBytes)
        } catch is CappedDownload.TooLarge {
            throw Failure.tooLarge
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw Failure.status(http.statusCode)
        }
        let header = try audioHeader(of: temporary)
        guard let fileExtension = fileExtension(header: header) ?? knownExtension(url) else {
            throw Failure.unknownFormat(header.prefix(12).map { String(format: "%02x", $0) }.joined(),
                                        (response as? HTTPURLResponse)?.mimeType ?? "?")
        }
        prune()
        let destination = directory.appendingPathComponent("\(UUID().uuidString).\(fileExtension)")
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    enum Failure: LocalizedError {
        case status(Int)
        case unknownFormat(String, String)
        case tooLarge

        var errorDescription: String? {
            switch self {
            case .status(let code): return String(localized: "下载失败（HTTP \(code)）")
            case .unknownFormat(let header, let type): return String(localized: "无法识别的文件格式（\(header)，\(type)）")
            case .tooLarge: return String(localized: "文件过大，已停止下载")
            }
        }
    }

    /// The first bytes of the audio itself: an ID3 tag in front (common on
    /// FLAC and MP3 files from QQ Music) is looked past.
    static func audioHeader(of file: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let start = try handle.read(upToCount: 12) ?? Data()
        guard let tagEnd = AudioContainer.id3End([UInt8](start)) else { return start }
        try handle.seek(toOffset: UInt64(tagEnd))
        let inner = try handle.read(upToCount: 12) ?? Data()
        return AudioContainer.sniff(inner) == nil ? start : inner
    }

    /// The container the first bytes announce.
    static func fileExtension(header: Data) -> String? {
        AudioContainer.sniff(header)?.fileExtension
    }

    private static func knownExtension(_ url: URL) -> String? {
        let value = url.pathExtension.lowercased()
        return ["mp3", "m4a", "mp4", "aac", "flac", "ogg", "wav"].contains(value) ? value : nil
    }

    private static func prune() {
        let manager = FileManager.default
        guard let files = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let sorted = files.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
        for file in sorted.dropFirst(kept - 1) { try? manager.removeItem(at: file) }
    }
}

/// Downloads with a hard size bound, checked before the body lands: the
/// declared length (`Content-Length`, via `expectedContentLength`) is
/// rejected up front and the transfer is cancelled the moment the bytes
/// actually received pass the limit, so a lying or silent server cannot
/// fill memory or disk. Shared by the whole-file player download, the
/// queue prefetcher, cover art and LX script requests.
enum CappedDownload {
    struct TooLarge: Error {}

    /// To a temporary file on `session`, like `URLSession.download(for:)`;
    /// the caller owns (and removes) the file.
    static func file(_ request: URLRequest, session: URLSession, limit: Int64) async throws -> (URL, URLResponse) {
        let progress = FileProgress(limit: limit)
        let (temporary, response): (URL, URLResponse)
        do {
            (temporary, response) = try await session.download(for: request, delegate: progress)
        } catch {
            if progress.exceeded { throw TooLarge() }
            throw error
        }
        // The delegate sees every chunk, but a body that arrives without a
        // progress callback is still checked before the caller reads it.
        let size = Int64((try? temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        guard response.expectedContentLength <= limit, size <= limit else {
            try? FileManager.default.removeItem(at: temporary)
            throw TooLarge()
        }
        return (temporary, response)
    }

    private final class FileProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let limit: Int64
        private let lock = NSLock()
        private var overLimit = false
        var exceeded: Bool { lock.withLock { overLimit } }

        init(limit: Int64) { self.limit = limit; super.init() }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            // totalBytesExpectedToWrite is the declared Content-Length when
            // the server sent one (-1 otherwise): reject before the body.
            guard totalBytesExpectedToWrite > limit || totalBytesWritten > limit else { return }
            lock.withLock { overLimit = true }
            downloadTask.cancel()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {}
    }

    /// Into memory on a session built from `configuration` (LX script
    /// requests, whose POST bodies a download task would not carry). The
    /// returned task is not resumed: the caller registers it for
    /// cancellation first, then resumes it. `completion` runs once.
    static func startData(_ request: URLRequest, configuration: URLSessionConfiguration, limit: Int,
                          completion: @escaping (Result<(Data, URLResponse), Error>) -> Void) -> URLSessionTask {
        var session: URLSession?
        let collector = DataCollector(limit: limit) { result in
            session?.invalidateAndCancel()
            completion(result)
        }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let created = URLSession(configuration: configuration, delegate: collector, delegateQueue: queue)
        session = created
        return created.dataTask(with: request)
    }

    private final class DataCollector: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let limit: Int
        private let finish: (Result<(Data, URLResponse), Error>) -> Void
        private var data = Data()
        private var response: URLResponse?
        private var finished = false

        init(limit: Int, finish: @escaping (Result<(Data, URLResponse), Error>) -> Void) {
            self.limit = limit
            self.finish = finish
            super.init()
        }

        private func complete(_ result: Result<(Data, URLResponse), Error>) {
            guard !finished else { return }
            finished = true
            finish(result)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                        didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            self.response = response
            if response.expectedContentLength > Int64(limit) {
                complete(.failure(TooLarge()))
                completionHandler(.cancel)
            } else {
                if response.expectedContentLength > 0 {
                    data.reserveCapacity(min(Int(response.expectedContentLength), limit))
                }
                completionHandler(.allow)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
            guard chunk.count <= limit - data.count else {
                complete(.failure(TooLarge()))
                dataTask.cancel()
                return
            }
            data.append(chunk)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                complete(.failure(error))
            } else if let response {
                complete(.success((data, response)))
            } else {
                complete(.failure(URLError(.badServerResponse)))
            }
        }
    }
}

extension CappedDownload {
    /// Thrown by `PausableFile.run()` when `pause()` stopped the transfer;
    /// the bytes already received are kept as resume data for the next run.
    struct Paused: Error {}

    /// One file transfer that can pause and resume instead of restarting:
    /// pausing cancels the task producing resume data (the server must
    /// support byte ranges; without resume data the next run starts over),
    /// and running again continues from where it stopped. Repeated pauses
    /// accumulate — each resume data covers everything received so far.
    /// The size cap applies as in `file(_:session:limit:)`.
    final class PausableFile: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let request: URLRequest
        private let session: URLSession
        private let limit: Int64
        private let lock = NSLock()
        private var task: URLSessionDownloadTask?
        private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
        private var resumeData: Data?
        private var downloadedFile: URL?
        private var response: URLResponse?
        private var overLimit = false
        private var pausing = false
        private var cancelling = false
        private var runID = 0
        private var pauseDataReceived = false
        private var pauseCompleted = false

        init(request: URLRequest, session: URLSession, limit: Int64) {
            self.request = request
            self.session = session
            self.limit = limit
            super.init()
        }

        var hasResumeData: Bool { lock.withLock { resumeData != nil } }

        func run() async throws -> (URL, URLResponse) {
            if Task.isCancelled { throw CancellationError() }
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<(URL, URLResponse), Error>) in
                    lock.lock()
                    self.continuation = continuation
                    overLimit = false
                    pausing = false
                    cancelling = false
                    pauseDataReceived = false
                    pauseCompleted = false
                    runID += 1
                    downloadedFile = nil
                    response = nil
                    let task: URLSessionDownloadTask
                    if let resumeData {
                        task = session.downloadTask(withResumeData: resumeData)
                        self.resumeData = nil
                    } else {
                        task = session.downloadTask(with: request)
                    }
                    task.delegate = self
                    // Prefetch yields to the song that is playing.
                    task.taskPriority = URLSessionTask.lowPriority
                    self.task = task
                    lock.unlock()
                    task.resume()
                }
            } onCancel: {
                cancel()
            }
        }

        /// Stops the transfer, keeping resume data; `run()` throws `Paused`.
        /// No-op when nothing is running.
        func pause() {
            lock.lock()
            guard let task, continuation != nil, !pausing, !cancelling else { lock.unlock(); return }
            pausing = true
            let pausingRun = runID
            lock.unlock()
            task.cancel(byProducingResumeData: { [weak self] data in
                guard let self else { return }
                self.lock.lock()
                // Only this run's pause counts: a late callback from a
                // transfer that already finished must not seed the next run.
                guard self.pausing, self.runID == pausingRun else { self.lock.unlock(); return }
                if let data { self.resumeData = data }
                self.pauseDataReceived = true
                let completed = self.pauseCompleted
                self.lock.unlock()
                // `run()` throws only once the resume data is in hand, so a
                // release cannot restart the transfer from the beginning.
                if completed { self.finish(.failure(Paused())) }
            })
        }

        private func cancel() {
            lock.lock()
            guard let task, continuation != nil else { lock.unlock(); return }
            cancelling = true
            lock.unlock()
            task.cancel()
        }

        private func finish(_ result: Result<(URL, URLResponse), Error>) {
            lock.lock()
            let continuation = self.continuation
            self.continuation = nil
            task = nil
            lock.unlock()
            continuation?.resume(with: result)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            // On a resumed transfer the expected count is what remains, so
            // the cap is also checked against the finished file in `run`'s
            // completion path below.
            guard totalBytesExpectedToWrite > limit || totalBytesWritten > limit else { return }
            lock.withLock { overLimit = true }
            downloadTask.cancel()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            // The temporary file is deleted when this returns; move it out.
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
            try? FileManager.default.moveItem(at: location, to: destination)
            lock.lock()
            downloadedFile = destination
            response = downloadTask.response
            lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            lock.lock()
            let wasPausing = pausing
            let wasCancelling = cancelling
            let exceeded = overLimit
            let file = downloadedFile
            let response = self.response ?? task.response
            // A failed resume hands back fresh resume data; keep it so the
            // next run still continues instead of restarting.
            if let data = (error as NSError?)?.userInfo[NSURLErrorDownloadTaskResumeData] as? Data {
                resumeData = data
            }
            lock.unlock()
            if wasPausing {
                if let file { try? FileManager.default.removeItem(at: file) }
                lock.lock()
                pauseCompleted = true
                let dataReceived = pauseDataReceived
                lock.unlock()
                if dataReceived { finish(.failure(Paused())) }
                return
            }
            if exceeded {
                if let file { try? FileManager.default.removeItem(at: file) }
                finish(.failure(TooLarge()))
                return
            }
            if let error {
                if let file { try? FileManager.default.removeItem(at: file) }
                finish(.failure(wasCancelling ? CancellationError() : error))
                return
            }
            guard let file, let response else {
                finish(.failure(URLError(.badServerResponse)))
                return
            }
            let size = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            guard size <= limit else {
                try? FileManager.default.removeItem(at: file)
                finish(.failure(TooLarge()))
                return
            }
            finish(.success((file, response)))
        }
    }
}
