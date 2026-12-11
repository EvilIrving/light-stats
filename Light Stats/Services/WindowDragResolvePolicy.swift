//
//  WindowDragResolvePolicy.swift
//  Light Stats
//
//  Pure decision seam for WindowDragMonitorService: ordinary clicks (< 4 pt travel)
//  never query Accessibility; attempt 0 resolves at the initial mouse-down point,
//  and bounded retries follow the moving pointer.
//

import CoreGraphics
import Foundation

nonisolated enum WindowDragResolvePolicy {

    static func resolvePoint(
        downPoint: CGPoint?,
        currentPoint: CGPoint,
        hasResolvedWindow: Bool,
        resolveInFlight: Bool,
        resolveAttempts: Int,
        lastResolveAt: TimeInterval,
        now: TimeInterval,
        activationDistance: CGFloat = 4,
        maximumAttempts: Int = 5,
        retryInterval: TimeInterval = 0.08
    ) -> CGPoint? {
        guard let downPoint else { return nil }
        let distance = hypot(currentPoint.x - downPoint.x, currentPoint.y - downPoint.y)
        guard distance >= activationDistance else { return nil }
        guard !hasResolvedWindow, !resolveInFlight, resolveAttempts < maximumAttempts else {
            return nil
        }
        if resolveAttempts > 0, now - lastResolveAt < retryInterval {
            return nil
        }
        return resolveAttempts == 0 ? downPoint : currentPoint
    }
}
