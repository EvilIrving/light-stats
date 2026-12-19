//
//  WindowPreviewCatalog.swift
//  Light Stats
//

import AppKit
import ApplicationServices

/// The window list every preview surface shows — the Dock hover preview, the ⌘Tab switcher, and the
/// menu bar's window list before them.
///
/// Accessibility decides which windows exist and `WindowPreviewMerge` adds the ones it cannot see;
/// see that type for why both layers are needed. This type only walks the running applications and
/// puts the two together.
nonisolated enum WindowPreviewCatalog {

    static func groups(exclusions: Set<String>, processID: pid_t? = nil) -> [ApplicationWindowGroup] {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let applications = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && $0.processIdentifier != ownPID
                && (processID == nil || $0.processIdentifier == processID)
                && !exclusions.contains($0.bundleIdentifier ?? "")
        }
        // True front-to-back stacking order on the active Space comes exclusively from
        // `.optionOnScreenOnly`; `.optionAll` mixes offscreen/cross-Space buffers out of Z-order.
        let onScreenServer = WindowServerInventory.onScreenWindows().filter(isPreviewable)
        let zOrderByWindowID = Dictionary(
            uniqueKeysWithValues: onScreenServer.enumerated().map { ($0.element.windowID, $0.offset) }
        )
        let previewableServer = WindowServerInventory.allWindows().filter(isPreviewable)
        let serverWindows = Dictionary(
            grouping: previewableServer,
            by: \.processID
        )
        let inactiveSpaceWindowIDs = PrivateWindowServerAPI.shared.windowIDsOnInactiveSpaces()
        return applications.compactMap { app in
            let entries = serverWindows[app.processIdentifier] ?? []
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            let accessibility = WindowListService.windows(
                forApplication: app.processIdentifier,
                userExclusions: exclusions,
                serverWindows: entries,
                inactiveSpaceWindowIDs: inactiveSpaceWindowIDs,
                priority: .background
            )
            let knownTabs = resolveKnownTabsIfNeeded(
                accessibility: accessibility,
                entries: entries,
                inactiveSpaceWindowIDs: inactiveSpaceWindowIDs,
                appElement: appElement
            )
            let merged = WindowPreviewMerge.items(
                accessibility: accessibility,
                serverWindows: entries,
                inactiveSpaceWindowIDs: inactiveSpaceWindowIDs,
                application: WindowPreviewMerge.Application(
                    processID: app.processIdentifier,
                    appName: app.localizedName ?? "",
                    bundleIdentifier: app.bundleIdentifier,
                    element: appElement
                ),
                knownTabTitles: knownTabs
            )
            let items = merged.map { item -> WindowPreviewItem in
                var tagged = item
                tagged.zOrderRank = item.windowID.flatMap { zOrderByWindowID[$0] }
                return tagged
            }
            guard !items.isEmpty else { return nil }
            return ApplicationWindowGroup(
                processID: app.processIdentifier,
                appName: app.localizedName ?? "",
                bundleIdentifier: app.bundleIdentifier,
                windows: items
            )
        }
    }

    static func isPreviewable(_ entry: WindowServerInventory.Entry) -> Bool {
        SwitcherWindowPolicy.isPreviewableServerEntry(entry)
    }

    private static func resolveKnownTabsIfNeeded(
        accessibility: [WindowPreviewItem],
        entries: [WindowServerInventory.Entry],
        inactiveSpaceWindowIDs: Set<CGWindowID>,
        appElement: AXUIElement
    ) -> [String] {
        let frames = accessibility.compactMap(\.frame)
        guard !frames.isEmpty else { return [] }
        let accountedIDs = Set(accessibility.compactMap(\.windowID))
        let hasSameFrameOffscreenCandidate = entries.contains { entry in
            guard !entry.isOnScreen,
                  !accountedIDs.contains(entry.windowID),
                  !inactiveSpaceWindowIDs.contains(entry.windowID),
                  let title = entry.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !title.isEmpty else {
                return false
            }
            return frames.contains { frame in
                abs(frame.minX - entry.bounds.minX) <= 1 && abs(frame.minY - entry.bounds.minY) <= 1
                    && abs(frame.width - entry.bounds.width) <= 1 && abs(frame.height - entry.bounds.height) <= 1
            }
        }
        guard hasSameFrameOffscreenCandidate else { return [] }
        return WindowListService.tabTitles(in: appElement)
    }
}
