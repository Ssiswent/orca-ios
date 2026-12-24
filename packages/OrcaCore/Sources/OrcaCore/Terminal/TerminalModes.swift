import Foundation

/// The terminal modes that decide how the phone encodes input, mirrored by scanning the output stream.
/// Kept apart from the emulator so paste framing, key encoding and scroll routing do not depend on its internals.
public struct TerminalModes: Sendable, Equatable {
  /// A full-screen program (vim, less, an agent TUI) owns the screen; there is no scrollback to scroll.
  public private(set) var alternateScreen = false
  /// DECCKM: arrows are sent as SS3 instead of CSI.
  public private(set) var applicationCursor = false
  /// DECSET 2004: pastes are wrapped so the program can tell them from typing.
  public private(set) var bracketedPaste = false
  /// The program asked for mouse reports (1000/1002/1003).
  public private(set) var mouseTracking = false
  /// SGR mouse encoding (1006), the only one safe to send from touch input.
  public private(set) var sgrMouse = false

  /// A program that draws its own cursor hides this one (DECTCEM).
  public private(set) var showsCursor = true

  /// The Kitty keyboard flags in force, which let a program tell Shift+Enter from Enter.
  public var kittyFlags: Int { (alternateScreen ? alternateKitty : mainKitty).last ?? 0 }
  /// xterm's older way to ask for the same (`CSI > 4 ; n m`).
  public private(set) var modifyOtherKeys = 0

  private enum State: Sendable, Equatable {
    case ground
    case escape
    case csi
  }

  private var state = State.ground
  /// The byte after `CSI` that makes the sequence private: `?`, `>`, `<` or `=`.
  private var marker: UInt8?
  private var hasIntermediate = false
  private var parameters: [Int] = []
  private var current: Int?
  /// Each screen keeps its own stack; the last entry is in force.
  private var mainKitty: [Int] = []
  private var alternateKitty: [Int] = []

  public init() {}

  /// Forgets every mode, before a snapshot is replayed into a fresh emulator.
  public mutating func reset() {
    self = TerminalModes()
  }

  /// The flags the host says are in force, which a snapshot's text does not carry.
  public mutating func adoptKittyFlags(_ flags: Int) {
    if alternateScreen {
      alternateKitty = flags == 0 ? [] : [flags]
    } else {
      mainKitty = flags == 0 ? [] : [flags]
    }
  }

  /// Scans output for mode changes. Sequences split across chunks are followed through.
  public mutating func scan(_ bytes: [UInt8]) {
    bytes.withUnsafeBufferPointer { buffer in
      guard let base = buffer.baseAddress else { return }
      var index = 0
      while index < buffer.count {
        // Nearly all output is plain text; jump to the next ESC instead of looking at each byte.
        if state == .ground {
          guard let found = memchr(base + index, 0x1b, buffer.count - index) else { return }
          index = base.distance(to: found.assumingMemoryBound(to: UInt8.self)) + 1
          state = .escape
          continue
        }
        step(buffer[index])
        index += 1
      }
    }
  }

  private mutating func step(_ byte: UInt8) {
    switch state {
    case .ground:
      break
    case .escape:
      switch byte {
      case 0x5b:
        state = .csi
        marker = nil
        hasIntermediate = false
        parameters = []
        current = nil
      case 0x1b:
        break
      case 0x63:
        // RIS, a full reset.
        self = TerminalModes()
      default:
        state = .ground
      }
    case .csi:
      switch byte {
      case 0x3c...0x3f where parameters.isEmpty && current == nil && marker == nil:
        marker = byte
      case 0x30...0x39:
        // Saturating: a hostile parameter must not overflow.
        current = min((current ?? 0) * 10 + Int(byte - 0x30), 100_000)
      case 0x3b:
        parameters.append(current ?? 0)
        current = nil
      case 0x40...0x7e:
        if let current {
          parameters.append(current)
        }
        if !hasIntermediate {
          finish(byte)
        }
        state = .ground
      case 0x1b:
        state = .escape
      default:
        hasIntermediate = true
      }
    }
  }

  private mutating func finish(_ final: UInt8) {
    switch (marker, final) {
    case (0x3f, 0x68), (0x3f, 0x6c):
      for parameter in parameters {
        apply(parameter, enabled: final == 0x68)
      }
    case (0x3e, 0x75):
      let flags = parameters.first ?? 0
      changeKitty { stack in
        stack.append(flags)
        // A program that only ever pushes must not grow the stack for good.
        if stack.count > 16 { stack.removeFirst() }
      }
    case (0x3c, 0x75):
      let count = max(1, parameters.first ?? 1)
      changeKitty { $0.removeLast(min($0.count, count)) }
    case (0x3d, 0x75):
      let flags = parameters.first ?? 0
      let how = parameters.count > 1 ? parameters[1] : 1
      changeKitty { stack in
        let old = stack.popLast() ?? 0
        switch how {
        case 2: stack.append(old | flags)
        case 3: stack.append(old & ~flags)
        default: stack.append(flags)
        }
      }
    case (0x3e, 0x6d):
      if parameters.isEmpty {
        modifyOtherKeys = 0
      } else if parameters[0] == 4 {
        modifyOtherKeys = parameters.count > 1 ? parameters[1] : 0
      }
    default:
      break
    }
  }

  private mutating func changeKitty(_ change: (inout [Int]) -> Void) {
    var stack = alternateScreen ? alternateKitty : mainKitty
    change(&stack)
    if alternateScreen {
      alternateKitty = stack
    } else {
      mainKitty = stack
    }
  }

  private mutating func apply(_ mode: Int, enabled: Bool) {
    switch mode {
    case 1:
      applicationCursor = enabled
    case 25:
      showsCursor = enabled
    case 47, 1047, 1049:
      alternateScreen = enabled
    case 9, 1000, 1002, 1003:
      mouseTracking = enabled
    case 1006:
      sgrMouse = enabled
    case 2004:
      bracketedPaste = enabled
    default:
      break
    }
  }
}

public enum TerminalInput {
  /// 64 KiB of UTF-8 per send.
  static let pasteChunkBytes = 64 * 1024
  public static let pasteMaxBytes = 16 * 1024 * 1024

  /// A paste as the sends that carry it: line endings as the Enter key sends them, any ESC made
  /// harmless so pasted text cannot end the bracket or run a sequence, and the bracket when the
  /// program asked for one. Nil when the paste is over the cap.
  public static func paste(_ text: String, modes: TerminalModes) -> [String]? {
    guard text.utf8.count <= pasteMaxBytes else {
      return nil
    }
    var body = text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
    body = body.replacingOccurrences(of: "\u{1b}", with: "\u{241b}")
    if modes.bracketedPaste {
      body = "\u{1b}[200~" + body + "\u{1b}[201~"
    }
    return chunks(body)
  }

  /// Split between characters, each piece within one send.
  static func chunks(_ body: String) -> [String] {
    var chunks: [String] = []
    var current = ""
    var bytes = 0
    for character in body {
      let size = character.utf8.count
      if bytes + size > pasteChunkBytes, !current.isEmpty {
        chunks.append(current)
        current = ""
        bytes = 0
      }
      current.append(character)
      bytes += size
    }
    if !current.isEmpty {
      chunks.append(current)
    }
    return chunks
  }

  /// The grid a view of this size holds: whole cells only, never fewer than 8 rows, and no fit at all
  /// below 20 columns, where a shell is unusable and resizing the desktop's PTY would only harm it.
  public static func grid(width: Double, height: Double, cellWidth: Double, cellHeight: Double) -> (cols: Int, rows: Int)? {
    guard cellWidth > 0, cellHeight > 0 else {
      return nil
    }
    let cols = Int((width / cellWidth + 1e-6).rounded(.down))
    let rows = max(8, Int((height / cellHeight + 1e-6).rounded(.down)))
    return cols >= 20 ? (min(cols, 1000), min(rows, 500)) : nil
  }
}

/// Tells the emulator's own answers to a program's queries (cursor position, device attributes, colour
/// reports) from what the user typed. Both leave the emulator through one channel, unmarked.
/// Mirrors `terminal-query-reply.ts` in stablyai/orca.
public enum TerminalQueryReply {
  private static let grammars: [NSRegularExpression] = [
    // CPR and DSR. Modified F3 is byte-identical to CPR; that ambiguity is accepted upstream too.
    #"^\x1b\[\??[0-9;]*[Rn]"#,
    // Device attributes.
    #"^\x1b\[[?>=]?[0-9;]*c"#,
    // Window and text-area size reports.
    #"^\x1b\[[468];[0-9]+;[0-9]+t"#,
    // DECRPM.
    #"^\x1b\[\??[0-9;]*\$y"#,
    // Kitty keyboard flags.
    #"^\x1b\[\?[0-9]+u"#,
    // Kitty graphics acknowledgements.
    #"^\x1b_Gi=[0-9]+(?:,p=[0-9]+)?;(?:OK|E[A-Z]+:[^\x00-\x1f]*)\x1b\\"#,
    // OSC colour and title reports, ended by BEL or ST.
    #"^\x1b\][0-9]+;[^\x07\x1b]*(?:\x07|\x1b\\)"#,
    // DECRQSS and XTVERSION.
    #"^\x1bP(?:[01]\$r[^\x1b]*|>\|[^\x1b]*)\x1b\\"#,
  ].map { try! NSRegularExpression(pattern: $0) }

  /// Whether `text` is made only of complete replies, one or several.
  public static func isReply(_ text: String) -> Bool {
    let utf16 = text as NSString
    guard utf16.length >= 3, text.first == "\u{1b}" else {
      return false
    }
    var offset = 0
    while offset < utf16.length {
      let range = NSRange(location: offset, length: utf16.length - offset)
      guard
        let match = grammars.lazy.compactMap({ $0.firstMatch(in: text, options: [.anchored], range: range) }).first,
        match.range.length > 0
      else {
        return false
      }
      offset += match.range.length
    }
    return true
  }
}
