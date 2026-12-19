//
//  WindowListService.swift
//  Light Stats
//

import AppKit
import ApplicationServices
import CoreGraphics
import OSLog

/// Enumerates and controls the windows of a running application.
///
/// Windows come from Accessibility because that is what can actually be acted on — raise, minimize,
/// close, move. The WindowServer inventory is joined in only to learn each window's `CGWindowID`,
/// which is what the thumbnail service needs; without that join the previews could show a title but
/// never a picture.
///
/// No Screen Recording permission is needed for any of this. Thumbnails are the one thing that
/// needs it, and they are missing rather than fatal when it is absent.
nonisolated enum WindowListService {

    private static let logger = AppLogger(category: "WindowList")
    private static let applicationTimeout: Float = 0.08
    private static let windowEnumTimeout: Float = 0.06
    private static let actionTimeout: Float = 0.08

    private struct BatchedWindowAttributes {
        var isMinimized: Bool
        var title: String
        var isFullScreen: Bool?
        var role: String?
        var subrole: String?
        var frame: CGRect?
        var isModal: Bool
        var windowNumber: CGWindowID?
    }

    private static let batchedAttributeNames: [String] = [
        kAXMinimizedAttribute,
        kAXTitleAttribute,
        "AXFullScreen",
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        "AXModal"
    ]

    /// Windows of `processID`, in the order the preview surfaces show them: on-screen first, then
    /// top-to-bottom, left-to-right.
    static func windows(
        forApplication processID: pid_t,
        userExclusions: Set<String>,
        serverWindows: [WindowServerInventory.Entry]? = nil,
        inactiveSpaceWindowIDs: Set<CGWindowID> = [],
        priority: AXCommandQueue.Priority = .interactive
    ) -> [WindowPreviewItem] {
        AXCommandQueue.shared.sync(priority: priority, label: "windowList.enumerate") {
            windowsOnQueue(
                forApplication: processID,
                userExclusions: userExclusions,
                serverWindows: serverWindows,
                inactiveSpaceWindowIDs: inactiveSpaceWindowIDs
            )
        }
    }

    static func tabTitles(in application: AXUIElement) -> [String] {
        AXCommandQueue.shared.sync(priority: .background, label: "windowList.tabs") {
            tabButtons(in: application).map(\.title)
        }
    }

    private struct RawElementRead {
        var element: AXUIElement
        var attributes: BatchedWindowAttributes
        var resolvedWindowID: CGWindowID?
    }

    private static func windowsOnQueue(
        forApplication processID: pid_t,
        userExclusions: Set<String>,
        serverWindows: [WindowServerInventory.Entry]?,
        inactiveSpaceWindowIDs: Set<CGWindowID>
    ) -> [WindowPreviewItem] {
        let application = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(application, applicationTimeout)
        let elements = AXElementReader.elements(kAXWindowsAttribute, from: application)
        guard !elements.isEmpty else { return [] }

        let running = NSRunningApplication(processIdentifier: processID)
        let bundleIdentifier = running?.bundleIdentifier
        let executableName = running?.executableURL?.lastPathComponent
        let appName = running?.localizedName ?? ""
        let isAppHidden = running?.isHidden == true
        let entries = serverWindows ?? WindowServerInventory.windows(of: processID)
        let serverByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.windowID, $0) })

        var claimedWindowIDs = Set<CGWindowID>()
        var reads: [RawElementRead] = []
        reads.reserveCapacity(elements.count)

        for element in elements {
            AXUIElementSetMessagingTimeout(element, windowEnumTimeout)
            let attributes = readWindowAttributes(of: element)
            let unclaimedEntries = entries.filter { !claimedWindowIDs.contains($0.windowID) }
            let windowID = resolveWindowID(
                directWindowID: attributes.windowNumber,
                title: attributes.title,
                frame: attributes.frame,
                serverWindows: unclaimedEntries
            )
            if let windowID {
                claimedWindowIDs.insert(windowID)
            }
            reads.append(RawElementRead(element: element, attributes: attributes, resolvedWindowID: windowID))
        }

        let appHasPrimaryWindow = reads.contains { read in
            SwitcherWindowPolicy.isPrimaryCandidate(
                read.attributes.role,
                subrole: read.attributes.subrole,
                isModal: read.attributes.isModal,
                frame: read.attributes.frame
            )
        }

        var items: [WindowPreviewItem] = []
        for read in reads {
            let attributes = read.attributes
            let windowID = read.resolvedWindowID
            let serverEntry = windowID.flatMap { serverByID[$0] }
            let isOnInactiveSpace = windowID.map { inactiveSpaceWindowIDs.contains($0) } ?? false

            let switcherCandidate = SwitcherWindowPolicy.AXCandidate(
                role: attributes.role,
                subrole: attributes.subrole,
                title: attributes.title,
                frame: attributes.frame,
                isMinimized: attributes.isMinimized,
                isFullScreen: attributes.isFullScreen == true,
                isModal: attributes.isModal,
                isAppHidden: isAppHidden,
                windowID: windowID,
                isOnScreenInServer: serverEntry?.isOnScreen,
                isOnInactiveSpace: isOnInactiveSpace
            )
            guard SwitcherWindowPolicy.shouldInclude(
                switcherCandidate,
                appHasPrimaryWindow: appHasPrimaryWindow,
                bundleIdentifier: bundleIdentifier,
                executableName: executableName,
                userExclusions: userExclusions
            ) else {
                continue
            }

            let isVisibleOnCurrentSpace = !attributes.isMinimized
                && !isOnInactiveSpace
                && (serverEntry?.isOnScreen ?? true)

            items.append(
                WindowPreviewItem(
                    id: WindowPreviewItem.identifier(processID: processID, windowID: windowID, element: read.element),
                    title: attributes.title.isEmpty ? (appName.isEmpty ? "window.list.untitled".localized : appName) : attributes.title,
                    isMinimized: attributes.isMinimized,
                    isOnScreen: isVisibleOnCurrentSpace,
                    frame: attributes.frame,
                    element: read.element,
                    processID: processID,
                    appName: appName,
                    bundleIdentifier: bundleIdentifier,
                    windowID: windowID
                )
            )
        }

        return items.sorted(by: ordering)
    }

    private static func readWindowAttributes(of element: AXUIElement) -> BatchedWindowAttributes {
        let directWindowNumber = PrivateWindowServerAPI.shared.windowID(of: element)
        var rawValues: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            element,
            batchedAttributeNames as CFArray,
            [],
            &rawValues
        )
        guard status == .success,
              let values = rawValues as? [AnyObject],
              values.count == batchedAttributeNames.count else {
            return readWindowAttributesIndividually(of: element, directWindowNumber: directWindowNumber)
        }

        let isMinimized = (values[0] as? Bool) ?? false
        let title = (values[1] as? String) ?? ""
        let isFullScreen = values[2] as? Bool
        let role = values[3] as? String
        let subrole = values[4] as? String
        let isModal = (values[7] as? Bool) ?? false

        let directFrame: CGRect?
        if let origin = cgPoint(from: values[5]), let size = cgSize(from: values[6]) {
            directFrame = CGRect(origin: origin, size: size)
        } else {
            directFrame = nil
        }

        let frame = directFrame ?? WindowFrameResolver.frame(of: element, title: title.isEmpty ? nil : title)?.frame

        return BatchedWindowAttributes(
            isMinimized: isMinimized,
            title: title,
            isFullScreen: isFullScreen,
            role: role,
            subrole: subrole,
            frame: frame,
            isModal: isModal,
            windowNumber: directWindowNumber
        )
    }

    private static func readWindowAttributesIndividually(
        of element: AXUIElement,
        directWindowNumber: CGWindowID?
    ) -> BatchedWindowAttributes {
        let isMinimized: Bool = AXElementReader.attribute(kAXMinimizedAttribute, from: element) ?? false
        let title: String = AXElementReader.attribute(kAXTitleAttribute, from: element) ?? ""
        let isFullScreen: Bool? = AXElementReader.attribute("AXFullScreen", from: element)
        let isModal: Bool = AXElementReader.attribute("AXModal", from: element) ?? false
        return BatchedWindowAttributes(
            isMinimized: isMinimized,
            title: title,
            isFullScreen: isFullScreen,
            role: AXElementReader.attribute(kAXRoleAttribute, from: element),
            subrole: AXElementReader.attribute(kAXSubroleAttribute, from: element),
            frame: WindowFrameResolver.frame(of: element)?.frame,
            isModal: isModal,
            windowNumber: directWindowNumber ?? WindowFrameResolver.windowNumber(of: element)
        )
    }

    private static func cgPoint(from raw: AnyObject) -> CGPoint? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeBitCast(raw, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgPoint else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
    }

    private static func cgSize(from raw: AnyObject) -> CGSize? {
        guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let axValue = unsafeBitCast(raw, to: AXValue.self)
        guard AXValueGetType(axValue) == .cgSize else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }

    // MARK: - Window identity

    /// The window's `CGWindowID`, or `nil` when it cannot be established.
    ///
    /// `AXWindowNumber` is the direct answer and most apps do not provide it, so the fallback is a
    /// geometry-and-title match against the WindowServer's own list. Returning `nil` is fine and
    /// expected: the window still appears, it just appears without a thumbnail.
    private static func resolveWindowID(
        directWindowID: CGWindowID?,
        title: String,
        frame: CGRect?,
        serverWindows: [WindowServerInventory.Entry]
    ) -> CGWindowID? {
        if let direct = directWindowID {
            return direct
        }
        guard !serverWindows.isEmpty else { return nil }

        if !title.isEmpty {
            let exact = serverWindows.filter { $0.title == title }
            if let match = bestMatch(in: exact, frame: frame) { return match.windowID }
        }
        return bestMatch(in: serverWindows, frame: frame)?.windowID
    }

    private static func bestMatch(
        in candidates: [WindowServerInventory.Entry],
        frame: CGRect?
    ) -> WindowServerInventory.Entry? {
        guard let frame else { return candidates.first }
        return candidates.min { lhs, rhs in
            distance(lhs.bounds, frame) < distance(rhs.bounds, frame)
        }
    }

    private static func distance(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        abs(lhs.minX - rhs.minX) + abs(lhs.minY - rhs.minY) + abs(lhs.width - rhs.width) + abs(lhs.height - rhs.height)
    }

    // MARK: - Ordering

    /// On-screen windows first, then by vertical position, then horizontal — the order macOS' own
    /// Window menu uses, so the list is where a user already expects to find things.
    private static func ordering(_ lhs: WindowPreviewItem, _ rhs: WindowPreviewItem) -> Bool {
        if lhs.isMinimized != rhs.isMinimized { return !lhs.isMinimized }
        let left = lhs.frame ?? .zero
        let right = rhs.frame ?? .zero
        if abs(left.minY - right.minY) > 1 { return left.minY < right.minY }
        return left.minX < right.minX
    }

    private static func resolved(_ item: WindowPreviewItem) -> WindowPreviewItem? {
        guard item.needsElementResolution else { return item }
        guard let windowID = item.windowID, let server = WindowServerInventory.info(for: windowID),
              server.processID == item.processID else { return nil }
        let application = AXUIElementCreateApplication(item.processID)
        AXUIElementSetMessagingTimeout(application, 0.12)
        let windows = AXElementReader.elements(kAXWindowsAttribute, from: application)
        let candidates = windows.map { element in
            AXUIElementSetMessagingTimeout(element, 0.08)
            return WindowPreviewMatchPolicy.Candidate(
                windowID: WindowFrameResolver.windowNumber(of: element),
                title: AXElementReader.attribute(kAXTitleAttribute, from: element),
                frame: WindowFrameResolver.frameFromAttributes(of: element)
            )
        }
        guard let index = WindowPreviewMatchPolicy.index(
            windowID: windowID, title: server.title, frame: server.bounds, candidates: candidates
        ) else { return nil }
        let element = windows[index]
        var resolved = item
        resolved.element = element
        resolved.needsElementResolution = false
        resolved.isMinimized = AXElementReader.attribute(kAXMinimizedAttribute, from: element) ?? false
        return resolved
    }

    // MARK: - Control

    /// Brings a window forward and gives it keyboard focus.
    ///
    /// `AXRaise` alone is not enough for a window of a background app: the application also has to
    /// be activated, or the raise happens behind whatever the user is actually looking at.
    @discardableResult
    static func focus(_ item: WindowPreviewItem) -> Bool {
        AXCommandQueue.shared.sync(label: "windowList.focus") {
            guard let resolved = resolved(item) else { return false }
            return focusOnQueue(resolved)
        }
    }

    /// The whole sequence a switch owes the user, in the order it has to happen:
    ///
    /// 1. a minimised window has to be ordered back in first — fronting it does not restore it, so
    ///    without this the Dock keeps its copy and the user arrives at nothing;
    /// 2. the WindowServer fronts the process *at that window*, which for another Space also moves
    ///    the user there (`frontWindowServer`);
    /// 3. the synthetic down makes it key — `AXMain` and `AXRaise` only move z-order, they do not
    ///    give a background window keyboard focus;
    /// 4. `AXMain`/`AXRaise`, which put the window on top of its own application's stack;
    /// 5. the Space the user left gets its front process back, or it comes back showing our window.
    private static func focusOnQueue(_ item: WindowPreviewItem) -> Bool {
        AXUIElementSetMessagingTimeout(item.element, actionTimeout)
        if item.isMinimized {
            _ = AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        // Read before step 2: once the switch has moved the user, the target window is on the active
        // Space and the Space that needs repairing is the one we are no longer looking at.
        let origin = item.windowID.flatMap { spaceReturn(processID: item.processID, windowID: $0) }
        var fronted = false
        if let windowID = item.windowID {
            fronted = frontWindowServer(processID: item.processID, windowID: windowID)
        }
        var focused = false
        if AXUIElementSetAttributeValue(item.element, kAXMainAttribute as CFString, kCFBooleanTrue) == .success {
            focused = true
        }
        if AXUIElementPerformAction(item.element, kAXRaiseAction as CFString) == .success {
            focused = true
        }
        restore(origin)
        if !fronted {
            // The private symbols are what move key focus and cross Spaces. Without them — the App
            // Store build, or a machine where a symbol is gone — activating the application is
            // everything that is left.
            NSRunningApplication(processIdentifier: item.processID)?.activate()
        }
        if !focused {
            logger.debug("Window refused both main and raise")
        }
        return focused || fronted
    }

    /// What a cross-Space switch owes the Space it is leaving.
    private struct SpaceReturn {
        var spaceID: UInt64
        var frontProcessID: pid_t
    }

    /// The Space a switch on `windowID` is about to leave, or `nil` when the window is on the Space
    /// the user is already looking at (and nothing is owed).
    private static func spaceReturn(processID: pid_t, windowID: CGWindowID) -> SpaceReturn? {
        let api = PrivateWindowServerAPI.shared
        guard api.isOnInactiveSpace(windowID: windowID),
              let spaceID = api.activeSpaceID(),
              let frontProcessID = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              frontProcessID != processID else { return nil }
        return SpaceReturn(spaceID: spaceID, frontProcessID: frontProcessID)
    }

    /// Fronts `processID` at `windowID` and makes that window key. `false` when the private symbols
    /// are unavailable or the WindowServer refused, which is the only case that falls back to
    /// activating the application.
    private static func frontWindowServer(processID: pid_t, windowID: CGWindowID) -> Bool {
        let api = PrivateWindowServerAPI.shared
        guard let switchToWindow = api.frontProcess(processID: processID, windowID: windowID) else { return false }
        api.makeKeyWindow(switchToWindow)
        return true
    }

    private static func restore(_ space: SpaceReturn?) {
        guard let space else { return }
        PrivateWindowServerAPI.shared.restoreFrontProcess(
            spaceID: space.spaceID, processID: space.frontProcessID
        )
    }

    @discardableResult
    static func minimize(_ item: WindowPreviewItem) -> Bool {
        AXCommandQueue.shared.sync(label: "windowList.minimize") {
            guard let item = resolved(item) else { return false }
            AXUIElementSetMessagingTimeout(item.element, actionTimeout)
            return AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanTrue) == .success
        }
    }

    @discardableResult
    static func deminimize(_ item: WindowPreviewItem) -> Bool {
        AXCommandQueue.shared.sync(label: "windowList.deminimize") {
            guard let item = resolved(item) else { return false }
            AXUIElementSetMessagingTimeout(item.element, actionTimeout)
            return AXUIElementSetAttributeValue(item.element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success
        }
    }

    /// Un-minimizes if needed, then focuses. What every preview surface does on a click.
    @discardableResult
    static func reveal(_ item: WindowPreviewItem) -> Bool {
        AXCommandQueue.shared.sync(label: "windowList.reveal") {
            guard let resolved = resolved(item) else {
                return revealUnresolved(item)
            }
            // `focusOnQueue` restores a minimised window itself, before anything fronts it.
            return focusOnQueue(resolved)
        }
    }

    /// A window that Accessibility hands back no element for.
    ///
    /// A WindowServer-only window of an application that publishes a partial or empty window list —
    /// tencent's clients and Swing applications behave this way — still has to be reachable: the
    /// click meant "show me this window", and activating the application is the part of that intent
    /// which can be honoured.
    ///
    /// Native window tabs are the case where more than that is possible, and Fork is the measured
    /// example: three repository windows, one `AXWindow`. The two hidden tabs are not windows to
    /// raise, they are tabs to switch to, and their tab buttons *are* addressable. Pressing one is
    /// what makes clicking those two preview cards do what the card promised.
    private static func revealUnresolved(_ item: WindowPreviewItem) -> Bool {
        if selectWindowTab(titled: item.title, processID: item.processID) {
            _ = activate(processID: item.processID)
            return true
        }
        // The window still names a WindowServer id, which is enough to front its process *at that
        // window* and make it key — the part of "show me this window" that also moves to its Space.
        // No `AXMain`/`AXRaise`: there is no element to send them to.
        if let windowID = item.windowID {
            let origin = spaceReturn(processID: item.processID, windowID: windowID)
            if frontWindowServer(processID: item.processID, windowID: windowID) {
                restore(origin)
                return true
            }
        }
        logger.debug("Window has no Accessibility element; activating the application")
        return activate(processID: item.processID)
    }

    private static func activate(processID: pid_t) -> Bool {
        guard let application = NSRunningApplication(processIdentifier: processID) else { return false }
        return application.activate()
    }

    // MARK: - Window tabs

    /// One tab button and the window title it holds.
    private struct TabButton {
        var element: AXUIElement
        var title: String
    }

    /// Switches to the window tab named `title`, when the application keeps its windows as tabs.
    private static func selectWindowTab(titled title: String, processID: pid_t) -> Bool {
        guard !title.isEmpty else { return false }
        let buttons = tabButtons(in: AXUIElementCreateApplication(processID))
        guard let index = WindowPreviewMatchPolicy.tabIndex(windowTitle: title, tabTitles: buttons.map(\.title)),
              AXUIElementPerformAction(buttons[index].element, kAXPressAction as CFString) == .success else {
            return false
        }
        logger.debug("Switched to a window tab instead of raising a window")
        return true
    }

    /// Every tab button of the application's windows.
    ///
    /// Bounded twice — by depth and by the number of elements read — because an unbounded walk of an
    /// application's Accessibility tree is a hang: a browser window's tree contains the whole page.
    /// A tab bar is chrome, so it sits within a couple of levels of its window, and content
    /// containers are never descended into.
    private static func tabButtons(in application: AXUIElement) -> [TabButton] {
        AXUIElementSetMessagingTimeout(application, actionTimeout)
        var buttons: [TabButton] = []
        var visited = 0
        for window in AXElementReader.elements(kAXWindowsAttribute, from: application) {
            var queue: [(element: AXUIElement, depth: Int)] = [(window, 0)]
            while !queue.isEmpty, visited < 240 {
                let (element, depth) = queue.removeFirst()
                visited += 1
                AXUIElementSetMessagingTimeout(element, actionTimeout)
                let role: String? = AXElementReader.attribute(kAXRoleAttribute, from: element)
                let subrole: String? = AXElementReader.attribute(kAXSubroleAttribute, from: element)
                if subrole == "AXTabButton" {
                    let title: String? = AXElementReader.attribute(kAXTitleAttribute, from: element)
                    if let title, !title.isEmpty {
                        buttons.append(TabButton(element: element, title: title))
                    }
                    continue
                }
                guard depth < 5, !contentRoles.contains(role ?? "") else { continue }
                for child in AXElementReader.elements(kAXChildrenAttribute, from: element) {
                    queue.append((child, depth + 1))
                }
            }
        }
        return buttons
    }

    /// Roles that hold content rather than window chrome. A tab bar is never inside one, and their
    /// subtrees are the part of an Accessibility tree measured in thousands of elements.
    private static let contentRoles: Set<String> = [
        "AXWebArea", "AXScrollArea", "AXTable", "AXOutline", "AXList", "AXTextArea", "AXStaticText"
    ]

    @discardableResult
    static func close(_ item: WindowPreviewItem) -> Bool {
        AXCommandQueue.shared.sync(label: "windowList.close") {
            guard let item = resolved(item) else { return false }
            return close(element: item.element)
        }
    }

    @discardableResult
    static func close(element: AXUIElement) -> Bool {
        AXCommandQueue.shared.sync(label: "windowList.close") { closeOnQueue(element) }
    }

    private static func closeOnQueue(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, actionTimeout)
        if let button: AXUIElement = AXElementReader.attribute(kAXCloseButtonAttribute, from: element) {
            AXUIElementSetMessagingTimeout(button, actionTimeout)
            if AXUIElementPerformAction(button, kAXPressAction as CFString) == .success { return true }
        }
        // `AXClose` has no constant in the public headers and is not implemented by every app, so
        // it is spelled out and treated as the optimistic path. The close *button* is the reliable
        // fallback, and reaching for it is what makes this work on Electron windows.
        if AXUIElementPerformAction(element, "AXClose" as CFString) == .success {
            return true
        }
        for child in AXElementReader.elements(kAXChildrenAttribute, from: element) {
            AXUIElementSetMessagingTimeout(child, actionTimeout)
            let subrole: String? = AXElementReader.attribute(kAXSubroleAttribute, from: child)
            if subrole == "AXCloseButton" {
                return AXUIElementPerformAction(child, kAXPressAction as CFString) == .success
            }
        }
        return false
    }
}
