import OrcaCore
import Photos
import UIKit
import UniformTypeIdentifiers

/// The library's newest photos and videos, three across or more. Drawn by the app rather than the system's picker,
/// which on a tap first fetches a photo kept in iCloud and picks it only on a later one: here a tap picks at once,
/// and the photo is fetched as it is attached.
final class PhotoGrid: UIView, UICollectionViewDataSource, UICollectionViewDelegateFlowLayout, PHPhotoLibraryChangeObserver {
  static let limit = 10
  private(set) var picked: [PHAsset] = []
  var onChange: (() -> Void)?

  private let images = PHCachingImageManager()
  private var assets: PHFetchResult<PHAsset>?
  private var count = 0
  private let collection: UICollectionView
  /// The library as last read. Reading a large one takes a second, the first time most of all, so it is never read
  /// where it would hold up the photos opening: they open with this, and with what is there now once that is read.
  private static var known: PHFetchResult<PHAsset>?
  private static var reading: [(PHFetchResult<PHAsset>) -> Void]?

  /// What the controls floating at the foot cover.
  var footInset: CGFloat = 0 { didSet { collection.contentInset.bottom = footInset } }

  init() {
    assets = Self.known
    count = Self.known?.count ?? 0
    let layout = UICollectionViewFlowLayout()
    layout.minimumLineSpacing = 2
    layout.minimumInteritemSpacing = 2
    collection = UICollectionView(frame: .zero, collectionViewLayout: layout)
    super.init(frame: .zero)
    collection.backgroundColor = .clear
    collection.contentInsetAdjustmentBehavior = .never
    collection.dataSource = self
    collection.delegate = self
    collection.register(PhotoCell.self, forCellWithReuseIdentifier: "photo")
    collection.translatesAutoresizingMaskIntoConstraints = false
    addSubview(collection)
    collection.pin(to: self)
    Self.read { [weak self] read in
      guard let self else { return }
      let same = read.count == count && read.lastObject?.localIdentifier == assets?.lastObject?.localIdentifier
      assets = read
      count = read.count
      if !same { collection.reloadData() }
      // The library is open by now: this no longer waits for it.
      PHPhotoLibrary.shared().register(self)
    }
  }

  /// Reads the library ahead of its first showing, where the app may read it.
  static func warmUp() {
    guard known == nil, PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized else { return }
    read { _ in }
  }

  private static func read(_ done: @escaping (PHFetchResult<PHAsset>) -> Void) {
    if reading != nil { return reading?.append(done) ?? () }
    reading = [done]
    DispatchQueue.global(qos: .userInitiated).async {
      let read = fetch()
      // Counting is what reads it.
      _ = read.count
      _ = read.lastObject
      DispatchQueue.main.async {
        known = read
        let waiting = reading ?? []
        reading = nil
        waiting.forEach { $0(read) }
      }
    }
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

  /// In the order the Photos app's Recents has them, newest last.
  private nonisolated static func fetch() -> PHFetchResult<PHAsset> {
    let options = PHFetchOptions()
    options.predicate = NSPredicate(
      format: "mediaType == %d OR mediaType == %d", PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue)
    if let recents = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .smartAlbumUserLibrary, options: nil).firstObject {
      return PHAsset.fetchAssets(in: recents, options: options)
    }
    options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
    return PHAsset.fetchAssets(with: options)
  }

  private func asset(at item: Int) -> PHAsset? {
    guard let assets, item < count else { return nil }
    return assets.object(at: count - 1 - item)
  }

  nonisolated func photoLibraryDidChange(_ change: PHChange) {
    DispatchQueue.main.async { [weak self] in
      guard let self, let assets, let next = change.changeDetails(for: assets)?.fetchResultAfterChanges else { return }
      self.assets = next
      count = next.count
      Self.known = next
      let kept = picked.filter { next.contains($0) }
      let lost = kept.count != picked.count
      picked = kept
      collection.reloadData()
      if lost { onChange?() }
    }
  }

  override func layoutSubviews() {
    let turned = collection.bounds.width != bounds.width
    super.layoutSubviews()
    if turned { collection.collectionViewLayout.invalidateLayout() }
  }

  func collectionView(_ view: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
    let across = max(3, floor(view.bounds.width / 150))
    let side = floor((view.bounds.width - 2 * (across - 1)) / across)
    return CGSize(width: side, height: side)
  }

  func collectionView(_ view: UICollectionView, numberOfItemsInSection section: Int) -> Int { count }

  func collectionView(_ view: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
    let cell = view.dequeueReusableCell(withReuseIdentifier: "photo", for: indexPath) as! PhotoCell
    guard let asset = asset(at: indexPath.item) else { return cell }
    cell.show(asset, from: images, at: (picked.firstIndex(of: asset)).map { $0 + 1 })
    return cell
  }

  func collectionView(_ view: UICollectionView, didSelectItemAt indexPath: IndexPath) {
    guard let asset = asset(at: indexPath.item) else { return }
    if let index = picked.firstIndex(of: asset) {
      picked.remove(at: index)
    } else {
      guard picked.count < Self.limit else { return UINotificationFeedbackGenerator().notificationOccurred(.warning) }
      picked.append(asset)
    }
    Haptics.select()
    for case let cell as PhotoCell in view.visibleCells {
      guard let shown = cell.asset else { continue }
      cell.mark(picked.firstIndex(of: shown).map { $0 + 1 })
    }
    onChange?()
  }
}

private final class PhotoCell: UICollectionViewCell {
  private(set) var asset: PHAsset?
  private let picture = UIImageView()
  private let shade = UIView()
  private let number = UILabel()
  private let length = UILabel()
  private var request: PHImageRequestID?
  private weak var manager: PHImageManager?

  override init(frame: CGRect) {
    super.init(frame: frame)
    picture.contentMode = .scaleAspectFill
    picture.clipsToBounds = true
    picture.backgroundColor = Palette.bgBase
    shade.backgroundColor = UIColor.black.withAlphaComponent(0.35)
    number.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
    number.textColor = .white
    number.textAlignment = .center
    number.backgroundColor = Palette.accentBlue
    number.layer.cornerRadius = 12
    number.clipsToBounds = true
    length.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    length.textColor = .white
    length.shadowColor = UIColor.black.withAlphaComponent(0.5)
    length.shadowOffset = CGSize(width: 0, height: 0.5)
    for view in [picture, shade, number, length] {
      view.translatesAutoresizingMaskIntoConstraints = false
      contentView.addSubview(view)
    }
    picture.pin(to: contentView)
    shade.pin(to: contentView)
    NSLayoutConstraint.activate([
      number.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
      number.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
      number.widthAnchor.constraint(equalToConstant: 24),
      number.heightAnchor.constraint(equalToConstant: 24),
      length.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),
      length.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -5),
    ])
    isAccessibilityElement = true
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func prepareForReuse() {
    super.prepareForReuse()
    if let request { manager?.cancelImageRequest(request) }
    request = nil
    picture.image = nil
    asset = nil
  }

  func show(_ asset: PHAsset, from manager: PHImageManager, at place: Int?) {
    self.asset = asset
    self.manager = manager
    let isVideo = asset.mediaType == .video
    length.isHidden = !isVideo
    length.text = Duration.seconds(asset.duration.rounded()).formatted(.time(pattern: .minuteSecond))
    accessibilityLabel = [
      isVideo ? String(localized: "orcaios.photos.video", defaultValue: "Video") : String(localized: "orcaios.photos.photo", defaultValue: "Photo"),
      asset.creationDate?.formatted(date: .abbreviated, time: .shortened),
    ].compactMap { $0 }.joined(separator: ", ")
    mark(place)
    let options = PHImageRequestOptions()
    options.deliveryMode = .opportunistic
    options.resizeMode = .fast
    options.isNetworkAccessAllowed = true
    let side = max(bounds.width, 1) * max(traitCollection.displayScale, 1)
    request = manager.requestImage(
      for: asset, targetSize: CGSize(width: side, height: side), contentMode: .aspectFill, options: options
    ) { [weak self] image, _ in
      guard let self, self.asset == asset, let image else { return }
      picture.image = image
    }
  }

  func mark(_ place: Int?) {
    number.isHidden = place == nil
    shade.isHidden = place == nil
    number.text = place.map(String.init)
    accessibilityTraits = place == nil ? .button : [.button, .selected]
  }
}

extension AttachmentIntake {
  /// Photos and videos from the library, fetched from iCloud where that is where they are, in the order picked.
  static func load(_ assets: [PHAsset]) async -> Loaded {
    var read: [Int: Result<[OutgoingAttachment], Failure>] = [:]
    await withTaskGroup(of: (Int, Result<[OutgoingAttachment], Failure>).self) { group in
      for (index, asset) in assets.enumerated() {
        group.addTask { (index, asset.mediaType == .video ? await video(asset) : await photo(asset)) }
      }
      for await (index, result) in group { read[index] = result }
    }
    return assets.indices.reduce(into: Loaded()) { loaded, index in loaded.add(read[index] ?? .failure(.unreadable)) }
  }

  private static func name(_ asset: PHAsset, as type: UTType?) -> String {
    let original = PHAssetResource.assetResources(for: asset).first?.originalFilename ?? "Image"
    guard let ending = type?.preferredFilenameExtension else { return original }
    let own = UTType(filenameExtension: (original as NSString).pathExtension)
    return own == type ? original : ((original as NSString).deletingPathExtension as NSString).appendingPathExtension(ending) ?? original
  }

  private static func photo(_ asset: PHAsset) async -> Result<[OutgoingAttachment], Failure> {
    let options = PHImageRequestOptions()
    options.isNetworkAccessAllowed = true
    options.deliveryMode = .highQualityFormat
    let read: (Data, String?)? = await withCheckedContinuation { done in
      PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, type, _, _ in
        done.resume(returning: data.map { ($0, type) })
      }
    }
    guard let read else { return .failure(.unreadable) }
    return images(read.0, name: name(asset, as: read.1.flatMap { UTType($0) }))
  }

  private static func video(_ asset: PHAsset) async -> Result<[OutgoingAttachment], Failure> {
    let resources = PHAssetResource.assetResources(for: asset)
    // As edited, where it was.
    guard let resource = resources.first(where: { $0.type == .fullSizeVideo }) ?? resources.first(where: { $0.type == .video }) else {
      return .failure(.unreadable)
    }
    let type = UTType(resource.uniformTypeIdentifier)
    let name = name(asset, as: type)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathExtension(type?.preferredFilenameExtension ?? "mov")
    defer { try? FileManager.default.removeItem(at: file) }
    let options = PHAssetResourceRequestOptions()
    options.isNetworkAccessAllowed = true
    do { try await PHAssetResourceManager.default().writeData(for: resource, toFile: file, options: options) } catch {
      return .failure(.unreadable)
    }
    return Self.read(file: file, suggestedName: name, type: type)
  }
}
