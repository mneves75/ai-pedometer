import Foundation

enum AppConstants {
    static let appGroupID = "group.com.mneves.aipedometer"
    static let bundleIdentifier = "com.mneves.aipedometer"
    static let defaultDailyGoal = 10_000

    enum Metrics {
        static let averageStepLengthMeters = 0.762
        static let caloriesPerStep = 0.04
    }

    enum UserDefaultsKeys {
        static let onboardingCompleted = "onboardingCompleted"
        static let sharedStepData = "sharedStepData"
        static let activityTrackingMode = "activityTrackingMode"
        static let distanceEstimationMode = "distanceEstimationMode"
        static let manualStepLengthMeters = "manualStepLengthMeters"
        static let healthKitSyncEnabled = "healthKitSyncEnabled"
        static let notificationsEnabled = "notificationsEnabled"
        static let smartRemindersEnabled = "smartRemindersEnabled"
        static let expeditionModeEnabled = "expeditionModeEnabled"
        static let importedGPXRoute = "importedGPXRoute"
    }

    enum Defaults {
        static let manualStepLengthMeters: Double = 0.762
    }

    enum TipJar {
        static let productID = "com.mneves.aipedometer.coffee"
    }

    /// Public pages App Review and users reach from inside the app. They must match the Privacy
    /// Policy and Support URLs of the App Store listing (`store/app-store/`), in the app language.
    enum Links {
        static let privacyPolicy = privacyPolicy(languageCode: AppLanguage.defaultLanguageCode)
        static let support = support(languageCode: AppLanguage.defaultLanguageCode)
        static let appStoreReview = URL(string: "itms-apps://itunes.apple.com/app/id6778799265?action=write-review")

        static func privacyPolicy(languageCode: String) -> URL? {
            sitePage(pt: "privacidade", en: "privacy", languageCode: languageCode)
        }

        static func support(languageCode: String) -> URL? {
            sitePage(pt: "suporte", en: "support", languageCode: languageCode)
        }

        /// Only pt-BR gets the Portuguese page; every other language gets the English one.
        private static func sitePage(pt: String, en: String, languageCode: String) -> URL? {
            let path = AppLanguage.supportedLanguageCode(for: languageCode) == AppLanguage.portugueseBrazilCode
                ? "pt/apps/\(pt)"
                : "en/apps/\(en)"
            return URL(string: "https://www.conhecendotudo.com.br/\(path)/aipedometer/")
        }
    }

    enum BackgroundTaskIdentifiers {
        static let refresh = "com.mneves.aipedometer.refresh"
    }

    enum Notifications {
        static let dailyReminderHour = 20
        static let smartReminderHour = 9
    }
}
