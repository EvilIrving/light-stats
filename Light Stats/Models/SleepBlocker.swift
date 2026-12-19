import Foundation

nonisolated struct SleepBlocker: Identifiable, Sendable, Equatable {
    let pid: Int32
    let processName: String
    let preventsDisplaySleep: Bool

    var id: Int32 { pid }
}
