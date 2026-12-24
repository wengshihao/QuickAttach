import Foundation

/// A short-lived, cookie-free session per request. The completion callback
/// consumes the temporary file synchronously on a serial background queue.
final class UpdateDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
  private let limit: Int64
  private let progress: (Int64) -> Void
  private let complete: (Result<URL, Error>) -> Void
  private var delivered = false
  private var last = -1
  private let session: URLSession

  init(
    limit: Int, progress: @escaping (Int64) -> Void = { _ in },
    complete: @escaping (Result<URL, Error>) -> Void
  ) {
    self.limit = Int64(limit)
    self.progress = progress
    self.complete = complete
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 150
    config.httpAdditionalHeaders = ["User-Agent": "QuickAttach"]
    session = URLSession(configuration: config)
    super.init()
  }

  static func allowed(_ url: URL?) -> Bool {
    guard let url, url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443, let host = url.host?.lowercased()
    else { return false }
    return ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
      .contains(host)
  }

  func fetch(_ url: URL) {
    precondition(Self.allowed(url))
    let task = session.downloadTask(with: url)
    task.delegate = self
    task.resume()
  }
  func cancel() { session.invalidateAndCancel() }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(Self.allowed(request.url) ? request : nil)
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didWriteData bytesWritten: Int64, totalBytesWritten bytes: Int64,
    totalBytesExpectedToWrite expected: Int64
  ) {
    guard expected <= limit, bytes <= limit else {
      downloadTask.cancel()
      return
    }
    let percent = Int(100 * bytes / limit)
    if percent != last {
      last = percent
      progress(bytes)
    }
  }

  func urlSession(
    _ session: URLSession, downloadTask: URLSessionDownloadTask,
    didFinishDownloadingTo url: URL
  ) {
    delivered = true
    guard let response = downloadTask.response as? HTTPURLResponse,
      Self.allowed(response.url), response.statusCode == 200,
      downloadTask.countOfBytesReceived <= limit
    else {
      let missing = (downloadTask.response as? HTTPURLResponse)?.statusCode == 404
      complete(.failure(missing ? UpdateFailure.missing : UpdateFailure.connection))
      return
    }
    complete(.success(url))
  }
  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    session.finishTasksAndInvalidate()
    if !delivered { complete(.failure(UpdateFailure.connection)) }
  }
}
