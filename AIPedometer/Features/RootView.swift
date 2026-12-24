import SwiftUI

struct RootView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.onboardingCompleted) private var onboardingCompleted = false

    var body: some View {
        let shouldBypassOnboarding = LaunchConfiguration.isTesting()
            && LaunchConfiguration.shouldSkipOnboarding()
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains(UIStressGalleryView.launchArgument) {
                NavigationStack { UIStressGalleryView() }
            } else {
                appContent(bypassingOnboarding: shouldBypassOnboarding)
            }
            #else
            appContent(bypassingOnboarding: shouldBypassOnboarding)
            #endif
        }
        .onChange(of: onboardingCompleted) { _, newValue in
            if LaunchConfiguration.isTesting() {
                Loggers.app.info("onboarding.completed_changed", metadata: ["value": "\(newValue)"])
            }
        }
    }

    @ViewBuilder
    private func appContent(bypassingOnboarding: Bool) -> some View {
        if onboardingCompleted || bypassingOnboarding {
            MainTabView()
        } else {
            OnboardingView()
        }
    }
}
