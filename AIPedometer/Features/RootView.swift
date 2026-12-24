import SwiftUI

struct RootView: View {
    @AppStorage(AppConstants.UserDefaultsKeys.onboardingCompleted) private var onboardingCompleted = false

    var body: some View {
        Group {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains(UIStressGalleryView.launchArgument) {
                NavigationStack { UIStressGalleryView() }
            } else {
                appContent
            }
            #else
            appContent
            #endif
        }
        .onChange(of: onboardingCompleted) { _, newValue in
            if LaunchConfiguration.isTesting {
                Loggers.app.info("onboarding.completed_changed", metadata: ["value": "\(newValue)"])
            }
        }
    }

    @ViewBuilder
    private var appContent: some View {
        if onboardingCompleted || LaunchFlag.skipOnboarding.isOn {
            MainTabView()
        } else {
            OnboardingView()
        }
    }
}
