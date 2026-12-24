import Foundation

extension StepTrackingService {
    /// Pure decision for the widget-reload throttle, testable without `WidgetCenter`.
    ///
    /// Rules (in order):
    /// 1. Never reloaded yet → reload.
    /// 2. Day changed since the last push → reload (defeats the post-midnight blackout where
    ///    `0 - yesterdaysTotal < 0` and the delta guard suppresses the reload, leaving the
    ///    home-screen widget stuck on yesterday's count for up to 5 minutes).
    /// 3. Within 5-minute throttle AND step delta &lt; 200 → skip.
    /// 4. Otherwise → reload.
    static func shouldReloadWidgets(
        lastReloadAt: Date?,
        lastReloadSteps: Int?,
        newSteps: Int,
        lastReloadMode: ActivityTrackingMode? = nil,
        newMode: ActivityTrackingMode? = nil,
        now: Date,
        calendar: Calendar = .autoupdatingCurrent,
        minInterval: TimeInterval = 5 * 60,
        minDeltaSteps: Int = 200
    ) -> Bool {
        // Mode switches relabel every widget (steps vs pushes), so they bypass the throttle.
        if let lastReloadMode, let newMode, lastReloadMode != newMode { return true }
        guard let last = lastReloadAt else { return true }

        if !calendar.isDate(last, inSameDayAs: now) {
            return true
        }

        if now.timeIntervalSince(last) < minInterval {
            if let lastSteps = lastReloadSteps, abs(newSteps - lastSteps) < minDeltaSteps {
                return false
            }
        }

        return true
    }
}
