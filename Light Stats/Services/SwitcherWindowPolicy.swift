//
//  SwitcherWindowPolicy.swift
//  Light Stats
//

import CoreGraphics
import Foundation

/// Decides which windows represent independent units of user work for the window switcher and
/// preview catalog, filtering out floating palettes, attached modal sheets, tiny utility strips,
/// and ordered-out ghost surfaces while preserving every real intra-app and cross-Space window.
nonisolated enum SwitcherWindowPolicy {

    /// Minimum dimensions of a real switchable workspace window (keeps compact utilities like
    /// Calculator `232×322` and WeChat mini windows `280×380`, while dropping toolbar strips,
    /// `64×64` helper surfaces, and HUD pills).
    static let minimumWidth: CGFloat = 200
    static let minimumHeight: CGFloat = 140

    /// Primary workspace window subroles. Floating tool palettes (`AXFloatingWindow`,
    /// `AXSystemFloatingWindow`) and attached sheets (`AXSheet`) are excluded.
    static let primarySubroles: Set<String> = [
        "AXStandardWindow",
        "AXDocumentWindow"
    ]

    struct AXCandidate: Equatable, Sendable {
        var role: String?
        var subrole: String?
        var title: String
        var frame: CGRect?
        var isMinimized: Bool
        var isFullScreen: Bool
        var isModal: Bool
        var isAppHidden: Bool
        var windowID: CGWindowID?
        var isOnScreenInServer: Bool?
        var isOnInactiveSpace: Bool
    }

    /// Coarse WindowServer filter applied before joining with Accessibility.
    static func isPreviewableServerEntry(_ entry: WindowServerInventory.Entry) -> Bool {
        guard entry.layer == 0, entry.alpha > 0.05 else { return false }
        guard entry.bounds.width >= minimumWidth, entry.bounds.height >= minimumHeight else {
            return false
        }
        if let title = entry.title?.lowercased(), title.contains("modalwebviewwidget") {
            return false
        }
        return true
    }

    /// Evaluates whether an Accessibility window belongs in the switcher, given whether the owning
    /// application already has at least one primary standard/document window.
    static func shouldInclude(
        _ candidate: AXCandidate,
        appHasPrimaryWindow: Bool,
        bundleIdentifier: String?,
        executableName: String?,
        userExclusions: Set<String>
    ) -> Bool {
        if let bundleIdentifier, userExclusions.contains(bundleIdentifier) {
            return false
        }
        if let executableName, SnapWindowEligibility.restrictedExecutableNames.contains(executableName) {
            return false
        }

        if let role = candidate.role, role != "AXWindow" {
            return false
        }

        let trimmedTitle = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.lowercased().contains("modalwebviewwidget") {
            return false
        }

        if !candidate.isMinimized && !candidate.isFullScreen {
            guard let frame = candidate.frame,
                  frame.width >= minimumWidth,
                  frame.height >= minimumHeight else {
                return false
            }
        }

        let subrole = candidate.subrole ?? ""
        let isPrimary = subrole.isEmpty || primarySubroles.contains(subrole)
        let isStandaloneDialogFallback = !appHasPrimaryWindow
            && (subrole == "AXDialog" || candidate.isModal)
            && (candidate.frame?.width ?? 0) >= 260
            && (candidate.frame?.height ?? 0) >= 180

        if !isPrimary && !isStandaloneDialogFallback {
            return false
        }

        // Attached modal sheets/dialogs on an app that already has a primary window belong to that
        // parent window — switching to the parent already surfaces the modal sheet without a duplicate card.
        if candidate.isModal && appHasPrimaryWindow {
            return false
        }

        // Reject ordered-out / invisible AppKit backing surfaces (e.g. untitled 500×500 dummy windows
        // or closed cached NSWindows that remain in AXWindows while neither on screen, minimized,
        // full-screen, hidden via ⌘H, nor mapped onto another Desktop Space).
        if !candidate.isMinimized && !candidate.isFullScreen && !candidate.isAppHidden {
            if trimmedTitle.isEmpty && candidate.windowID == nil {
                return false
            }
            if let isOnScreen = candidate.isOnScreenInServer,
               !isOnScreen,
               !candidate.isOnInactiveSpace {
                return false
            }
        }

        return true
    }

    static func isPrimaryCandidate(_ role: String?, subrole: String?, isModal: Bool, frame: CGRect?) -> Bool {
        guard role == nil || role == "AXWindow" else { return false }
        guard !isModal else { return false }
        let resolvedSubrole = subrole ?? ""
        guard resolvedSubrole.isEmpty || primarySubroles.contains(resolvedSubrole) else { return false }
        guard let frame else { return true }
        return frame.width >= minimumWidth && frame.height >= minimumHeight
    }
}
