import OrcaCore
import UIKit

/// Shares a workspace file (files/share): copies it off the desktop in `files.readChunk` pieces, then hands it to the
/// share sheet. `fallbackText` is shared as the file when the host is too old to read
/// files in chunks but the preview already holds the text.
@MainActor
enum FileShare {
  static func share(
    session: HostSession, worktreeId: String, path: String, artifact: ResolvedPath.Grant? = nil,
    fallbackText: String? = nil, from presenter: UIViewController, source: (any UIPopoverPresentationControllerSourceItem)?
  ) {
    guard !isPreparing else { return }
    isPreparing = true
    let name = (path as NSString).lastPathComponent
    let progress = ShareProgress()
    let api = session.api
    let host = session.host.id
    let task = Task {
      defer { isPreparing = false }
      do {
        let file: URL
        do {
          file = try await FileDownloads.shared.file(api, host: host, worktreeId: worktreeId, path: path, artifact: artifact) { read, total in
            let text = String(
              format: String(localized: "files.fileMediaPreview.downloading", defaultValue: "Downloading %1$@ of %2$@"),
              byteText(read), byteText(total))
            Task { @MainActor in progress.message = text }
          }
        } catch let error as RPCError where isMethodUnavailable(error) {
          guard let fallbackText else { throw ShareFailure.hostOutdated }
          let folder = FileManager.default.temporaryDirectory.appending(path: "share-" + UUID().uuidString, directoryHint: .isDirectory)
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
          file = folder.appending(path: name.isEmpty ? "file" : name)
          try Data(fallbackText.utf8).write(to: file)
        }
        try Task.checkCancellation()
        await progress.close()
        offer(file, name: name, from: presenter, source: source)
      } catch is CancellationError {
        await progress.close()
      } catch {
        await progress.close()
        guard !Task.isCancelled else { return }
        let message: String
        switch error {
        case ShareFailure.hostOutdated:
          message = String(
            localized: "files.fileExplorerRowActions.shareHostOutdated",
            defaultValue: "Update Orca where this workspace runs to share files")
        case FileDownloadError.tooLarge:
          message = String(
            localized: "files.fileExplorerRowActions.shareTooLarge",
            defaultValue: "Files larger than 256 MB can’t be shared from the phone")
        default:
          message = (error as? RPCError)?.message ?? error.localizedDescription
        }
        say(message, name: name, from: presenter) {
          share(
            session: session, worktreeId: worktreeId, path: path, artifact: artifact, fallbackText: fallbackText,
            from: presenter, source: source)
        }
      }
    }
    progress.show(from: presenter) { task.cancel() }
  }

  private static var isPreparing = false

  /// The share sheet. The file outlives it: an app that failed to take it can be tried again without another download.
  private static func offer(
    _ file: URL, name: String, from presenter: UIViewController, source: (any UIPopoverPresentationControllerSourceItem)?
  ) {
    let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
    sheet.popoverPresentationController?.sourceItem = source ?? presenter.view
    sheet.completionWithItemsHandler = { _, completed, _, error in
      guard !completed, let error, (error as? CocoaError)?.code != .userCancelled else { return }
      say(error.localizedDescription, name: name, from: presenter) { offer(file, name: name, from: presenter, source: source) }
    }
    presenter.present(sheet, animated: true)
  }

  private static func say(_ message: String, name: String, from presenter: UIViewController, retry: @escaping () -> Void) {
    let alert = UIAlertController(
      title: String(
        format: String(localized: "files.fileExplorerRowActions.shareFailed", defaultValue: "Couldn't share %1$@"), name),
      message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel))
    alert.addAction(
      UIAlertAction(title: String(localized: "common.retry", defaultValue: "Retry"), style: .default) { _ in retry() })
    presenter.present(alert, animated: true)
  }

  private enum ShareFailure: Error { case hostOutdated }

  /// mobile-method-unavailable.ts: the host doesn't let phones call this method.
  nonisolated static func isMethodUnavailable(_ error: RPCError) -> Bool {
    error.code == "forbidden" || error.code == "method_not_found"
      || error.message.contains("not available to mobile clients")
  }

  /// formatPreviewByteLength in mobile-file-preview-response.ts.
  nonisolated static func byteText(_ bytes: Int) -> String {
    if bytes < 1024 {
      return String(format: String(localized: "files.filePreviewResponse.bytes", defaultValue: "%1$@ B"), "\(bytes)")
    }
    if (Double(bytes) / 1024).rounded() < 1024 {
      return String(
        format: String(localized: "files.filePreviewResponse.kilobytes", defaultValue: "%1$@ KB"),
        "\(Int((Double(bytes) / 1024).rounded()))")
    }
    return String(
      format: String(localized: "files.filePreviewResponse.megabytes", defaultValue: "%1$@ MB"),
      String(format: "%.1f", Double(bytes) / (1024 * 1024)))
  }
}

/// "Preparing file…", for a download that takes long enough to say so: a file already here goes straight to the sheet.
@MainActor
private final class ShareProgress {
  private let alert = UIAlertController(
    title: String(localized: "files.fileShare.preparing", defaultValue: "Preparing file..."), message: nil, preferredStyle: .alert)
  private var isClosed = false
  private var arriving: Task<Void, Never>?

  var message: String? {
    get { alert.message }
    set { alert.message = newValue }
  }

  func show(from presenter: UIViewController, onCancel: @escaping () -> Void) {
    alert.addAction(UIAlertAction(title: String(localized: "common.cancel", defaultValue: "Cancel"), style: .cancel) { _ in onCancel() })
    arriving = Task { [weak presenter] in
      try? await Task.sleep(for: .milliseconds(300))
      // Where it can't appear, its completion would never come, and closing would wait forever.
      guard !isClosed, let presenter, presenter.viewIfLoaded?.window != nil, presenter.presentedViewController == nil else { return }
      // Dismissed while it still arrives, it would stay: closing waits for it.
      await withCheckedContinuation { done in presenter.present(alert, animated: true) { done.resume() } }
    }
  }

  func close() async {
    isClosed = true
    await arriving?.value
    guard alert.presentingViewController != nil, !alert.isBeingDismissed else { return }
    await withCheckedContinuation { done in alert.dismiss(animated: true) { done.resume() } }
  }
}
