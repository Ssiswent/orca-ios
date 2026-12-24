import AVFoundation
import ImageIO
import OrcaCore
import UIKit
import UniformTypeIdentifiers

/// Turns what the user pastes, drops or picks into attachments. Every source ends up here.
enum AttachmentIntake {
  /// Why something picked can't go.
  enum Failure: Error, Equatable {
    case unreadable
    case overLimit(name: String)
    case imageTooLarge

    var words: String {
      switch self {
      case .unreadable: String(localized: "chat.fileAttachment.attachFailed", defaultValue: "Couldn't attach that file")
      case .overLimit(let name):
        String(
          format: String(localized: "chat.fileAttachment.overLimit", defaultValue: "%1$@ is over %2$@ MB"),
          name.isEmpty ? String(localized: "chat.fileAttachment.thatFile", defaultValue: "That file") : name,
          "\(AttachmentLimits.maxFileBytes / 1024 / 1024)")
      case .imageTooLarge: String(localized: "chat.useImageUpload.imageTooLarge", defaultValue: "Image too large to attach")
      }
    }
  }

  /// What was read, and the first thing that couldn't be.
  struct Loaded: Sendable {
    var attachments: [OutgoingAttachment] = []
    var failure: Failure?

    mutating func add(_ read: Result<[OutgoingAttachment], Failure>) {
      switch read {
      case .success(let more): attachments += more
      case .failure(let reason): failure = failure ?? reason
      }
    }
  }

  static func read(files: [URL]) -> Loaded {
    files.reduce(into: Loaded()) { loaded, file in loaded.add(read(file: file)) }
  }
  /// At or past either bound, pasted text becomes a file instead of flooding the composer.
  static let longTextCharacters = 2000
  static let longTextLines = 15

  static func shouldPromotePastedText(_ text: String) -> Bool {
    text.count >= longTextCharacters || text.split(separator: "\n", omittingEmptySubsequences: false).count > longTextLines
  }

  /// Whether any provider carries a file or an image, decided without reading the pasteboard's contents.
  static func canAttach(_ providers: [NSItemProvider]) -> Bool {
    providers.contains { transferType(for: $0) != nil }
  }

  /// The type to load a provider as, or nil when it is text and belongs in the editor.
  static func transferType(for provider: NSItemProvider) -> UTType? {
    let types = provider.registeredContentTypes
    if let image = types.first(where: { $0.conforms(to: .image) }) {
      return image
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      return .image
    }
    // Safari selections and copied links are text, whatever else rides along.
    if types.contains(where: { $0.conforms(to: .webArchive) }) {
      return nil
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      return .fileURL
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
      return nil
    }
    // UIKit synthesises RTF beside copied HTML; without these exclusions a copied paragraph would arrive as a file.
    return types.first { type in
      !type.conforms(to: .directory) && !type.conforms(to: .url) && !type.conforms(to: .text)
        && !type.conforms(to: .rtf) && !type.conforms(to: .rtfd) && !type.conforms(to: .flatRTFD)
        && !type.conforms(to: .webArchive) && type.conforms(to: .data)
    }
  }

  /// Loads every attachable provider, keeping pasteboard order.
  static func load(_ providers: [NSItemProvider]) async -> Loaded {
    var loaded: [(Int, Result<[OutgoingAttachment], Failure>)] = []
    await withTaskGroup(of: (Int, Result<[OutgoingAttachment], Failure>).self) { group in
      for (index, provider) in providers.enumerated() {
        guard let type = transferType(for: provider) else {
          continue
        }
        group.addTask {
          (index, await load(provider, as: type))
        }
      }
      for await read in group { loaded.append(read) }
    }
    return loaded.sorted { $0.0 < $1.0 }.reduce(into: Loaded()) { $0.add($1.1) }
  }

  private static func load(_ provider: NSItemProvider, as type: UTType) async -> Result<[OutgoingAttachment], Failure> {
    if type == .fileURL {
      let url: URL? = await withCheckedContinuation { continuation in
        _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
          continuation.resume(returning: object as? URL)
        }
      }
      return url.map { read(file: $0, suggestedName: provider.suggestedName) } ?? .failure(.unreadable)
    }
    return await withCheckedContinuation { continuation in
      // The URL handed over is only valid inside this callback, so the bytes are read here.
      provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
        continuation.resume(returning: url.map { read(file: $0, suggestedName: provider.suggestedName, type: type) } ?? .failure(.unreadable))
      }
    }
  }

  static func read(file url: URL, suggestedName: String? = nil, type: UTType? = nil) -> Result<[OutgoingAttachment], Failure> {
    let scoped = url.startAccessingSecurityScopedResource()
    defer {
      if scoped {
        url.stopAccessingSecurityScopedResource()
      }
    }
    var isDirectory: ObjCBool = false
    guard
      FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
      let data = try? Data(contentsOf: url, options: .mappedIfSafe)
    else {
      return .failure(.unreadable)
    }
    guard data.count <= AttachmentLimits.maxFileBytes else { return .failure(.overLimit(name: suggestedName ?? url.lastPathComponent)) }
    let resolved = type ?? UTType(filenameExtension: url.pathExtension) ?? .data
    var name = suggestedName ?? url.lastPathComponent
    if (name as NSString).pathExtension.isEmpty {
      let fileExtension = url.pathExtension.isEmpty ? resolved.preferredFilenameExtension : url.pathExtension
      if let fileExtension, !fileExtension.isEmpty {
        name += "." + fileExtension
      }
    }
    if resolved.conforms(to: .image) || UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true {
      return images(data, name: name)
    }
    return .success([OutgoingAttachment(kind: .file, name: name, data: data)])
  }

  /// An image to attach, a tall screenshot in overlapping pieces its text can still be read in.
  static func images(_ data: Data, name: String) -> Result<[OutgoingAttachment], Failure> {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let size = pixelSize(source) else { return .failure(.unreadable) }
    guard let tiles = LongImageTiles.rects(for: size), size.width * size.height <= 100_000_000 else { return .failure(.imageTooLarge) }
    guard tiles.count > 1 else { return image(data, name: name).map { .success([$0]) } ?? .failure(.unreadable) }
    guard tiles.count <= AttachmentLimits.maxImagesPerMessage else { return .failure(.imageTooLarge) }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
    ]
    guard let whole = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .failure(.unreadable) }
    let base = (name as NSString).deletingPathExtension
    var pieces: [OutgoingAttachment] = []
    for (index, tile) in tiles.enumerated() {
      guard let piece = whole.cropping(to: tile), let jpeg = jpeg(piece) else { return .failure(.imageTooLarge) }
      pieces.append(OutgoingAttachment(kind: .image, name: "\(base.isEmpty ? "Image" : base)-\(index + 1).jpg", data: jpeg))
    }
    return .success(pieces)
  }

  /// Upright, as it is seen.
  private static func pixelSize(_ source: CGImageSource) -> CGSize? {
    guard let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = facts[kCGImagePropertyPixelWidth] as? CGFloat, let height = facts[kCGImagePropertyPixelHeight] as? CGFloat
    else { return nil }
    let turned = (facts[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
    return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
  }

  private static let maxImageBytes = 5 * 1024 * 1024

  private static func jpeg(_ image: CGImage) -> Data? {
    [0.85, 0.7, 0.5].lazy.compactMap { UIImage(cgImage: image).jpegData(compressionQuality: $0) }.first { $0.count <= maxImageBytes }
  }

  /// One image as agents can read it. PNG, JPEG, GIF and WebP within the caps go as they are;
  /// anything else (HEIC from the camera, oversized shots) is redrawn as a JPEG.
  static func image(_ data: Data, name: String) -> OutgoingAttachment? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil), let identifier = CGImageSourceGetType(source) as String? else {
      return nil
    }
    let passthrough: Set<String> = [UTType.png.identifier, UTType.jpeg.identifier, UTType.gif.identifier, UTType.webP.identifier]
    let edge = pixelSize(source).map { max($0.width, $0.height) } ?? 0
    if passthrough.contains(identifier), data.count <= maxImageBytes, edge <= LongImageTiles.maxEdge {
      return OutgoingAttachment(kind: .image, name: name, data: data)
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: LongImageTiles.maxEdge,
    ]
    guard
      let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let jpeg = jpeg(scaled)
    else {
      return nil
    }
    let base = (name as NSString).deletingPathExtension
    return OutgoingAttachment(kind: .image, name: (base.isEmpty ? "Image" : base) + ".jpg", data: jpeg)
  }

  static let pastedTextName = "Pasted Text.txt"

  static func textFile(_ text: String) -> OutgoingAttachment {
    OutgoingAttachment(kind: .file, name: pastedTextName, data: Data(text.utf8))
  }

  /// A small preview for a chip or a pending bubble.
  static func thumbnail(for attachment: OutgoingAttachment, maxPixel: CGFloat = 320) -> UIImage? {
    if isVideo(attachment) { return videoFrame(attachment, maxPixel: maxPixel) }
    guard attachment.kind == .image, let source = CGImageSourceCreateWithData(attachment.data as CFData, nil) else {
      return nil
    }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
  }

  /// A file that reads as text, for its preview.
  static func text(of attachment: OutgoingAttachment) -> String? {
    guard attachment.kind == .file, attachment.data.count <= 2 * 1024 * 1024, !attachment.data.isEmpty,
      !attachment.data.prefix(8192).contains(0)
    else { return nil }
    return String(data: attachment.data, encoding: .utf8)
  }

  /// "PDF · 1.2 MB".
  static func facts(_ attachment: OutgoingAttachment) -> String {
    let type = (attachment.name as NSString).pathExtension.uppercased()
    let size = attachment.data.isEmpty ? nil : ByteCountFormatter.string(fromByteCount: Int64(attachment.data.count), countStyle: .file)
    return [type.isEmpty ? nil : type, size].compactMap { $0 }.joined(separator: " · ")
  }

  static func isVideo(_ attachment: OutgoingAttachment) -> Bool {
    UTType(filenameExtension: (attachment.name as NSString).pathExtension)?.conforms(to: .movie) == true
  }

  /// A video's first frame, read from a scratch copy of its bytes.
  private static func videoFrame(_ attachment: OutgoingAttachment, maxPixel: CGFloat) -> UIImage? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathExtension((attachment.name as NSString).pathExtension)
    guard (try? attachment.data.write(to: url)) != nil else { return nil }
    defer { try? FileManager.default.removeItem(at: url) }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
    return (try? generator.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
  }
}
