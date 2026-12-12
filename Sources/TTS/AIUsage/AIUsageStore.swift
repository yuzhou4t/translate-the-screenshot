import Foundation

@MainActor
final class AIUsageStore: ObservableObject {
    @Published private(set) var states: [AIUsageProviderID: AIUsageProviderViewState]
    @Published private(set) var isRefreshing = false

    private let settingsStore: AIUsageSettingsStore
    private let providerRegistry: any AIUsageProviderResolving
    private let userDefaults: UserDefaults
    private let snapshotCacheKey = "tts.aiUsage.snapshotCache.v2"
    private var refreshLoop: Task<Void, Never>?
    private var requestVersions: [AIUsageProviderID: Int] = [:]
    private var connectingProviders: Set<AIUsageProviderID> = []

    init(
        settingsStore: AIUsageSettingsStore,
        providerRegistry: any AIUsageProviderResolving,
        userDefaults: UserDefaults = .standard
    ) {
        self.settingsStore = settingsStore
        self.providerRegistry = providerRegistry
        self.userDefaults = userDefaults
        var cachedStates: [AIUsageProviderID: AIUsageProviderViewState] = [:]
        if let data = userDefaults.data(forKey: snapshotCacheKey),
           let snapshots = try? JSONDecoder().decode([AIUsageSnapshot].self, from: data) {
            for snapshot in snapshots.prefix(AIUsageProviderID.allCases.count) {
                // Earlier Cursor snapshots incorrectly treated the legacy dollar pool
                // as the current quota. Do not show that value while awaiting refresh.
                if snapshot.providerID == .cursor,
                   snapshot.metrics.contains(where: { $0.label == "套餐额度" }) { continue }
                cachedStates[snapshot.providerID] = AIUsageProviderViewState(
                    snapshot: snapshot,
                    failure: nil,
                    isRefreshing: false,
                    lastAttemptAt: nil
                )
            }
        }
        states = cachedStates
    }

    deinit {
        refreshLoop?.cancel()
    }

    var visibleProviderIDs: [AIUsageProviderID] {
        settingsStore.visibleProviderIDs
    }

    var latestUpdate: Date? {
        visibleProviderIDs.compactMap { states[$0]?.snapshot?.updatedAt }.max()
    }

    var normalCount: Int {
        visibleProviderIDs.filter { id in
            guard let state = states[id], let snapshot = state.snapshot else { return false }
            return state.failure == nil && !snapshot.needsAttention
        }.count
    }

    var attentionCount: Int {
        visibleProviderIDs.filter { id in
            guard let state = states[id] else { return false }
            if let failure = state.failure {
                return failure.category != .notConfigured
            }
            return state.snapshot?.needsAttention == true
        }.count
    }

    var unconfiguredCount: Int {
        visibleProviderIDs.filter { id in
            guard let state = states[id] else { return true }
            if let failure = state.failure {
                return failure.category == .notConfigured
            }
            return state.snapshot == nil
        }.count
    }

    func start() {
        guard refreshLoop == nil else { return }
        let detectedProviderIDs = providerRegistry.detectedProviderIDs()
        settingsStore.enableAntiGravityReplacementIfNeeded(
            isInstalled: detectedProviderIDs.contains(.gemini)
        )
        settingsStore.seedInitialProviderVisibility(detectedProviderIDs)
        settingsStore.enableDesktopProvidersIfNeeded(detected: detectedProviderIDs)
        refreshLoop = Task { [weak self] in
            await self?.refreshAll()
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .seconds(5 * 60))
                } catch {
                    return
                }
                await self?.refreshAll()
            }
        }
    }

    func staleProviderIDs(at now: Date) -> [AIUsageProviderID] {
        visibleProviderIDs.filter { id in
            guard let state = states[id] else { return true }
            guard !state.isRefreshing else { return false }
            guard let date = state.lastAttemptAt ?? state.snapshot?.updatedAt else { return true }
            return now.timeIntervalSince(date) > 60
        }
    }

    func refreshIfStale() {
        guard !isRefreshing else { return }
        let ids = staleProviderIDs(at: .now)
        guard !ids.isEmpty else { return }
        Task { [weak self] in await self?.refresh(ids) }
    }

    func refreshNow() {
        Task { [weak self] in await self?.refreshAll() }
    }

    /// A credential change invalidates in-flight results and the persisted snapshot immediately.
    /// It must work even while a different provider is holding the bulk refresh open.
    @discardableResult
    func credentialsDidChange(for id: AIUsageProviderID) -> Task<Void, Never>? {
        requestVersions[id, default: 0] += 1
        let version = requestVersions[id]
        states[id] = nil
        persistSnapshots()
        guard visibleProviderIDs.contains(id) else { return nil }
        return Task { [weak self] in
            guard let self, self.requestVersions[id] == version, self.visibleProviderIDs.contains(id) else { return }
            await self.refreshProvider(id)
        }
    }

    func refreshDetail(_ id: AIUsageProviderID) async {
        guard visibleProviderIDs.contains(id), !connectingProviders.contains(id),
              states[id]?.isRefreshing != true else { return }
        await refreshProvider(id)
    }

    func refreshAll() async {
        await refresh(visibleProviderIDs)
    }

    private func refresh(_ requested: [AIUsageProviderID]) async {
        guard !isRefreshing else { return }
        let visible = Set(visibleProviderIDs)
        let ids = requested.filter {
            visible.contains($0) && !connectingProviders.contains($0) && states[$0]?.isRefreshing != true
        }
        guard !ids.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        var providers: [(AIUsageProviderID, Int, any AIUsageProvider)] = []
        for id in ids {
            requestVersions[id, default: 0] += 1
            let version = requestVersions[id]!
            do {
                let provider = try providerRegistry.makeProvider(for: id)
                providers.append((id, version, provider))
                var state = states[id] ?? .empty
                state.isRefreshing = true
                state.failure = nil
                states[id] = state
            } catch let failure as AIUsageFailure {
                applyFailure(failure, to: id)
            } catch {
                applyFailure(.unavailable("暂时无法准备该服务商。"), to: id)
            }
        }

        await withTaskGroup(of: (AIUsageProviderID, Int, Result<AIUsageSnapshot, AIUsageFailure>).self) { group in
            for (id, version, provider) in providers {
                group.addTask {
                    do {
                        return (id, version, .success(try await provider.fetchUsage()))
                    } catch let failure as AIUsageFailure {
                        return (id, version, .failure(failure))
                    } catch is CancellationError {
                        return (id, version, .failure(.unavailable("刷新已取消。")))
                    } catch {
                        return (id, version, .failure(.unavailable("暂时无法读取该服务商额度。")))
                    }
                }
            }

            for await (id, version, result) in group {
                guard requestVersions[id] == version else { continue }
                switch result {
                case .success(let snapshot):
                    states[id] = AIUsageProviderViewState(
                        snapshot: snapshot,
                        failure: nil,
                        isRefreshing: false,
                        lastAttemptAt: .now
                    )
                case .failure(let failure):
                    applyFailure(failure, to: id)
                }
            }
        }
        persistSnapshots()
    }

    @discardableResult
    func connectDesktopProvider(_ id: AIUsageProviderID) async -> Bool {
        guard id == .cursor || id == .grokBot, !connectingProviders.contains(id) else { return false }
        connectingProviders.insert(id)
        requestVersions[id, default: 0] += 1
        defer { connectingProviders.remove(id) }
        var state = states[id] ?? .empty
        state.isRefreshing = true
        state.failure = nil
        states[id] = state
        do {
            _ = try await Task.detached(priority: .utility) {
                try DesktopAIUsageCredentials.accessToken(for: id, allowInteraction: true)
            }.value
            await refreshProvider(id)
            return states[id]?.failure == nil && states[id]?.snapshot != nil
        } catch let failure as AIUsageFailure {
            applyFailure(failure, to: id)
        } catch {
            applyFailure(.unavailable("暂时无法连接 \(id.displayName)。"), to: id)
        }
        return false
    }

    func refreshProvider(_ id: AIUsageProviderID) async {
        requestVersions[id, default: 0] += 1
        let version = requestVersions[id]!
        var state = states[id] ?? .empty
        state.isRefreshing = true
        state.failure = nil
        states[id] = state
        do {
            let snapshot = try await providerRegistry.makeProvider(for: id).fetchUsage()
            guard requestVersions[id] == version else { return }
            states[id] = AIUsageProviderViewState(snapshot: snapshot, failure: nil, isRefreshing: false, lastAttemptAt: .now)
        } catch let failure as AIUsageFailure {
            guard requestVersions[id] == version else { return }
            applyFailure(failure, to: id)
        } catch {
            guard requestVersions[id] == version else { return }
            applyFailure(.unavailable("暂时无法读取该服务商额度。"), to: id)
        }
        persistSnapshots()
    }

    private func applyFailure(_ failure: AIUsageFailure, to id: AIUsageProviderID) {
        var state = states[id] ?? .empty
        state.failure = failure
        state.isRefreshing = false
        state.lastAttemptAt = .now
        states[id] = state
        print("ai usage refresh: provider=\(id.rawValue), category=\(failure.category.rawValue)")
    }

    private func persistSnapshots() {
        let snapshots = AIUsageProviderID.allCases.compactMap { states[$0]?.snapshot }
        if let data = try? JSONEncoder().encode(snapshots) {
            userDefaults.set(data, forKey: snapshotCacheKey)
        }
    }
}
