//
//  CleanupDragController.swift
//  Light Stats
//
//  Coordinates 1:1 pointer tracking, spring settling, velocity transfer, and cursor state
//  for Cleanup's drag-to-pin / drag-to-unpin interactions.
//

import AppKit
import Combine
import Foundation

@MainActor
final class CleanupDragController: ObservableObject {

    enum DragIntent: Equatable {
        case pin
        case unpin
    }

    enum Phase: Equatable {
        case idle
        case dragging
        case settling(committed: Bool)
    }

    @Published private(set) var draggedApp: AppGroup?
    @Published private(set) var dragIntent: DragIntent = .pin
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var overlayOrigin: CGPoint = .zero
    @Published private(set) var overlaySize: CGSize = .zero
    @Published private(set) var overlayScale: CGFloat = 1.0
    @Published private(set) var overlayOpacity: Double = 1.0
    @Published private(set) var overlayLiftProgress: Double = 0.0
    @Published private(set) var isDropTargetHighlighted: Bool = false
    @Published private(set) var isUnpinTargetActive: Bool = false
    @Published private(set) var dropTargetScale: CGFloat = 1.0
    @Published private(set) var dropTargetHighlightProgress: Double = 0.0

    var pinnedHeaderFrame: CGRect = .zero
    var pinnedSectionFrame: CGRect = .zero
    var rowFrames: [pid_t: CGRect] = [:]

    var isActivelyDraggingForPin: Bool {
        phase == .dragging && dragIntent == .pin
    }

    func isPlaceholder(for pid: pid_t) -> Bool {
        guard draggedApp?.id == pid else { return false }
        switch phase {
        case .dragging, .settling(committed: false):
            return true
        case .idle, .settling(committed: true):
            return false
        }
    }

    private var startFrame: CGRect = .zero
    private var lastPointerLocation: CGPoint = .zero
    private var pointerTracker = CleanupDragPhysics.PointerTracker()
    private var springClock = CleanupDragPhysics.SpringClock()
    private var timer: Timer?
    private var isClosedHandCursorPushed = false

    // Spring indices: 0 = x, 1 = y, 2 = scale, 3 = opacity, 4 = lift, 5 = targetScale, 6 = targetHighlight
    private var springs: [CleanupDragPhysics.Spring] = [
        .init(position: 0, preset: .defaultPosition),
        .init(position: 0, preset: .defaultPosition),
        .init(position: 1, preset: .liftScale),
        .init(position: 1, preset: .gentle),
        .init(position: 0, preset: .gentle),
        .init(position: 1, preset: .dropTarget),
        .init(position: 0, preset: .dropTarget)
    ]

    private enum Slot {
        static let posX = 0
        static let posY = 1
        static let scale = 2
        static let opacity = 3
        static let lift = 4
        static let targetScale = 5
        static let targetHighlight = 6
    }

    private let tickInterval: TimeInterval = 1.0 / 120.0

    deinit {
        timer?.invalidate()
    }

    func updateDrag(
        app: AppGroup,
        intent: DragIntent,
        translation: CGSize,
        pointerLocation: CGPoint
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        if phase != .dragging || draggedApp?.id != app.id {
            beginDrag(app: app, intent: intent, translation: translation, pointerLocation: pointerLocation, at: now)
        }

        lastPointerLocation = pointerLocation
        let visualX = startFrame.origin.x + CleanupDragPhysics.rubberBand(translation.width)
        let visualY = startFrame.origin.y + translation.height

        springs[Slot.posX].setImmediate(Double(visualX))
        springs[Slot.posY].setImmediate(Double(visualY))
        pointerTracker.push(CGPoint(x: visualX, y: visualY), at: now)

        let rowCenter = CGPoint(
            x: visualX + overlaySize.width / 2,
            y: visualY + overlaySize.height / 2
        )
        let targetingPin = intent == .pin && CleanupDragPhysics.isTargetingPinZone(
            pointer: pointerLocation,
            rowCenter: rowCenter,
            pinnedHeaderFrame: pinnedHeaderFrame
        )
        let targetingUnpin = intent == .unpin && CleanupDragPhysics.isTargetingUnpinZone(
            pointer: pointerLocation,
            rowCenter: rowCenter,
            pinnedSectionFrame: pinnedSectionFrame
        )

        isDropTargetHighlighted = targetingPin
        isUnpinTargetActive = targetingUnpin

        springs[Slot.targetScale].destination = targetingPin
            ? CleanupDragPhysics.Constants.dropTargetActiveScale
            : 1.0
        springs[Slot.targetHighlight].destination = targetingPin ? 1.0 : 0.0
        springs[Slot.scale].destination = (targetingPin || targetingUnpin)
            ? CleanupDragPhysics.Constants.hoverDropScale
            : CleanupDragPhysics.Constants.liftedScale

        if ReduceMotionPreference.isEnabled {
            springs[Slot.scale].snapToDestination()
            springs[Slot.opacity].snapToDestination()
            springs[Slot.lift].snapToDestination()
            springs[Slot.targetScale].snapToDestination()
            springs[Slot.targetHighlight].snapToDestination()
        }

        publishSpringState()
        ensureTimerRunning()
    }

    func endDrag(
        onPin: (AppGroup) -> Void,
        onUnpin: (AppGroup) -> Void
    ) {
        guard phase == .dragging, let app = draggedApp else { return }
        let now = ProcessInfo.processInfo.systemUptime
        popClosedHandCursorIfNeeded()

        let releaseVelocity = pointerTracker.velocity(at: now)
        pointerTracker.reset()

        let currentCenter = CGPoint(
            x: overlayOrigin.x + overlaySize.width / 2,
            y: overlayOrigin.y + overlaySize.height / 2
        )

        let shouldPin = dragIntent == .pin && CleanupDragPhysics.isTargetingPinZone(
            pointer: lastPointerLocation,
            rowCenter: currentCenter,
            pinnedHeaderFrame: pinnedHeaderFrame
        )
        let shouldUnpin = dragIntent == .unpin && CleanupDragPhysics.isTargetingUnpinZone(
            pointer: lastPointerLocation,
            rowCenter: currentCenter,
            pinnedSectionFrame: pinnedSectionFrame
        )

        isDropTargetHighlighted = false
        isUnpinTargetActive = false
        springs[Slot.targetScale].destination = 1.0
        springs[Slot.targetHighlight].destination = 0.0
        springs[Slot.lift].destination = 0.0

        // Transfer trailing 100ms release velocity into settling springs.
        springs[Slot.posX].velocity += Double(releaseVelocity.dx)
        springs[Slot.posY].velocity += Double(releaseVelocity.dy)

        if shouldPin {
            onPin(app)
            springs[Slot.posX].destination = Double(pinnedHeaderFrame.origin.x)
            springs[Slot.posY].destination = Double(pinnedHeaderFrame.origin.y)
            springs[Slot.scale].destination = 0.94
            springs[Slot.opacity].destination = 0.0
            phase = .settling(committed: true)
        } else if shouldUnpin {
            onUnpin(app)
            springs[Slot.posX].destination = Double(startFrame.origin.x)
            springs[Slot.posY].destination = Double(overlayOrigin.y + 14)
            springs[Slot.scale].destination = 0.96
            springs[Slot.opacity].destination = 0.0
            phase = .settling(committed: true)
        } else {
            let returnOrigin = rowFrames[app.id]?.origin ?? startFrame.origin
            springs[Slot.posX].destination = Double(returnOrigin.x)
            springs[Slot.posY].destination = Double(returnOrigin.y)
            springs[Slot.scale].destination = 1.0
            springs[Slot.opacity].destination = 1.0
            phase = .settling(committed: false)
        }

        if ReduceMotionPreference.isEnabled {
            finishSettling()
            return
        }

        springClock.reset()
        ensureTimerRunning()
    }

    func cancel() {
        stopTimer()
        popClosedHandCursorIfNeeded()
        pointerTracker.reset()
        springClock.reset()
        isDropTargetHighlighted = false
        isUnpinTargetActive = false
        draggedApp = nil
        phase = .idle
        springs[Slot.scale].setImmediate(1.0)
        springs[Slot.opacity].setImmediate(1.0)
        springs[Slot.lift].setImmediate(0.0)
        springs[Slot.targetScale].setImmediate(1.0)
        springs[Slot.targetHighlight].setImmediate(0.0)
        publishSpringState()
    }

    // MARK: - Internals

    private func beginDrag(
        app: AppGroup,
        intent: DragIntent,
        translation: CGSize,
        pointerLocation: CGPoint,
        at now: TimeInterval
    ) {
        let measuredFrame = rowFrames[app.id]
        let fallbackOrigin = CGPoint(
            x: 16,
            y: pointerLocation.y - translation.height - 17
        )
        let isInterruptingSameApp = phase != .idle && draggedApp?.id == app.id
        let originFrame: CGRect
        if isInterruptingSameApp {
            originFrame = CGRect(origin: overlayOrigin, size: overlaySize)
        } else {
            originFrame = measuredFrame ?? CGRect(
                origin: fallbackOrigin,
                size: CGSize(width: 328, height: 34)
            )
        }

        draggedApp = app
        dragIntent = intent
        phase = .dragging
        startFrame = originFrame
        overlaySize = originFrame.size
        pointerTracker.reset()
        springClock.reset()

        springs[Slot.posX].setImmediate(Double(originFrame.origin.x))
        springs[Slot.posY].setImmediate(Double(originFrame.origin.y))
        if !isInterruptingSameApp {
            springs[Slot.scale].setImmediate(1.0)
            springs[Slot.opacity].setImmediate(1.0)
            springs[Slot.lift].setImmediate(0.0)
        }
        springs[Slot.scale].destination = CleanupDragPhysics.Constants.liftedScale
        springs[Slot.opacity].destination = CleanupDragPhysics.Constants.liftedOpacity
        springs[Slot.lift].destination = 1.0
        springs[Slot.targetScale].destination = 1.0
        springs[Slot.targetHighlight].destination = 0.0

        pointerTracker.push(originFrame.origin, at: now)
        pushClosedHandCursorIfNeeded()
    }

    private func ensureTimerRunning() {
        guard timer == nil else { return }
        let scheduled = Timer(timeInterval: tickInterval, repeats: true) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.stepFrame()
            }
        }
        scheduled.tolerance = tickInterval / 4
        RunLoop.main.add(scheduled, forMode: .common)
        timer = scheduled
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func stepFrame() {
        let now = ProcessInfo.processInfo.systemUptime
        let stillAnimating = CleanupDragPhysics.stepSprings(
            &springs,
            at: now,
            clock: &springClock,
            reduceMotion: ReduceMotionPreference.isEnabled
        )
        publishSpringState()

        if case .settling = phase, !stillAnimating {
            finishSettling()
        } else if !stillAnimating {
            stopTimer()
        }
    }

    private func finishSettling() {
        stopTimer()
        springClock.reset()
        springs[Slot.scale].setImmediate(1.0)
        springs[Slot.opacity].setImmediate(1.0)
        springs[Slot.lift].setImmediate(0.0)
        springs[Slot.targetScale].setImmediate(1.0)
        springs[Slot.targetHighlight].setImmediate(0.0)
        draggedApp = nil
        phase = .idle
        publishSpringState()
    }

    private func publishSpringState() {
        overlayOrigin = CGPoint(x: springs[Slot.posX].position, y: springs[Slot.posY].position)
        overlayScale = CGFloat(springs[Slot.scale].position)
        overlayOpacity = min(max(springs[Slot.opacity].position, 0), 1)
        overlayLiftProgress = min(max(springs[Slot.lift].position, 0), 1)
        dropTargetScale = CGFloat(springs[Slot.targetScale].position)
        dropTargetHighlightProgress = min(max(springs[Slot.targetHighlight].position, 0), 1)
    }

    private func pushClosedHandCursorIfNeeded() {
        guard !isClosedHandCursorPushed else { return }
        NSCursor.closedHand.push()
        isClosedHandCursorPushed = true
    }

    private func popClosedHandCursorIfNeeded() {
        guard isClosedHandCursorPushed else { return }
        NSCursor.pop()
        isClosedHandCursorPushed = false
    }
}
