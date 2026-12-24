import Foundation

/// Whether anything answers at a host's address, asked apart from the app's own session (host-reachability.ts).
public enum HostReachability {
  public static func probe(_ endpoint: String, timeout: Duration = .seconds(4)) async -> Bool {
    guard let url = URL(string: endpoint), ["ws", "wss"].contains(url.scheme?.lowercased()), url.host != nil else { return false }
    let result = OnceResult<Bool>()
    let session = URLSession(configuration: .ephemeral, delegate: Watcher(result), delegateQueue: nil)
    let task = session.webSocketTask(with: url)
    task.resume()
    let deadline = Task {
      try? await Task.sleep(for: timeout)
      result.resolve(.success(false))
    }
    defer {
      deadline.cancel()
      session.invalidateAndCancel()
    }
    return (try? await withCheckedThrowingContinuation { result.attach($0) }) ?? false
  }

  private final class Watcher: NSObject, URLSessionWebSocketDelegate {
    private let result: OnceResult<Bool>
    init(_ result: OnceResult<Bool>) { self.result = result }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
      result.resolve(.success(true))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      result.resolve(.success(false))
    }
  }
}
