import CoreGraphics
import Foundation

/// A screenshot far taller than wide loses its text when scaled to one long edge, so it goes as overlapping
/// pieces (long-image-tiles.ts).
public enum LongImageTiles {
  public static let maxEdge: CGFloat = 2000
  static let aspectRatio: CGFloat = 3
  static let minWidth: CGFloat = 700
  static let overlap: CGFloat = 100

  /// The rows of the image each piece covers; one covering it all where it needs no cutting. Nil where a piece
  /// would be too narrow to read.
  public static func rects(for size: CGSize) -> [CGRect]? {
    guard size.width > 0, size.height > 0 else { return [] }
    guard size.height > size.width * aspectRatio, size.height > maxEdge else { return [CGRect(origin: .zero, size: size)] }
    guard size.width >= minWidth else { return nil }
    var tiles: [CGRect] = []
    var y: CGFloat = 0
    while true {
      let height = min(maxEdge, size.height - y)
      tiles.append(CGRect(x: 0, y: y, width: size.width, height: height))
      if y + height >= size.height { return tiles }
      y += maxEdge - overlap
    }
  }
}
