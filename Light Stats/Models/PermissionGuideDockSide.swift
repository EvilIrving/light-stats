//
//  PermissionGuideDockSide.swift
//  Light Stats
//

import Foundation

/// Which side of the System Settings window the card rests on, which is also which way its arrow
/// points: the list lies towards the window, the card lies away from it.
///
/// The four sides exist because the card may not cover the window it points at — the list it is
/// asking the user to drop into and the TCC sheet that answers the drop are both inside that
/// window's rectangle, and the card is drawn above it.
nonisolated enum PermissionGuideDockSide: String, Sendable, Equatable, CaseIterable {

    /// Under the window: the list is above the card.
    case below
    /// Over the window: the list is below the card.
    case above
    /// In the gap on the window's left: the list is to the card's right.
    case left
    /// In the gap on the window's right: the list is to the card's left.
    case right

    /// Localization key of the card's one sentence for dragging the app icon into a Privacy list.
    var instructionKey: String {
        instructionKey(for: .dragAppToList)
    }

    /// Localization key of the card's one sentence, parameterised by app name and pane name.
    func instructionKey(for action: PermissionGuideAction) -> String {
        switch (action, self) {
        case (.dragAppToList, .below): return "permission.guide.instruction.above"
        case (.dragAppToList, .above): return "permission.guide.instruction.below"
        case (.dragAppToList, .left): return "permission.guide.instruction.beside"
        case (.dragAppToList, .right): return "permission.guide.instruction.besideLeft"
        case (.inspectOrAddApp, .below): return "permission.guide.inspect.instruction.above"
        case (.inspectOrAddApp, .above): return "permission.guide.inspect.instruction.below"
        case (.inspectOrAddApp, .left): return "permission.guide.inspect.instruction.beside"
        case (.inspectOrAddApp, .right): return "permission.guide.inspect.instruction.besideLeft"
        case (.toggleOrAddApp, .below): return "permission.guide.toggleOrAdd.instruction.above"
        case (.toggleOrAddApp, .above): return "permission.guide.toggleOrAdd.instruction.below"
        case (.toggleOrAddApp, .left): return "permission.guide.toggleOrAdd.instruction.beside"
        case (.toggleOrAddApp, .right): return "permission.guide.toggleOrAdd.instruction.besideLeft"
        case (.toggleExtension, .below): return "permission.guide.extension.instruction.above"
        case (.toggleExtension, .above): return "permission.guide.extension.instruction.below"
        case (.toggleExtension, .left): return "permission.guide.extension.instruction.beside"
        case (.toggleExtension, .right): return "permission.guide.extension.instruction.besideLeft"
        }
    }
}
