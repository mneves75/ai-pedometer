import SwiftUI

extension View {
    @ViewBuilder
    func applyIfNotUITesting<Content: View>(
        _ transform: (Self) -> Content
    ) -> some View {
        if LaunchConfiguration.isUITesting {
            self
        } else {
            transform(self)
        }
    }

    /// Adds a stable accessibility marker only when UI testing.
    ///
    /// SwiftUI containers (e.g. `VStack`, `ScrollView`) don't always surface `accessibilityIdentifier`
    /// reliably in the accessibility tree. This creates a tiny element that UI tests can assert on.
    @ViewBuilder
    func uiTestMarker(_ identifier: String) -> some View {
        if LaunchConfiguration.isUITesting {
            overlay(alignment: .topLeading) {
                UITestMarkerView(identifier: identifier)
                    .allowsHitTesting(false)
            }
        } else {
            self
        }
    }

    /// Adds a marker for a state that is meaningful to UI automation without
    /// requiring the corresponding visual content to be onscreen.
    @ViewBuilder
    func uiTestMarker(_ identifier: String, when condition: Bool) -> some View {
        if condition {
            uiTestMarker(identifier)
        } else {
            self
        }
    }
}

private struct UITestMarkerView: View {
    let identifier: String

    var body: some View {
        // A transparent foreground keeps the element in the accessibility tree
        // without leaving faint automation text in captured UI.
        Text(identifier)
            .font(.system(size: 1))
            .foregroundStyle(.clear)
            .frame(width: 1, height: 1)
            .clipped()
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(identifier)
    }
}
