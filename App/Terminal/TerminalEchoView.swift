import OrcaCore
import UIKit

/// Typing drawn over the terminal before the host has echoed it: the characters, and the cursor where it will be.
final class TerminalEchoView: UIView {
  struct Look: Equatable {
    var font: UIFont
    var cell: CGSize
    var text: UIColor
    var ground: UIColor
    var cursor: UIColor
  }

  private var overlay = PredictiveEcho.Overlay()
  private var look: Look?
  /// The emulator's own cursor, which is still where typing began.
  private var stale: (row: Int, col: Int, char: Character)?

  init() {
    super.init(frame: .zero)
    isOpaque = false
    backgroundColor = .clear
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    isHidden = true
    contentMode = .redraw
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func show(_ next: PredictiveEcho.Overlay, stale: (row: Int, col: Int, char: Character)?, look: Look?) {
    let next = look == nil ? PredictiveEcho.Overlay() : next
    guard next != overlay || look != self.look else { return }
    overlay = next
    self.look = look
    self.stale = stale
    isHidden = !next.isVisible
    if next.isVisible { setNeedsDisplay() }
  }

  override func draw(_ rect: CGRect) {
    guard overlay.isVisible, let look, let context = UIGraphicsGetCurrentContext() else { return }
    let typed = overlay.style == .dim ? look.text.withAlphaComponent(0.6) : look.text
    var under: Character = " "
    if let stale, !overlay.cells.contains(where: { $0.row == stale.row && $0.col == stale.col }) {
      fill(stale.row, stale.col, look.ground, context)
      write(stale.char, stale.row, stale.col, look.text, look)
    }
    for cell in overlay.cells {
      fill(cell.row, cell.col, look.ground, context)
      write(cell.char, cell.row, cell.col, typed, look)
      if overlay.style == .underline, cell.char != " " {
        let frame = frame(cell.row, cell.col)
        typed.setFill()
        context.fill(CGRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1))
      }
      if cell.row == overlay.cursorRow, cell.col == overlay.cursorCol { under = cell.char }
    }
    fill(overlay.cursorRow, overlay.cursorCol, look.cursor, context)
    write(under, overlay.cursorRow, overlay.cursorCol, look.ground, look)
  }

  private func frame(_ row: Int, _ col: Int) -> CGRect {
    guard let cell = look?.cell else { return .zero }
    return CGRect(x: CGFloat(col) * cell.width, y: CGFloat(row) * cell.height, width: cell.width, height: cell.height)
  }

  private func fill(_ row: Int, _ col: Int, _ color: UIColor, _ context: CGContext) {
    color.setFill()
    context.fill(frame(row, col))
  }

  private func write(_ char: Character, _ row: Int, _ col: Int, _ color: UIColor, _ look: Look) {
    guard char != " " else { return }
    let frame = frame(row, col)
    let top = frame.minY + (frame.height - look.font.lineHeight) / 2
    (String(char) as NSString).draw(at: CGPoint(x: frame.minX, y: top), withAttributes: [.font: look.font, .foregroundColor: color])
  }
}
