import Foundation
import Combine
import os

@MainActor
final class AIUsageMonitor: ObservableObject {

    static let shared = AIUsageMonitor()

    @Published private(set) var states: [AIProvider: ProviderFetchState] = [:]
    @Published private(set) var refreshingProviders: Set<AIProvider> = []

    private var timer: Timer?
    private var cancellables = Set<AnyCancellable>()
    private var requestIDs: [AIProvider: UUID] = [:]
    private var inFlight: Set<AIProvider> = []
    private var knownEnabledProviders: Set<AIProvider> = []
    private var isPopoverVisible = false
    private var circuitBreaker = AIUsageCircuitBreakerPolicy()
    private let settings = SettingsManager.shared
    private static let log = AppLogger(category: "AIUsageMonitor")

    private let popoverStaleThreshold: TimeInterval = 60

    private init() {}

    func start(fetchImmediately: Bool = false) {
        settings.$enabledAIProviders
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.reconfigureTimer(fetchStaleProvidersNow: self.isPopoverVisible)
            }
            .store(in: &cancellables)

        reconfigureTimer(fetchStaleProvidersNow: fetchImmediately)
    }

    func setPopoverVisible(_ isVisible: Bool) {
        guard isPopoverVisible != isVisible else {
            if isVisible {
                refreshIfStale()
            }
            return
        }
        isPopoverVisible = isVisible
        reconfigureTimer(fetchStaleProvidersNow: isVisible)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refreshIfStale() {
        let now = Date()
        for provider in enabledProviders {
            guard circuitBreaker.shouldRefresh(
                provider,
                at: now,
                staleThreshold: popoverStaleThreshold,
                trigger: .popoverOpen
            ) else { continue }
            refresh(provider)
        }
    }

    func retry(_ provider: AIProvider) {
        guard enabledProviders.contains(provider) else { return }
        circuitBreaker.reset(provider)
        UsageProviderRegistry.resetCredentialCache(provider)
        refresh(provider)
    }

    func credentialsChanged(for provider: AIProvider, hasToken: Bool) {
        requestIDs[provider] = nil
        inFlight.remove(provider)
        refreshingProviders.remove(provider)
        circuitBreaker.reset(provider)
        UsageProviderRegistry.resetCredentialCache(provider)
        setState(hasToken ? .idle : .error(.credentialsMissing), for: provider)
        if hasToken, enabledProviders.contains(provider) {
            refresh(provider)
        }
    }

    func state(for provider: AIProvider) -> ProviderFetchState {
        states[provider] ?? .idle
    }

    private var enabledProviders: [AIProvider] {
        AIUsageCatalog.providers.map(\.id).filter { settings.isAIProviderEnabled($0) }
    }

    private func reconfigureTimer(fetchStaleProvidersNow: Bool) {
        timer?.invalidate()
        timer = nil

        let enabled = enabledProviders
        let enabledSet = Set(enabled)
        let disabledProviders = Set(requestIDs.keys).union(inFlight).union(knownEnabledProviders).subtracting(enabledSet)
        for provider in disabledProviders {
            requestIDs[provider] = nil
            inFlight.remove(provider)
            refreshingProviders.remove(provider)
            circuitBreaker.reset(provider)
        }
        let newlyEnabled = enabledSet.subtracting(knownEnabledProviders)
        for provider in newlyEnabled {
            circuitBreaker.reset(provider)
        }
        knownEnabledProviders = enabledSet
        circuitBreaker.prune(keeping: enabledSet)
        guard !enabled.isEmpty else { return }

        if isPopoverVisible {
            let scheduled = Timer.scheduledTimer(
                withTimeInterval: AppConfig.aiUsageRefreshInterval,
                repeats: true
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshEligible(trigger: .timer)
                }
            }
            scheduled.tolerance = AppConfig.aiUsageRefreshInterval * 0.1
            timer = scheduled
        }
        if fetchStaleProvidersNow {
            refreshEligible(trigger: .popoverOpen)
        }
    }

    private func refreshEligible(trigger: AIUsageCircuitBreakerPolicy.RefreshTrigger) {
        let now = Date()
        for provider in enabledProviders {
            guard circuitBreaker.shouldRefresh(
                provider,
                at: now,
                staleThreshold: popoverStaleThreshold,
                trigger: trigger
            ) else { continue }
            refresh(provider)
        }
    }

    private func refresh(_ provider: AIProvider) {
        guard !inFlight.contains(provider) else { return }
        inFlight.insert(provider)
        let requestID = UUID()
        requestIDs[provider] = requestID
        var nextRefreshing = refreshingProviders
        nextRefreshing.insert(provider)
        refreshingProviders = nextRefreshing

        Task { [weak self] in
            let result: Result<ProviderUsageSnapshot, AIUsageError>
            do {
                let snapshot = try await UsageProviderRegistry.fetch(provider)
                result = .success(snapshot)
            } catch let error as AIUsageError {
                result = .failure(error)
            } catch {
                Self.log.notice("\(provider.rawValue) fetch failed: \(error)")
                result = .failure(.network)
            }

            await MainActor.run { [weak self] in
                guard let self, self.requestIDs[provider] == requestID else { return }
                self.requestIDs[provider] = nil
                self.handle(result, for: provider)
            }
        }
    }

    private func handle(_ result: Result<ProviderUsageSnapshot, AIUsageError>, for provider: AIProvider) {
        inFlight.remove(provider)
        var nextRefreshing = refreshingProviders
        nextRefreshing.remove(provider)
        refreshingProviders = nextRefreshing
        guard enabledProviders.contains(provider) else { return }

        let newState: ProviderFetchState
        switch result {
        case .success(let snapshot):
            let transition = circuitBreaker.recordSuccess(for: provider, at: snapshot.fetchedAt)
            if transition == .recovered {
                DiagnosticLogService.recordState(
                    level: .info,
                    category: "ai.usage",
                    action: "circuitRecovered",
                    identity: provider.rawValue,
                    fields: ["provider": .publicValue(provider.rawValue)]
                )
            }
            let windows = snapshot.windows.map {
                "\($0.label)|usedPercent=\($0.usedPercent)|resetsAt=\($0.resetsAt?.timeIntervalSince1970.description ?? "unavailable")"
            }.joined(separator: ";")
            DiagnosticLogService.recordSample(
                category: "ai.usage",
                action: "collected",
                fields: ["provider": .privateValue(provider.rawValue), "windows": .privateValue(windows)]
            )
            var probeFields: [String: DiagnosticLogService.Field] = [
                "windowCount": .privateValue(.integer(Int64(snapshot.windows.count)))
            ]
            if let balance = snapshot.balance {
                probeFields["currency"] = .privateValue(balance.currency)
                probeFields["total"] = .privateValue(balance.total)
            }
            DiagnosticLogService.recordProbe(
                component: "AIUsageMonitor",
                operation: "providerUsage",
                identity: provider.rawValue,
                status: .success,
                reasonCode: "snapshotLoaded",
                source: provider.rawValue,
                fields: probeFields
            )
            newState = .loaded(snapshot)
        case .failure(let error):
            let transition = circuitBreaker.recordFailure(for: provider, error: error, at: Date())
            if transition == .tripped {
                DiagnosticLogService.recordState(
                    level: .warning,
                    category: "ai.usage",
                    action: "circuitTripped",
                    identity: provider.rawValue,
                    fields: [
                        "provider": .publicValue(provider.rawValue),
                        "reason": .publicValue(error.logDescription)
                    ]
                )
            }
            DiagnosticLogService.recordProbe(
                component: "AIUsageMonitor",
                operation: "providerUsage",
                identity: provider.rawValue,
                status: .unavailable,
                reasonCode: error.logDescription,
                source: provider.rawValue
            )
            newState = .error(error)
        }

        setState(newState, for: provider)
    }

    private func setState(_ state: ProviderFetchState, for provider: AIProvider) {
        var next = states
        next[provider] = state
        states = next
    }
}

private extension AIUsageError {
    var logDescription: String {
        switch self {
        case .credentialsMissing: return "credentialsMissing"
        case .tokenExpired: return "tokenExpired"
        case .network: return "network"
        case .decoding: return "decoding"
        case .endpointNotFound: return "endpointNotFound"
        case .keychainAccessDenied: return "keychainAccessDenied"
        }
    }
}
