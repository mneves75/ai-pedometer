import SwiftUI
import WidgetKit

/// Entry view shared by the step widgets. Without stored data it draws the same content over the
/// gallery sample, redacted, so the widget keeps its layout when the first real entry arrives.
struct WidgetEntryView<Content: View>: View {
    let entry: WidgetStepEntry
    @ViewBuilder let content: (SharedStepData) -> Content

    var body: some View {
        Group {
            if let data = entry.data {
                content(data)
            } else {
                content(WidgetDataLoader.placeholderData())
                    .redacted(reason: .placeholder)
                    .accessibilityHidden(true)
            }
        }
        .containerBackground(for: .widget) {
            DesignTokens.Colors.surface
        }
    }
}
