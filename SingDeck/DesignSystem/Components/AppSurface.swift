import SwiftUI

struct AppSurface<Content: View>: View {
    let cornerRadius: CGFloat
    private let content: Content

    init(
        cornerRadius: CGFloat = AppRadius.card,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.appSurface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.appSeparator, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct AppCard<Content: View>: View {
    let padding: CGFloat
    let cornerRadius: CGFloat
    private let content: Content

    init(
        padding: CGFloat = AppMetrics.cardPadding,
        cornerRadius: CGFloat = AppRadius.card,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        AppSurface(cornerRadius: cornerRadius) {
            content
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// 为 Dashboard 与 Proxies 提供可折射背景的轻量极光底层。
struct LiquidGlassBackdrop: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { proxy in
            let radius = max(proxy.size.width, proxy.size.height)

            ZStack {
                Color.appBackground

                RadialGradient(
                    colors: [
                        Color.appAccent.opacity(colorScheme == .dark ? 0.24 : 0.16),
                        .clear
                    ],
                    center: .topLeading,
                    startRadius: 0,
                    endRadius: radius * 0.72
                )

                RadialGradient(
                    colors: [
                        Color.appAuroraPink.opacity(colorScheme == .dark ? 0.14 : 0.10),
                        .clear
                    ],
                    center: .topTrailing,
                    startRadius: 0,
                    endRadius: radius * 0.58
                )

                RadialGradient(
                    colors: [
                        Color.appAuroraTeal.opacity(colorScheme == .dark ? 0.14 : 0.09),
                        .clear
                    ],
                    center: .bottomTrailing,
                    startRadius: 0,
                    endRadius: radius * 0.62
                )

                LinearGradient(
                    colors: [
                        Color.white.opacity(colorScheme == .dark ? 0.025 : 0.18),
                        .clear
                    ],
                    startPoint: .top,
                    endPoint: .center
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// 统一玻璃容器：macOS 26 使用原生 Liquid Glass，旧系统回退为系统材质。
struct LiquidGlassSurface<Content: View>: View {
    let cornerRadius: CGFloat
    let tint: Color?
    let isInteractive: Bool
    let usesGlass: Bool
    private let content: Content

    init(
        cornerRadius: CGFloat = AppRadius.card,
        tint: Color? = nil,
        isInteractive: Bool = false,
        usesGlass: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.cornerRadius = cornerRadius
        self.tint = tint
        self.isInteractive = isInteractive
        self.usesGlass = usesGlass
        self.content = content()
    }

    var body: some View {
        content.appGlassSurface(
            cornerRadius: cornerRadius,
            tint: tint,
            isInteractive: isInteractive,
            usesGlass: usesGlass
        )
    }
}

/// 让相邻玻璃控件共享折射与融合效果。
struct LiquidGlassGroup<Content: View>: View {
    let spacing: CGFloat
    let usesGlass: Bool
    private let content: Content

    init(
        spacing: CGFloat = 10,
        usesGlass: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.spacing = spacing
        self.usesGlass = usesGlass
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        if #available(macOS 26.0, *), usesGlass {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

extension View {
    func appGlassSurface(
        cornerRadius: CGFloat = AppRadius.card,
        tint: Color? = nil,
        isInteractive: Bool = false,
        usesGlass: Bool = false
    ) -> some View {
        modifier(
            LiquidGlassSurfaceModifier(
                cornerRadius: cornerRadius,
                tint: tint,
                isInteractive: isInteractive,
                usesGlass: usesGlass
            )
        )
    }
}

private struct LiquidGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let isInteractive: Bool
    let usesGlass: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *), usesGlass {
            content.glassEffect(resolvedGlass, in: surfaceShape)
        } else {
            content
                .background(surfaceShape.fill(.regularMaterial))
                .overlay(
                    surfaceShape.strokeBorder(
                        Color.appSeparator.opacity(0.8),
                        lineWidth: 1
                    )
                )
                .clipShape(surfaceShape)
        }
    }

    @available(macOS 26.0, *)
    private var resolvedGlass: Glass {
        var glass = tint.map { Glass.regular.tint($0) } ?? .regular
        if isInteractive {
            glass = glass.interactive()
        }
        return glass
    }

    private var surfaceShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }
}
