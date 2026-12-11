import Foundation
import SwiftUI
#if os(iOS)
import BackgroundTasks
#endif

/// The one companion store the whole process shares.
///
/// The shell renders from it and the background refresh below writes to it, so
/// a summary fetched while the app was in the background is already on screen
/// when it comes forward — and two stores never race to send the same edits.
@MainActor
enum CompanionRuntime {
    static let store = CompanionStore()
}

/// Keeping the phone current on a schedule.
///
/// Three cadences, each as often as its situation allows:
///  - **On screen**: every minute (`foregroundInterval`). The relay answers
///    "not modified" with an ETag when the Mac has published nothing new, so
///    an idle check costs one small request.
///  - **In the background**: iOS's app-refresh task, asked for every half hour
///    when paired and every four hours in standalone mode.
///    The system decides when it actually runs — more often for an app that is
///    opened often, rarely or never in Low Power Mode or when Background App
///    Refresh is off. It is a best effort, not a clock.
///  - **Coming forward**: always, straight away (AppShell).
enum BackgroundRefresh {
    static let identifier = "com.budgetr.app.refresh"
    static let foregroundInterval: Duration = .seconds(60)

    /// Ask iOS for the next background refresh. Called when the app leaves the
    /// screen and again at the start of each refresh, so the chain never ends.
    /// Standalone asks less often than paired (`BackgroundRefreshPolicy`).
    @MainActor
    static func schedule() {
        #if os(iOS)
        let store = CompanionRuntime.store
        let plan = BackgroundRefreshPolicy.plan(isStandalone: store.isStandalone, isPaired: store.isPaired)
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: BackgroundRefreshPolicy.nextInterval(for: plan))
        // Fails on the simulator and when the user has turned Background App
        // Refresh off; either way there is nothing to do but carry on.
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    /// The background refresh itself — the same refresh the foreground runs:
    ///  - paired: send waiting edits, fetch the Mac's latest summary, cache it;
    ///  - standalone: a non-forced bank refresh (throttled per connection, a
    ///    rate limit is silent), then the summary is rebuilt and cached.
    /// Bounded by `BackgroundRefreshPolicy.budget`. When iOS expires the task
    /// first, SwiftUI cancels this one; the bank stack stops between
    /// connections and records nothing for a cancelled request, and whatever
    /// already landed in the ledger is picked up by the next rebuild.
    @MainActor
    static func run() async {
        schedule()
        let store = CompanionRuntime.store
        switch BackgroundRefreshPolicy.plan(isStandalone: store.isStandalone, isPaired: store.isPaired) {
        case .nothing:
            return
        case .relay, .standalone:
            _ = await BackgroundRefreshPolicy.run(within: BackgroundRefreshPolicy.budget) {
                await CompanionRuntime.store.refresh()
            }
        }
    }
}
