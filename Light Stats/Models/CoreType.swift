nonisolated enum CoreType: Sendable {
    case performance
    case efficiency
    case unknown

    var label: String {
        switch self {
        case .performance: return "P"
        case .efficiency: return "E"
        case .unknown: return ""
        }
    }
}
