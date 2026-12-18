import Foundation

/// One streamed download into a file, cancelled the moment it passes its size limit or answers an error status.
final class CappedDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let session: URLSession
    private let destination: URL
    private let maxBytes: Int64
    private let guardRedirects: RedirectGuard
    private let lock = NSLock()
    private var handle: FileHandle?
    private var written: Int64 = 0
    private var failure: Error?
    private var continuation: CheckedContinuation<Void, Error>?

    init(session: URLSession, destination: URL, maxBytes: Int64, allowLoopbackHttp: Bool) {
        self.session = session
        self.destination = destination
        self.maxBytes = maxBytes
        guardRedirects = RedirectGuard(allowLoopbackHttp)
    }

    func run(_ request: URLRequest) async throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        handle = try FileHandle(forWritingTo: destination)
        let task = session.dataTask(with: request)
        task.delegate = self
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if !(200...299).contains(status) {
            fail(NativeUpdateError(ErrorCodes.downloadError, "Download answered HTTP \(status)"))
            completionHandler(.cancel)
        } else if response.expectedContentLength > maxBytes {
            fail(NativeUpdateError(ErrorCodes.downloadError, "Bundle exceeds the size limit"))
            completionHandler(.cancel)
        } else {
            completionHandler(.allow)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard failure == nil else { return }
        written += Int64(data.count)
        if written > maxBytes {
            failure = NativeUpdateError(ErrorCodes.downloadError, "Bundle exceeds the size limit")
            dataTask.cancel()
            return
        }
        do {
            try handle?.write(contentsOf: data)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guardRedirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request,
                                  completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let outcome = failure ?? error
        let waiting = continuation
        continuation = nil
        try? handle?.close()
        handle = nil
        lock.unlock()
        if let outcome { waiting?.resume(throwing: outcome) } else { waiting?.resume() }
    }

    private func fail(_ error: Error) {
        lock.lock()
        if failure == nil { failure = error }
        lock.unlock()
    }
}
