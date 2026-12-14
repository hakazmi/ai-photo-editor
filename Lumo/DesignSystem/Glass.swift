import SwiftUI

// MARK: - Public API

extension View {
    /// Glass surface behind the view. Pass `LumoRadius.pill` for a capsule.
    /// Uses native Liquid Glass on iOS 26+, a material-based fallback on iOS 17–25.
    func glassBackground(cornerRadius: CGFloat, strong: Bool = false) -> some View {
        modifier(GlassBackgroundModifier(shape: LumoShape.rounded(cornerRadius), strong: strong))
    }

    /// Glass surface in an arbitrary shape.
    func glassBackground<S: Shape>(in shape: S, strong: Bool = false) -> some View {
        modifier(GlassBackgroundModifier(shape: shape, strong: strong))
    }

    /// 1px iridescent gradient border on the inside edge of `shape`.
    func iridescentBorder<S: Shape>(in shape: S) -> some View {
        overlay(InnerStroke(shape: shape, style: AnyShapeStyle(LumoColor.iridescent)))
    }

    /// 1px highlight line along the top inner edge of `shape` (inset-shadow look).
    func innerTopHighlight<S: Shape>(in shape: S) -> some View {
        overlay(InnerTopHighlight(shape: shape))
    }
}

extension View {
    /// Pinned glass bar background: blur + background at 72% + 1pt bottom hairline.
    /// The background extends `topExtension` points upward so it also covers the status-bar area.
    func pinnedGlassBar(isVisible: Bool, topExtension: CGFloat = 120) -> some View {
        background(alignment: .bottom) {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Rectangle().fill(LumoColor.barBackground)
            }
            .overlay(alignment: .bottom) {
                Rectangle().fill(LumoColor.hairline).frame(height: 1)
            }
            .padding(.top, -topExtension)
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(false)
        }
    }
}

enum LumoShape {
    /// Continuous rounded rectangle, or a capsule when `radius` is `LumoRadius.pill`.
    static func rounded(_ radius: CGFloat) -> AnyShape {
        radius.isInfinite
            ? AnyShape(Capsule(style: .continuous))
            : AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: - Modifier (the only place that checks the OS version)

private struct GlassBackgroundModifier<S: Shape>: ViewModifier {
    let shape: S
    let strong: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            content.glassEffect(
                strong ? Glass.regular.tint(LumoColor.glassFillStrong) : Glass.regular,
                in: shape
            )
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(strong ? LumoColor.glassFillStrong : LumoColor.glassFill)
                }
            }
            .overlay(InnerStroke(shape: shape, style: AnyShapeStyle(LumoColor.glassStroke)))
            .overlay(InnerTopHighlight(shape: shape))
    }
}

// MARK: - Edge helpers

/// A one-pixel stroke drawn entirely inside the shape.
private struct InnerStroke<S: Shape>: View {
    let shape: S
    let style: AnyShapeStyle
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        shape
            .stroke(style, lineWidth: 2 / displayScale)
            .mask(shape)
            .allowsHitTesting(false)
    }
}

/// A one-pixel highlight just under the top edge that fades out towards the middle.
private struct InnerTopHighlight<S: Shape>: View {
    let shape: S
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let hairline = 1 / displayScale
        shape
            .stroke(
                LinearGradient(
                    colors: [LumoColor.glassHighlight, .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.45)
                ),
                lineWidth: 2 * hairline
            )
            .offset(y: hairline)
            .mask(shape)
            .allowsHitTesting(false)
    }
}

// MARK: - Raised pill

/// The raised glass pill behind a selected segment / tab:
/// strong glass fill, iridescent 1px border, inner top highlight, optional glow.
struct RaisedGlassPill: View {
    var glow: Bool = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(LumoColor.glassFillStrong)
            .iridescentBorder(in: Capsule(style: .continuous))
            .innerTopHighlight(in: Capsule(style: .continuous))
            .shadow(color: LumoColor.shadow.opacity(0.5), radius: 6, x: 0, y: 3)
            .iridescentGlow(glow ? 0.25 : 0, radius: 12, y: 0)
    }
}

/// The filled iridescent pill behind a selected segment / chip / tab (design: iridescent fill, ink text).
struct IridescentPill: View {
    var glow: Bool = false

    var body: some View {
        Capsule(style: .continuous)
            .fill(LumoColor.iridescent)
            .innerTopHighlight(in: Capsule(style: .continuous))
            .iridescentGlow(glow ? 0.3 : 0.15, radius: 12, y: 2)
    }
}

#if DEBUG
#Preview("Glass") {
    VStack(spacing: 16) {
        Text("Glass card")
            .lumoStyle(.headline)
            .frame(maxWidth: .infinity, minHeight: 120)
            .glassBackground(cornerRadius: LumoRadius.card)
        Text("Strong glass card")
            .lumoStyle(.headline)
            .frame(maxWidth: .infinity, minHeight: 120)
            .glassBackground(cornerRadius: LumoRadius.card, strong: true)
        Text("Glass pill")
            .lumoStyle(.callout)
            .padding(.horizontal, 20)
            .frame(height: 44)
            .glassBackground(cornerRadius: LumoRadius.pill)
        RaisedGlassPill(glow: true).frame(width: 140, height: 44)
        IridescentPill(glow: true).frame(width: 140, height: 44)
    }
    .foregroundStyle(LumoColor.textPrimary)
    .padding(LumoSpacing.cardMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LumoColor.iridescent.opacity(0.35))
    .background(LumoColor.background)
}
#endif
