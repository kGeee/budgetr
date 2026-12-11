import Foundation

/// What a background app refresh does, decided without touching the scheduler
/// (`BackgroundRefresh` in Services owns `BGTaskScheduler`; this is the part
/// worth unit-testing).
///
/// - **Standalone**: a normal, non-forced bank refresh, then the summary is
///   rebuilt on device (`CompanionStore.refresh()`). The SimpleFIN source still
///   throttles each connection to one request an hour, and a throttled
///   connection is silent (`BankRefreshCoordinator`), so a background wake never
///   spends the provider's ~24-a-day budget faster than the foreground could.
///   No first sync ever happens here: that is the forced fetch inside connect.
/// - **Paired**: fetch the Mac's latest summary from the relay, as before.
/// - **Neither** (first run, nothing chosen): nothing to do.
///
/// Every run is bounded by `budget`, under the ~30 s iOS gives an app-refresh
/// task, and the next request is submitted before the work starts so the chain
/// survives a run that is cut short.
enum BackgroundRefreshPolicy {
    enum Plan: Equatable {
        case nothing
        case relay
        case standalone
    }

    /// Our own ceiling on one run. iOS allows roughly 30 s and cancels the task
    /// when it runs out; stopping first leaves time to save what landed.
    static let budget: Duration = .seconds(25)

    static func plan(isStandalone: Bool, isPaired: Bool) -> Plan {
        if isStandalone { return .standalone }
        return isPaired ? .relay : .nothing
    }

    /// How soon to ask iOS for the next run (a floor; iOS picks the moment).
    ///
    /// Paired: every half hour, as before — the relay answers an idle check
    /// with a tiny 304. Standalone: every four hours. SimpleFIN itself only
    /// refreshes about once a day, so asking more often would spend the
    /// provider's daily request budget for nothing new.
    static func nextInterval(for plan: Plan) -> TimeInterval {
        switch plan {
        case .standalone: return 4 * 3600
        case .relay, .nothing: return 30 * 60
        }
    }

    enum Outcome<Value: Sendable>: Sendable {
        case finished(Value)
        case timedOut
    }

    /// Runs `work`, cancelling it if it outlasts `limit`. Cancellation is
    /// cooperative: the bank stack checks for it between connections and a
    /// URLSession request ends at once, so a timed-out run returns promptly.
    static func run<Value: Sendable>(
        within limit: Duration,
        _ work: @escaping @Sendable () async -> Value
    ) async -> Outcome<Value> {
        await withTaskGroup(of: Outcome<Value>.self) { group in
            group.addTask { .finished(await work()) }
            group.addTask {
                try? await Task.sleep(for: limit)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }
    }
}
