import Photos
import PhotosUI
import UIKit

/// Photos picked in place, as ChatGPT's composer does: the library, or the system's picker where the app may not
/// read it, in a card where the composer was, three across, numbered as they're chosen, videos with their length. Back, "All Photos"
/// and "Add N" sit on glass at its foot, clear of the newest photo at the top; "All Photos"
/// opens the full picker with the same choices.
final class ChatPhotoPanel: UIViewController, PHPickerViewControllerDelegate {
  /// Reads the chosen items, in the order picked.
  var onAdd: ((@escaping () async -> AttachmentIntake.Loaded) -> Void)?
  var onClose: (() -> Void)?
  /// Wants the full picker, starting from these choices.
  var onExpand: (([String]) -> Void)?

  private var grid: PhotoGrid?
  private var picked: [PHPickerResult] = []
  private let add = UIButton(configuration: .prominentGlass())

  static func configuration(preselected: [String] = []) -> PHPickerConfiguration {
    var configuration = PHPickerConfiguration(photoLibrary: .shared())
    configuration.filter = .any(of: [.images, .videos])
    configuration.selectionLimit = 10
    configuration.selection = .ordered
    configuration.preferredAssetRepresentationMode = .current
    configuration.preselectedAssetIdentifiers = preselected
    return configuration
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = Palette.bgRaised
    view.layer.cornerRadius = 34
    view.layer.cornerCurve = .continuous
    view.clipsToBounds = true

    if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized {
      showGrid()
    } else {
      // The system's picker takes a moment to come up: the card opens first, and it fills in.
      DispatchQueue.main.async { [weak self] in self?.showPicker() }
    }
    showControls()
  }

  private func showGrid() {
    let grid = PhotoGrid()
    grid.footInset = 48 + Spacing.md * 2
    grid.onChange = { [weak self] in self?.updateAdd() }
    grid.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(grid)
    grid.pin(to: view)
    self.grid = grid
  }

  private func showPicker() {
    var configuration = Self.configuration()
    configuration.selection = .continuousAndOrdered
    configuration.mode = .default
    configuration.disabledCapabilities = [.search, .collectionNavigation, .stagingArea, .selectionActions]
    configuration.edgesWithoutContentMargins = .all
    let picker = PHPickerViewController(configuration: configuration)
    picker.delegate = self
    addChild(picker)
    picker.view.translatesAutoresizingMaskIntoConstraints = false
    view.insertSubview(picker.view, at: 0)
    picker.view.pin(to: view)
    picker.didMove(toParent: self)
  }

  private func showControls() {
    let back = Self.glassButton(image: Lucide.chevronLeft.image(size: 20, strokeWidth: 2.2)) { [weak self] in self?.onClose?() }
    back.accessibilityLabel = String(localized: "common.back", defaultValue: "Back")
    var all = UIButton.Configuration.glass()
    all.title = String(localized: "orcaios.photos.all", defaultValue: "All Photos")
    all.baseForegroundColor = Palette.textPrimary
    all.cornerStyle = .capsule
    all.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
      var attributes = attributes
      attributes.font = .systemFont(ofSize: 14, weight: .semibold)
      return attributes
    }
    let expand = UIButton(configuration: all, primaryAction: UIAction { [weak self] _ in self?.expandPicker() })
    add.configuration?.baseBackgroundColor = Palette.accentBlue
    add.configuration?.baseForegroundColor = .white
    add.configuration?.cornerStyle = .capsule
    add.configuration?.contentInsets = .init(top: 12, leading: 20, bottom: 12, trailing: 20)
    add.addAction(UIAction { [weak self] _ in self?.finish() }, for: .primaryActionTriggered)
    for control in [back, expand, add] as [UIView] {
      control.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(control)
    }
    NSLayoutConstraint.activate([
      back.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Spacing.md),
      back.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -Spacing.md),
      back.widthAnchor.constraint(equalToConstant: 48),
      back.heightAnchor.constraint(equalToConstant: 48),
      expand.leadingAnchor.constraint(equalTo: back.trailingAnchor, constant: Spacing.sm),
      expand.centerYAnchor.constraint(equalTo: back.centerYAnchor),
      expand.heightAnchor.constraint(equalTo: back.heightAnchor),
      add.leadingAnchor.constraint(greaterThanOrEqualTo: expand.trailingAnchor, constant: Spacing.sm),
      add.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Spacing.md),
      add.centerYAnchor.constraint(equalTo: back.centerYAnchor),
    ])
    updateAdd()
  }

  private static func glassButton(image: UIImage?, action: @escaping () -> Void) -> UIButton {
    var configuration = UIButton.Configuration.glass()
    configuration.image = image
    configuration.baseForegroundColor = Palette.textPrimary
    configuration.cornerStyle = .capsule
    return UIButton(configuration: configuration, primaryAction: UIAction { _ in action() })
  }

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    // Continuous: called on every change with the whole choice so far.
    if results.count != picked.count { Haptics.select() }
    picked = results
    updateAdd()
  }

  private func updateAdd() {
    let count = grid?.picked.count ?? picked.count
    let videos = grid?.picked.filter { $0.mediaType == .video }.count
      ?? picked.filter { $0.itemProvider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) }.count
    let title: String =
      if videos == count {
        String(format: String(localized: "orcaios.photos.addVideos", defaultValue: "Add %1$lld videos"), count)
      } else if videos == 0 {
        String(format: String(localized: "orcaios.photos.addPhotos", defaultValue: "Add %1$lld photos"), count)
      } else {
        String(format: String(localized: "orcaios.photos.addItems", defaultValue: "Add %1$lld items"), count)
      }
    add.configuration?.title = title
    UIView.animate(withDuration: 0.2) {
      self.add.alpha = count == 0 ? 0 : 1
      self.add.transform = count == 0 ? CGAffineTransform(scaleX: 0.8, y: 0.8) : .identity
    }
  }

  private func finish() {
    if let chosen = grid?.picked, !chosen.isEmpty { return onAdd?({ await AttachmentIntake.load(chosen) }) ?? () }
    guard !picked.isEmpty else { return }
    let providers = picked.map(\.itemProvider)
    onAdd?({ await AttachmentIntake.load(providers) })
  }

  @objc private func expandPicker() {
    onExpand?(grid?.picked.map(\.localIdentifier) ?? picked.compactMap(\.assetIdentifier))
  }
}
