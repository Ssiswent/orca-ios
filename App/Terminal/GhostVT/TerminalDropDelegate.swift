//
//  TerminalDropDelegate.swift
//  iGhostVT
//

import GhosttyTerminal
import UIKit

/// Drops on the terminal, in place of the library's own handling, which
/// pastes a path on this device that the shell on the host cannot open
/// (see `LockableTerminalView`).
@MainActor
final class TerminalDropDelegate: NSObject, UIDropInteractionDelegate {
    private weak var terminal: LockableTerminalView?

    init(terminal: LockableTerminalView) {
        self.terminal = terminal
    }

    func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        let providers = session.items.map(\.itemProvider)
        return AttachmentIntake.canAttach(providers) || session.canLoadObjects(ofClass: NSString.self)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate _: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
        terminal?.onDrop?(session.items.map(\.itemProvider))
    }
}
