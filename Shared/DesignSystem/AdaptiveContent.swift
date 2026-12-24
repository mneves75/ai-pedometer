import SwiftUI

/// Tinted symbol on a soft badge. The badge grows with Dynamic Type up to 1.4x and the glyph stops
/// at the first accessibility size, so the symbol never outgrows its badge.
struct IconBadge: View {
    let systemName: String
    var tint: Color = DesignTokens.Colors.accent
    var size: CGFloat = DesignTokens.IconSize.md
    /// `nil` draws a circle.
    var cornerRadius: CGFloat?
    var font: Font = DesignTokens.Typography.callout.weight(.semibold)
    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        let side = size * min(scale, 1.4)
        Image(systemName: systemName)
            .font(font)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(tint)
            .frame(width: side, height: side)
            .background(
                tint.opacity(0.14),
                in: cornerRadius.map { AnyShape(RoundedRectangle(cornerRadius: $0, style: .continuous)) }
                    ?? AnyShape(Circle())
            )
            .accessibilityHidden(true)
    }
}

/// An icon beside its text; above it at accessibility sizes, where a side column would squeeze
/// long text into a few characters per line.
struct IconLeadingStack<Icon: View, Content: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    var alignment: VerticalAlignment = .top
    var spacing: CGFloat = DesignTokens.Spacing.sm
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let content: () -> Content

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout {
            icon()
            content()
        }
    }
}

/// A count and its unit on one baseline. The unit drops below, and only then the number shrinks,
/// before a digit would wrap or truncate.
struct CountWithUnit: View {
    let value: String
    let unit: String
    var valueFont: Font = DesignTokens.Typography.headline
    var unitFont: Font = DesignTokens.Typography.caption
    var stackedAlignment: HorizontalAlignment = .leading

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xxs) {
                number
                unitText
            }
            VStack(alignment: stackedAlignment, spacing: DesignTokens.Spacing.none) {
                number.minimumScaleFactor(0.5)
                unitText
            }
        }
    }

    private var number: some View {
        Text(value)
            .font(valueFont)
            .monospacedDigit()
            .foregroundStyle(DesignTokens.Colors.textPrimary)
            .lineLimit(1)
            .contentTransition(.numericText())
    }

    private var unitText: some View {
        Text(unit)
            .font(unitFont)
            .foregroundStyle(DesignTokens.Colors.textSecondary)
            .lineLimit(1)
    }
}

extension View {
    /// Centered while it fits; scrolls once large text makes it taller than the screen, so its
    /// actions stay reachable.
    func scrollsWhenTooTall() -> some View {
        ViewThatFits(in: .vertical) {
            self
            ScrollView { self }
                .tabBarAwareScrollContentBottomInset()
        }
    }
}
