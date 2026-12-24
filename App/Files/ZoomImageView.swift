import UIKit

/// A picture fitted between the bars, pinched up to 6× and doubled by a double tap.
final class ZoomImageView: UIScrollView, UIScrollViewDelegate {
  let imageView: UIImageView
  private var placed: CGRect = .null

  init(_ image: UIImage) {
    imageView = UIImageView(image: image)
    super.init(frame: .zero)
    delegate = self
    maximumZoomScale = 6
    // The insets are worked out here: the system's own would move the picture a second time.
    contentInsetAdjustmentBehavior = .never
    imageView.isAccessibilityElement = true
    addSubview(imageView)
    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
    doubleTap.numberOfTapsRequired = 2
    addGestureRecognizer(doubleTap)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  private var room: CGRect { CGRect(origin: .zero, size: bounds.size).inset(by: safeAreaInsets) }

  override func safeAreaInsetsDidChange() {
    super.safeAreaInsetsDidChange()
    setNeedsLayout()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let size = imageView.image?.size, size.width > 0, size.height > 0, room != placed, room.width > 0, room.height > 0 else { return }
    placed = room
    zoomScale = 1
    let fit = min(room.width / size.width, room.height / size.height)
    imageView.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
    contentSize = imageView.frame.size
    center()
    contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

  func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

  /// A picture smaller than the room sits in the middle of it.
  private func center() {
    let across = max(0, (room.width - contentSize.width) / 2)
    let down = max(0, (room.height - contentSize.height) / 2)
    contentInset = UIEdgeInsets(
      top: safeAreaInsets.top + down, left: safeAreaInsets.left + across, bottom: safeAreaInsets.bottom + down,
      right: safeAreaInsets.right + across)
  }

  @objc private func toggleZoom() { setZoomScale(zoomScale > 1 ? 1 : 2.5, animated: true) }
}
