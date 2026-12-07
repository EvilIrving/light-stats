import Foundation

nonisolated enum RunnerSpeedPolicy {
    static let baselineFramesPerSecond: Double = 2.0

    static func normalizedLoad(
        metric: RunnerDriverMetric,
        cpu: Double,
        gpu: Double?,
        memory: Double,
        networkBytesPerSecond: Double,
        healthScore: Int
    ) -> Double {
        switch metric {
        case .cpu:
            return clampPercent(cpu)
        case .gpu:
            return clampPercent(gpu ?? 0)
        case .memory:
            return clampPercent(memory)
        case .network:
            guard !networkBytesPerSecond.isNaN, networkBytesPerSecond > 0 else { return 0 }
            if networkBytesPerSecond.isInfinite { return 100 }
            return clampPercent(25.0 * log10(networkBytesPerSecond / 10_000.0))
        case .composite:
            return Double(100 - min(max(healthScore, 0), 100))
        }
    }

    static func normalizedLoad(for metric: RunnerDriverMetric, snapshot: StatusBarSnapshot) -> Double {
        let totalNetwork = max(snapshot.upload, 0) + max(snapshot.download, 0)
        return normalizedLoad(
            metric: metric,
            cpu: snapshot.cpu,
            gpu: snapshot.gpu,
            memory: snapshot.memory,
            networkBytesPerSecond: totalNetwork,
            healthScore: snapshot.health.score
        )
    }

    static func playbackRate(
        loadPercent: Double,
        slowDownUnderLoad: Bool,
        reduceMotion: Bool
    ) -> RunnerPlaybackRate {
        let clamped = clampPercent(loadPercent)
        if reduceMotion {
            return RunnerPlaybackRate(loadPercent: clamped, layerSpeed: 0, framesPerSecond: 0)
        }
        let cpuValue = min(max(clamped / 5.0, 1.0), 20.0)
        let speed = slowDownUnderLoad ? 0.5 * (21.0 - cpuValue) : cpuValue
        return RunnerPlaybackRate(
            loadPercent: clamped,
            layerSpeed: Float(speed),
            framesPerSecond: speed * baselineFramesPerSecond
        )
    }

    static func formattedNetworkSpeed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond.isFinite, bytesPerSecond > 0 else { return "0 B/s" }
        if bytesPerSecond >= 1_000_000_000 {
            return String(format: "%.1f GB/s", bytesPerSecond / 1_000_000_000)
        }
        if bytesPerSecond >= 1_000_000 {
            return String(format: "%.1f MB/s", bytesPerSecond / 1_000_000)
        }
        if bytesPerSecond >= 1_000 {
            return String(format: "%.0f KB/s", bytesPerSecond / 1_000)
        }
        return String(format: "%.0f B/s", bytesPerSecond)
    }

    static func formattedMetricReadout(metric: RunnerDriverMetric, snapshot: StatusBarSnapshot) -> String {
        let label = metric.shortTitleKey.localized
        switch metric {
        case .cpu:
            return "\(label) \(Int(clampPercent(snapshot.cpu).rounded()))%"
        case .gpu:
            guard let gpu = snapshot.gpu else { return "\(label) —" }
            return "\(label) \(Int(clampPercent(gpu).rounded()))%"
        case .memory:
            return "\(label) \(Int(clampPercent(snapshot.memory).rounded()))%"
        case .network:
            let totalNetwork = max(snapshot.upload, 0) + max(snapshot.download, 0)
            return "\(label) \(formattedNetworkSpeed(totalNetwork))"
        case .composite:
            return "\(label) \(min(max(snapshot.health.score, 0), 100))"
        }
    }

    private static func clampPercent(_ value: Double) -> Double {
        guard !value.isNaN else { return 0 }
        return min(max(value, 0), 100)
    }
}
