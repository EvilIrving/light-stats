import Foundation

nonisolated struct AIUsageCircuitBreakerPolicy: Sendable {

    enum CircuitTransition: Equatable, Sendable {
        case unchanged
        case tripped
        case recovered
    }

    enum RefreshTrigger: Sendable {
        case popoverOpen
        case timer
        case manual
    }

    struct ProviderEntry: Equatable, Sendable {
        var consecutiveFailures: Int = 0
        var lastSuccessAt: Date?
        var lastFailureAt: Date?
        var lastError: AIUsageError?
        var nextAllowedTimerFetchAt: Date?
        var nextAllowedPopoverFetchAt: Date?
        var suppressesBackgroundTimer: Bool = false

        var isCircuitTripped: Bool {
            guard let lastError else { return false }
            if AIUsageCircuitBreakerPolicy.tripsImmediately(lastError) {
                return true
            }
            return consecutiveFailures >= AIUsageCircuitBreakerPolicy.transientTripThreshold
        }
    }

    static let transientTripThreshold = 3
    private static let transientCooldowns: [TimeInterval] = [60, 180, 300, 900, 1_800]
    private static let authTimerCooldowns: [TimeInterval] = [300, 900, 1_800]
    private static let authPopoverCooldown: TimeInterval = 60
    private static let keychainDeniedPopoverCooldown: TimeInterval = 300

    private var entries: [AIProvider: ProviderEntry] = [:]

    func entry(for provider: AIProvider) -> ProviderEntry {
        entries[provider] ?? ProviderEntry()
    }

    func trippedProviders() -> [AIProvider: AIUsageError] {
        var result: [AIProvider: AIUsageError] = [:]
        for (provider, entry) in entries where entry.isCircuitTripped {
            if let error = entry.lastError {
                result[provider] = error
            }
        }
        return result
    }

    func shouldRefresh(
        _ provider: AIProvider,
        at now: Date,
        staleThreshold: TimeInterval,
        trigger: RefreshTrigger
    ) -> Bool {
        if trigger == .manual {
            return true
        }

        let state = entry(for: provider)
        switch trigger {
        case .timer:
            if state.suppressesBackgroundTimer {
                return false
            }
            if let nextAllowed = state.nextAllowedTimerFetchAt, now < nextAllowed {
                return false
            }
            return true
        case .popoverOpen:
            if let nextAllowed = state.nextAllowedPopoverFetchAt, now < nextAllowed {
                return false
            }
            guard let lastSuccess = state.lastSuccessAt else { return true }
            return now.timeIntervalSince(lastSuccess) > staleThreshold
        case .manual:
            return true
        }
    }

    @discardableResult
    mutating func recordSuccess(for provider: AIProvider, at fetchedAt: Date) -> CircuitTransition {
        let wasTripped = entries[provider]?.isCircuitTripped ?? false
        var state = entries[provider] ?? ProviderEntry()
        state.consecutiveFailures = 0
        state.lastSuccessAt = fetchedAt
        state.lastFailureAt = nil
        state.lastError = nil
        state.nextAllowedTimerFetchAt = nil
        state.nextAllowedPopoverFetchAt = nil
        state.suppressesBackgroundTimer = false
        entries[provider] = state
        return wasTripped ? .recovered : .unchanged
    }

    @discardableResult
    mutating func recordFailure(
        for provider: AIProvider,
        error: AIUsageError,
        at now: Date
    ) -> CircuitTransition {
        var state = entries[provider] ?? ProviderEntry()
        let wasTripped = state.isCircuitTripped
        state.consecutiveFailures += 1
        state.lastFailureAt = now
        state.lastError = error

        switch error {
        case .keychainAccessDenied:
            state.suppressesBackgroundTimer = true
            state.nextAllowedTimerFetchAt = nil
            state.nextAllowedPopoverFetchAt = now.addingTimeInterval(Self.keychainDeniedPopoverCooldown)
        case .credentialsMissing, .tokenExpired, .endpointNotFound:
            state.suppressesBackgroundTimer = false
            let timerCooldown = Self.cooldown(forFailureCount: state.consecutiveFailures, table: Self.authTimerCooldowns)
            state.nextAllowedTimerFetchAt = now.addingTimeInterval(timerCooldown)
            state.nextAllowedPopoverFetchAt = now.addingTimeInterval(Self.authPopoverCooldown)
        case .network, .decoding:
            state.suppressesBackgroundTimer = false
            let cooldown = Self.cooldown(forFailureCount: state.consecutiveFailures, table: Self.transientCooldowns)
            let nextAllowed = now.addingTimeInterval(cooldown)
            state.nextAllowedTimerFetchAt = nextAllowed
            state.nextAllowedPopoverFetchAt = nextAllowed
        }

        entries[provider] = state
        return (!wasTripped && state.isCircuitTripped) ? .tripped : .unchanged
    }

    mutating func reset(_ provider: AIProvider) {
        entries.removeValue(forKey: provider)
    }

    mutating func prune(keeping enabled: Set<AIProvider>) {
        entries = entries.filter { enabled.contains($0.key) }
    }

    private static func tripsImmediately(_ error: AIUsageError) -> Bool {
        switch error {
        case .credentialsMissing, .tokenExpired, .endpointNotFound, .keychainAccessDenied:
            return true
        case .network, .decoding:
            return false
        }
    }

    private static func cooldown(forFailureCount count: Int, table: [TimeInterval]) -> TimeInterval {
        let index = min(max(count - 1, 0), table.count - 1)
        return table[index]
    }
}
