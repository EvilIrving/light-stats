//
//  KeyablePanel.swift
//  Light Stats
//

import AppKit

/// 无标题栏的浮动面板默认 `canBecomeKey` 返回 false，导致 `makeKeyAndOrderFront`
/// 无法设为 key window（控制台报 makeKeyWindow 警告），且配合 `hidesOnDeactivate`
/// 会在激活时立刻被隐藏。重写这两个属性以允许面板成为 key/main window。
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// 面板失去 key 焦点（点击外部 / 切换到别的菜单栏图标）时回调。
    /// 复刻 NSPopover .transient 的自动关闭行为。
    var onResignKey: (() -> Void)?

    /// 面板当前是否附着了系统 sheet（例如 SwiftUI `.alert` / `.sheet`）。
    var hasAttachedSheet: Bool {
        attachedSheet != nil || !sheets.isEmpty
    }

    /// 判断某个窗口是否属于本面板自身或其附着 sheet / 子窗口层级。
    func ownsWindow(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        if window === self || attachedSheet === window { return true }
        if sheets.contains(where: { $0 === window }) { return true }
        if childWindows?.contains(where: { $0 === window }) == true { return true }

        var cursor: NSWindow? = window
        for _ in 0..<8 {
            guard let parent = cursor?.sheetParent ?? cursor?.parent else { break }
            if parent === self { return true }
            cursor = parent
        }
        return false
    }

    /// 关闭面板前先结束所有附着 sheet，避免面板隐藏后残留卡死的弹窗。
    func endAttachedSheets(returnCode: NSApplication.ModalResponse = .cancel) {
        let activeSheets = sheets
        for sheet in activeSheets.reversed() {
            endSheet(sheet, returnCode: returnCode)
        }
        if let attached = attachedSheet, !activeSheets.contains(where: { $0 === attached }) {
            endSheet(attached, returnCode: returnCode)
        }
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }
}
