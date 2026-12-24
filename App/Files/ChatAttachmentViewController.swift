import OrcaCore
import QuickLook
import UIKit
import UniformTypeIdentifiers

/// A file a chat message attached, read from where Orca keeps it (files/attachments/MobileChatAttachmentPreview.tsx):
/// text and Markdown in the app's own views, pictures, PDFs and media in Quick Look.
final class ChatAttachmentViewController: UIViewController, QLPreviewControllerDataSource {
  private static let maxBytes = 32 * 1024 * 1024
  /// Past this a text file is Quick Look's to page through.
  private static let maxTextBytes = 2 * 1024 * 1024
  private let api: HostAPI
  private let path: String
  private let name: String
  private var file: URL?
  private var text: String?
  private var loading: Task<Void, Never>?

  init(api: HostAPI, path: String) {
    self.api = api
    self.path = path
    name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    super.init(nibName: nil, bundle: nil)
    title =
      ChatAttachmentReferences.name(path) ?? String(localized: "chat.textAttachmentPreview.pastedText", defaultValue: "Pasted text")
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit {
    loading?.cancel()
    if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgBase
    navigationItem.largeTitleDisplayMode = .never
    load()
  }

  private func load() {
    var waiting = UIContentUnavailableConfiguration.loading()
    waiting.text = String(localized: "chat.attachmentPreview.loading", defaultValue: "Loading attachment…")
    contentUnavailableConfiguration = waiting
    loading?.cancel()
    loading = Task { [weak self, api, path] in
      do {
        let data = try await api.readStoredAttachmentInRanges(path, maxBytes: Self.maxBytes)
        guard !Task.isCancelled, let self else { return }
        guard let data else {
          return say(String(localized: "chat.attachmentPreview.tooLarge", defaultValue: "This file is too large to preview."))
        }
        try show(data)
      } catch let error as RPCError where ["method_not_found", "forbidden"].contains(error.code) {
        self?.say(
          String(localized: "chat.textAttachmentPreview.hostUpdateFeature", defaultValue: "Text attachments need a newer version."))
      } catch is ConnectionError {
        guard !Task.isCancelled else { return }
        self?.say(
          String(
            localized: "chat.textAttachmentPreview.connectionChanged", defaultValue: "Connection changed. Retry to reopen the attachment."),
          retries: true)
      } catch {
        guard !Task.isCancelled else { return }
        self?.say(
          String(localized: "chat.textAttachmentPreview.openFailed", defaultValue: "Unable to open attachment. Try again."), retries: true)
      }
    }
  }

  private func show(_ data: Data) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name)
    try data.write(to: file)
    self.file = file
    contentUnavailableConfiguration = nil
    navigationItem.subtitle = FileShare.byteText(data.count)
    let share = UIBarButtonItem(image: Lucide.share.image(size: 20), primaryAction: nil)
    share.accessibilityLabel = String(localized: "files.fileShare.share", defaultValue: "Share")
    share.primaryAction = UIAction(image: Lucide.share.image(size: 20)) { [weak self, weak share] _ in
      let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      sheet.popoverPresentationController?.barButtonItem = share
      self?.present(sheet, animated: true)
    }
    navigationItem.rightBarButtonItems = [share]

    let type = UTType(filenameExtension: file.pathExtension)
    let isPicture = type.map { $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent) || $0.conforms(to: .pdf) } ?? false
    if !isPicture, data.count <= Self.maxTextBytes, !data.contains(0), let text = String(data: data, encoding: .utf8) {
      show(text)
    } else if QLPreviewController.canPreview(file as NSURL) {
      let preview = QLPreviewController()
      preview.dataSource = self
      addChild(preview)
      preview.view.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(preview.view)
      // Under the bars its own controls would cover the way back.
      let room = view.safeAreaLayoutGuide
      NSLayoutConstraint.activate([
        preview.view.topAnchor.constraint(equalTo: room.topAnchor), preview.view.bottomAnchor.constraint(equalTo: room.bottomAnchor),
        preview.view.leadingAnchor.constraint(equalTo: room.leadingAnchor), preview.view.trailingAnchor.constraint(equalTo: room.trailingAnchor),
      ])
      preview.didMove(toParent: self)
    } else {
      say(
        String(
          format: String(
            localized: "chat.attachmentPreview.openOnComputer",
            defaultValue: "This file type can't be previewed on the phone. Open %1$@ on your computer."), name))
    }
  }

  private func show(_ text: String) {
    self.text = text
    let copy = UIBarButtonItem(
      image: Lucide.copy.image(size: 20),
      primaryAction: UIAction(image: Lucide.copy.image(size: 20)) { _ in
        UIPasteboard.general.string = text
        Haptics.select()
      })
    copy.accessibilityLabel = String(localized: "common.copy", defaultValue: "Copy")
    navigationItem.rightBarButtonItems?.append(copy)
    let short = text.count < 400_000
    if short, FileMarkdownView.isMarkdown(name) {
      let page = FileMarkdownView()
      page.showMarkdown(text)
      return place(page)
    }
    if short, let language = FileMarkdownView.language(for: name) {
      let page = FileMarkdownView()
      page.showCode(text, language: language)
      return place(page)
    }
    let field = UITextView()
    field.isEditable = false
    field.alwaysBounceVertical = true
    field.backgroundColor = .clear
    field.font = Typography.mono(13)
    field.textColor = Palette.textPrimary
    field.textContainerInset = UIEdgeInsets(top: Spacing.lg, left: Spacing.md, bottom: Spacing.lg, right: Spacing.md)
    field.text = text
    place(field)
  }

  private func place(_ page: UIView) {
    page.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(page)
    page.pin(to: view)
  }

  private func say(_ message: String, retries: Bool = false) {
    var configuration = UIContentUnavailableConfiguration.empty()
    configuration.image = Lucide.file.image(size: 32)
    configuration.text = title
    configuration.secondaryText = message
    if retries {
      var button = UIButton.Configuration.glass()
      button.title = String(localized: "common.retry", defaultValue: "Retry")
      configuration.button = button
      configuration.buttonProperties.primaryAction = UIAction { [weak self] _ in self?.load() }
    }
    contentUnavailableConfiguration = configuration
  }

  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { file == nil ? 0 : 1 }

  func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
    (file ?? URL(fileURLWithPath: "/")) as NSURL
  }
}
