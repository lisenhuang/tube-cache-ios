import Foundation
import os

enum TransferStage: Sendable, Equatable {
    case downloading, audio, merging, saving, retrying

    var title: String {
        switch self {
        case .downloading: "Downloading"
        case .audio: "Downloading audio"
        case .merging: "Combining tracks"
        case .saving: "Saving to library"
        case .retrying: "Trying another source"
        }
    }

    var canPause: Bool { self == .downloading || self == .audio }
}

typealias ReportProgress = @Sendable (TransferStage, Double) -> Void

/// URLSession delivers progress on its delegate queue. Keep suspend/resume balanced
/// even when the user pauses between two byte ranges or just before a new track.
final class TransferControl: Sendable {
    private struct State: Sendable {
        var task: URLSessionTask?
        var paused = false
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    func setPaused(_ paused: Bool) {
        state.withLock {
            guard $0.paused != paused else { return }
            $0.paused = paused
            if paused { $0.task?.suspend() } else { $0.task?.resume() }
        }
    }

    fileprivate func bind(_ task: URLSessionTask?) {
        state.withLock {
            guard $0.task !== task else { return }
            $0.task = task
            if $0.paused { task?.suspend() }
        }
    }

    fileprivate func wait() async throws {
        while state.withLock({ $0.paused }) { try await Task.sleep(for: .milliseconds(100)) }
        try Task.checkCancellation()
    }
}

private final class Meter: NSObject, URLSessionDownloadDelegate {
    let control: TransferControl
    let update: @Sendable (Int64, Int64) -> Void
    private let last = OSAllocatedUnfairLock(initialState: -1.0)

    init(control: TransferControl, update: @escaping @Sendable (Int64, Int64) -> Void) {
        self.control = control
        self.update = update
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        control.bind(downloadTask)
        let now = Date.timeIntervalSinceReferenceDate
        let shouldReport = last.withLock { previous in
            guard now - previous > 0.1 else { return false }
            previous = now
            return true
        }
        if shouldReport { update(totalBytesWritten, totalBytesExpectedToWrite) }
    }

    // The async download API returns ownership of the temporary file to its caller.
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {}
}

enum Transfer {
    static func write(_ stream: Stream, to file: URL, session: URLSession, control: TransferControl,
                      progress: @escaping @Sendable (Double) -> Void) async throws {
        try Data().write(to: file)
        let output = try FileHandle(forWritingTo: file)
        defer { try? output.close() }
        var offset: Int64 = 0
        var total = stream.length
        var retries = 0
        repeat {
            try await control.wait()
            let start = offset
            let knownSize = total
            var request = URLRequest(url: stream.url)
            request.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            let end = min(start + 5 * 1024 * 1024, total ?? Int64.max) - 1
            request.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            let meter = Meter(control: control) { count, expected in
                // The expected count can describe one range rather than the whole asset.
                let size = knownSize ?? stream.estimate ?? (expected < end - start + 1 ? expected : 0)
                if size > 0 { progress(min(0.99, Double(start + count) / Double(size))) }
            }
            defer { control.bind(nil) }
            let chunk: URL
            let response: URLResponse
            do {
                (chunk, response) = try await session.download(for: request, delegate: meter)
            } catch let error as URLError where retries < 2 && [.timedOut, .networkConnectionLost].contains(error.code) {
                retries += 1
                try await Task.sleep(for: .seconds(retries))
                continue
            }
            defer { try? FileManager.default.removeItem(at: chunk) }
            try await control.wait()
            guard let http = response as? HTTPURLResponse else { throw TubeError.network }
            switch http.statusCode {
            case 401, 403, 404, 410: throw TubeError.expired
            case 206:
                guard let range = http.value(forHTTPHeaderField: "Content-Range"),
                      let match = range.wholeMatch(of: /bytes (\d+)-(\d+)\/(\d+)/),
                      Int64(match.1) == start, let last = Int64(match.2), last >= start, last <= end,
                      let size = Int64(match.3), size > last, size <= 1_000_000_000_000,
                      total == nil || total == size, try chunk.byteCount == last - start + 1
                else { throw TubeError.incomplete }
                total = size
            case 200:
                let size = try chunk.byteCount
                guard offset == 0, size > 0, total == nil || total == size else { throw TubeError.incomplete }
                total = size
            default: throw TubeError.http(http.statusCode)
            }
            let input = try FileHandle(forReadingFrom: chunk)
            defer { try? input.close() }
            while let buffer = try input.read(upToCount: 512 * 1024), !buffer.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: buffer)
                offset += Int64(buffer.count)
            }
            if let total { progress(min(1, Double(offset) / Double(total))) }
            retries = 0
        } while offset < (total ?? Int64.max)
        guard offset > 0, offset == total else { throw TubeError.incomplete }
        progress(1)
    }
}

extension URL {
    var byteCount: Int64 {
        get throws { Int64(try resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    }
}
