import SwiftUI

/// UI tests draw flat materials unless they launch with `-use-production-glass`.
private var usesFlatMaterials: Bool {
    LaunchConfiguration.isUITesting && !LaunchFlag.productionGlass.isOn
}

/// Subtle top wash that gives glass surfaces something to refract without reducing text contrast.
struct AmbientZenithBackground: View {
    @Environment(\.colorScheme) private var colorScheme
    var tint: Color = DesignTokens.Colors.accent

    var body: some View {
        ZStack(alignment: .top) {
            DesignTokens.Colors.surfaceGrouped
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    tint.opacity(colorScheme == .dark ? 0.10 : 0.06),
                    tint.opacity(colorScheme == .dark ? 0.03 : 0.015),
                    Color.clear
                ],
                center: .top,
                startRadius: 12,
                endRadius: 220
            )
            .frame(height: 220)
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Liquid Glass for floating controls. Data belongs on `calmCard`.
    func glassCard(cornerRadius: CGFloat = DesignTokens.CornerRadius.xl, interactive: Bool = false) -> some View {
        glassSurface(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive)
    }

    func glassCapsuleSurface() -> some View {
        glassSurface(in: Capsule(), interactive: true)
    }

    @ViewBuilder
    private func glassSurface(in shape: some Shape, interactive: Bool) -> some View {
        if usesFlatMaterials {
            background(.ultraThinMaterial, in: shape)
        } else {
            glassEffect(.regular.interactive(interactive), in: shape)
        }
    }

    /// Calm, opaque surface that keeps dense data easy to scan.
    func calmCard(cornerRadius: CGFloat = DesignTokens.CornerRadius.xl) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(DesignTokens.Colors.surfaceElevated, in: shape)
            .overlay {
                shape.strokeBorder(DesignTokens.Colors.borderMuted.opacity(0.45), lineWidth: 0.75)
            }
    }

    func glassButton() -> some View {
        Group {
            if usesFlatMaterials {
                buttonStyle(.borderedProminent)
            } else {
                buttonStyle(.glassProminent)
            }
        }
        .tint(DesignTokens.Colors.accent)
        .foregroundStyle(DesignTokens.Colors.onAccent)
    }

    func glassSecondaryButton() -> some View {
        Group {
            if usesFlatMaterials {
                buttonStyle(.bordered)
            } else {
                buttonStyle(.glass)
            }
        }
        .tint(DesignTokens.Colors.textPrimary)
    }

    @ViewBuilder
    func selectableGlassCapsule(isSelected: Bool) -> some View {
        if isSelected {
            background(DesignTokens.Colors.accent, in: Capsule())
                .contentShape(Capsule())
        } else {
            contentShape(Capsule())
                .glassCapsuleSurface()
        }
    }

    @ViewBuilder
    func glassContainer(spacing: CGFloat) -> some View {
        if usesFlatMaterials {
            self
        } else {
            GlassEffectContainer(spacing: spacing) { self }
        }
    }
}
