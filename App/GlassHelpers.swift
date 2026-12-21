import SwiftUI

// MARK: - 按壓回饋（scale + 觸覺）

struct PressableStyle: ButtonStyle {
    var haptic: UIImpactFeedbackGenerator.FeedbackStyle? = .light

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1.0)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(.spring(response: 0.28, dampingFraction: 0.55), value: configuration.isPressed)
            .onChange(of: configuration.isPressed) { _, pressed in
                if pressed, let haptic { Haptics.tap(haptic) }
            }
    }
}

// MARK: - 網站圖示（favicon，失敗時顯示首字）

struct FaviconView: View {
    let urlString: String
    var size: CGFloat = 28
    var cornerRadius: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color.indigo.opacity(0.85), Color.purple.opacity(0.85)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(String(URLTools.displayDomain(for: urlString).prefix(1)).uppercased())
                .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            if let favicon = URLTools.faviconURL(for: urlString) {
                AsyncImage(url: favicon) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .padding(size * 0.14)
                            .background(Color.white.opacity(0.92))
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

// MARK: - 膠囊邊緣流光進度（shimmer 掃過，完成時收束）

struct ShimmerProgress: View {
    let progress: Double
    let isLoading: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isLoading)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees(t.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360)
            ZStack {
                // 內部進度填充：漸層寬度隨進度生長
                GeometryReader { geo in
                    LinearGradient(
                        colors: [Color.cyan.opacity(0.28), Color.purple.opacity(0.28), Color.pink.opacity(0.28)],
                        startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(geo.size.width * progress, 0))
                        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: progress)
                }
                // 邊緣流光：旋轉的角漸層描邊
                Capsule()
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: [
                                .clear, .cyan, .purple, .pink, .clear, .clear
                            ]),
                            center: .center,
                            startAngle: angle,
                            endAngle: angle + .degrees(360)),
                        lineWidth: 2.4)
                    .blur(radius: 0.6)
            }
            .clipShape(Capsule())
            .opacity(isLoading ? 1 : 0)
            .scaleEffect(isLoading ? 1 : 1.05)
            .animation(.spring(response: 0.45, dampingFraction: 0.8), value: isLoading)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - 緩慢流動的彩色光暈背景（MeshGradient 動畫）

struct AuroraBackground: View {
    let isPrivate: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            MeshGradient(
                width: 3,
                height: 3,
                points: points(at: t),
                colors: colors,
                background: isPrivate ? Color.black : Color(red: 0.93, green: 0.95, blue: 1.0),
                smoothsColors: true)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: isPrivate)
    }

    private func points(at t: TimeInterval) -> [SIMD2<Float>] {
        func wobble(_ phase: Double, _ amp: Double) -> Float {
            Float(sin(t * 0.22 + phase) * amp)
        }
        return [
            SIMD2(0, 0), SIMD2(0.5 + wobble(0.0, 0.10), 0), SIMD2(1, 0),
            SIMD2(0, 0.5 + wobble(1.3, 0.10)),
            SIMD2(0.5 + wobble(2.1, 0.13), 0.5 + wobble(0.7, 0.11)),
            SIMD2(1, 0.5 + wobble(3.0, 0.10)),
            SIMD2(0, 1), SIMD2(0.5 + wobble(4.2, 0.10), 1), SIMD2(1, 1)
        ]
    }

    private var colors: [Color] {
        if isPrivate {
            return [
                Color(red: 0.05, green: 0.04, blue: 0.14),
                Color(red: 0.12, green: 0.06, blue: 0.30),
                Color(red: 0.03, green: 0.05, blue: 0.16),
                Color(red: 0.16, green: 0.08, blue: 0.34),
                Color(red: 0.25, green: 0.12, blue: 0.45),
                Color(red: 0.05, green: 0.10, blue: 0.28),
                Color(red: 0.02, green: 0.02, blue: 0.08),
                Color(red: 0.10, green: 0.05, blue: 0.24),
                Color(red: 0.04, green: 0.03, blue: 0.12)
            ]
        }
        return [
            Color(red: 0.62, green: 0.78, blue: 1.00),
            Color(red: 0.78, green: 0.68, blue: 1.00),
            Color(red: 1.00, green: 0.78, blue: 0.88),
            Color(red: 0.55, green: 0.92, blue: 0.95),
            Color(red: 0.85, green: 0.80, blue: 1.00),
            Color(red: 1.00, green: 0.85, blue: 0.70),
            Color(red: 0.70, green: 0.85, blue: 1.00),
            Color(red: 0.92, green: 0.78, blue: 1.00),
            Color(red: 0.65, green: 0.95, blue: 0.90)
        ]
    }
}

// MARK: - 逐項 stagger 彈入

struct StaggerIn: ViewModifier {
    let index: Int
    let appeared: Bool

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared ? 1 : 0.72)
            .offset(y: appeared ? 0 : 16)
            .animation(
                .spring(response: 0.48, dampingFraction: 0.72)
                    .delay(Double(min(index, 12)) * 0.035),
                value: appeared)
    }
}

extension View {
    func staggerIn(index: Int, appeared: Bool) -> some View {
        modifier(StaggerIn(index: index, appeared: appeared))
    }
}
