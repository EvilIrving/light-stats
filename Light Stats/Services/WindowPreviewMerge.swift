//
//  WindowPreviewMerge.swift
//  Light Stats
//

import ApplicationServices
import CoreGraphics

/// Which windows an application's preview shows.
///
/// Accessibility is the layer that can tell a real window from the WindowServer's furniture, and it
/// is measured rather than assumed: on this machine WeChat publishes nine layer-0 windows to the
/// WindowServer and one to Accessibility, Chrome nine against two, Fork six against one, and nearly
/// every AppKit application carries an untitled 500×500 window at the bottom-left of the screen
/// that no user has ever seen. So the Accessibility window list comes first, and
/// `WindowListService` has already filtered it through the same three-layer
/// `SnapWindowEligibility` every other surface uses.
///
/// Accessibility is not complete either. Tencent's clients and Swing applications publish a partial
/// list — WeChat's own main window is missing from it entirely — and an application whose
/// Accessibility is unavailable is missing from it altogether. Its list is also **Space-scoped**:
/// measured on macOS 26, a two-window TextEdit publishes the window on the active Space and nothing
/// about the one on the other desktop, so every application without this merge loses a whole window
/// per other Space it has work on. So the WindowServer entries are *added*, never substituted, and
/// only on three conditions:
///
/// 1. the window names itself. An untitled layer-0 window is indistinguishable from a shadow, a
///    full-width screen strip, or an offscreen render surface, and every one of those is in the
///    WindowServer's list for some application on this machine;
/// 2. Accessibility does not already account for it, by window number or by title;
/// 3. the user can actually reach it — it is on screen, it is a hidden window tab, or it lives on
///    another Space (see below).
nonisolated enum WindowPreviewMerge {

    struct Application {
        var processID: pid_t
        var appName: String
        var bundleIdentifier: String?
        /// The application element, which is what a WindowServer-only item resolves against when
        /// the user acts on it.
        var element: AXUIElement
    }

    /// - Parameters:
    ///   - inactiveSpaceWindowIDs: windows mapped onto Spaces that are not currently showing.
    ///   - knownTabTitles: when provided by Accessibility (`AXTabButton` inspection), an off-screen
    ///     window sharing an active window's rectangle is admitted as a hidden tab only if its title
    ///     matches an actual tab button — preventing closed/cached windows at the app's default frame
    ///     from appearing as phantom tabs. When `nil`, falls back to rectangle matching alone.
    static func items(
        accessibility: [WindowPreviewItem],
        serverWindows: [WindowServerInventory.Entry],
        inactiveSpaceWindowIDs: Set<CGWindowID>,
        application: Application,
        knownTabTitles: [String]? = nil
    ) -> [WindowPreviewItem] {
        let accountedWindowIDs = Set(accessibility.compactMap(\.windowID))
        // Only suppress by title when an Accessibility window failed to resolve its CGWindowID;
        // otherwise two distinct windows with the same title (e.g. two "New Tab" windows across Spaces)
        // have distinct CGWindowIDs and must both remain switchable.
        let unresolvedAccessibilityTitles = Set(
            accessibility.filter { $0.windowID == nil }.map(\.title)
        )
        let activeSpaceTitlesWithResolvedID = Set(
            accessibility.filter { $0.windowID != nil }.map(\.title)
        )
        let accountedFrames = accessibility.compactMap(\.frame)

        var supplements: [WindowPreviewItem] = []
        var onScreenIndexByTitle: [String: Int] = [:]

        for entry in serverWindows {
            guard let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
                continue
            }
            if accountedWindowIDs.contains(entry.windowID) { continue }
            if unresolvedAccessibilityTitles.contains(title) { continue }

            let isOnInactiveSpace = inactiveSpaceWindowIDs.contains(entry.windowID)
            // Same-Space duplicate render surface of an already-accounted AX window (e.g. Chromium
            // offscreen helper carrying the active tab's title while neither on screen nor on another Space).
            if !isOnInactiveSpace && !entry.isOnScreen && activeSpaceTitlesWithResolvedID.contains(title) {
                continue
            }

            let matchesHiddenTab = isHiddenWindowTab(
                entry.bounds,
                title: title,
                siblings: accountedFrames,
                knownTabTitles: knownTabTitles
            )
            guard entry.isOnScreen || matchesHiddenTab || isOnInactiveSpace else {
                continue
            }

            let item = WindowPreviewItem(
                id: WindowPreviewItem.identifier(
                    processID: application.processID,
                    windowID: entry.windowID,
                    element: application.element
                ),
                title: title,
                isMinimized: false,
                isOnScreen: entry.isOnScreen && !isOnInactiveSpace,
                frame: entry.bounds,
                element: application.element,
                processID: application.processID,
                appName: application.appName,
                bundleIdentifier: application.bundleIdentifier,
                windowID: entry.windowID,
                needsElementResolution: true
            )

            // WeChat/AX-less apps can publish one main window twice on screen with identical titles
            // (1042×760 main window + 280×380 auxiliary twin). Deduplicate same-title on-screen
            // supplements only when Accessibility reported no windows for that title, while never
            // collapsing distinct windows that live on separate Spaces.
            if !isOnInactiveSpace {
                if activeSpaceTitlesWithResolvedID.contains(title) {
                    continue
                }
                if let existing = onScreenIndexByTitle[title] {
                    if area(supplements[existing].frame) >= area(item.frame) { continue }
                    supplements[existing] = item
                    continue
                }
                onScreenIndexByTitle[title] = supplements.count
            }
            supplements.append(item)
        }

        var seen = Set<String>()
        return (accessibility + supplements).filter { seen.insert($0.id).inserted }
    }

    /// A window the user can reach is one of three things, and the WindowServer says which.
    ///
    /// **On screen** is the ordinary case: the tencent clients and Swing applications have windows
    /// the user is looking at that Accessibility does not name, which is the whole reason this merge
    /// exists. A window that is neither on screen, on another Space, nor in Accessibility is not
    /// something the user is looking at, and a card for it can only ever activate the application.
    ///
    /// **On another Space** is the case Accessibility cannot answer at all, because it is
    /// Space-scoped. Those windows are what the switcher is for — "switch to the window I was
    /// working on", not "the window that is already in front of me" — and focusing one moves to its
    /// Space (`WindowListService.focus`), so the card is one the user can act on.
    ///
    /// **A hidden window tab** is the one off-screen window that is reachable, and it is offered
    /// through the application's own tab buttons (`WindowListService.reveal` presses the matching
    /// one). Every tab of a natively tabbed window reports the frame of the tab that happens to be
    /// showing, so sharing a rectangle with a window Accessibility *does* list is what identifies
    /// one — Fork's other repositories are exactly this.
    ///
    /// Everything else is furniture an application built and never showed. Measured: IINA
    /// pre-creates a 600×432 window per installed plugin at launch (`io.iina.opensub`,
    /// `io.iina.user-script` — the plugin preference pages), leaves them ordered out for the life of
    /// the process, and never names them to Accessibility, so a freshly opened IINA offered a Dock
    /// preview of three windows for the one it had.
    private static func isHiddenWindowTab(
        _ bounds: CGRect,
        title: String,
        siblings: [CGRect],
        knownTabTitles: [String]?
    ) -> Bool {
        let sharesSiblingFrame = siblings.contains { candidate in
            abs(candidate.minX - bounds.minX) <= 1 && abs(candidate.minY - bounds.minY) <= 1
                && abs(candidate.width - bounds.width) <= 1 && abs(candidate.height - bounds.height) <= 1
        }
        guard sharesSiblingFrame else { return false }
        guard let knownTabTitles else { return true }
        guard !knownTabTitles.isEmpty else { return false }
        return WindowPreviewMatchPolicy.tabIndex(windowTitle: title, tabTitles: knownTabTitles) != nil
    }

    private static func area(_ rect: CGRect?) -> CGFloat {
        guard let rect else { return 0 }
        return rect.width * rect.height
    }
}
