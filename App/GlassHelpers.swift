import SwiftUI

// MARK: - 動畫 token（全專案共用同一組 spring，手感一致）

enum Anim {
    /// 主要形變：膠囊/選單/總覽/切分頁（依動態強度設定）
    static var morph: Animation {
        switch MotionIntensity.current {
        case .extreme: return .spring(response: 0.62, dampingFraction: 0.70)
        case .balanced: return .spring(response: 0.52, dampingFraction: 0.80)
        case .minimal: return .spring(response: 0.36, dampingFraction: 0.95)
        }
    }
    /// 較快的形變：迷你膠囊、toast、建議面板
    static var morphFast: Animation {
        switch MotionIntensity.current {
        case .extreme: return .spring(response: 0.52, dampingFraction: 0.74)
        case .balanced: return .spring(response: 0.45, dampingFraction: 0.82)
        case .minimal: return .spring(response: 0.32, dampingFraction: 0.95)
        }
    }
    /// 按壓回饋
    static let press = Animation.spring(response: 0.28, dampingFraction: 0.55)
    /// 逐項彈入
    static var stagger: Animation {
        switch MotionIntensity.current {
        case .extreme: return .spring(response: 0.56, dampingFraction: 0.64)
        case .balanced: return .spring(response: 0.48, dampingFraction: 0.72)
        case .minimal: return .spring(response: 0.34, dampingFraction: 0.92)
        }
    }
    /// Reduce Motion 降級：短淡化、無過衝
    static let reduced = Animation.easeInOut(duration: 0.2)

    /// 粒子數量（依動態強度）
    static var particleCount: Int {
        switch MotionIntensity.current {
        case .extreme: return 42
        case .balanced: return 26
        case .minimal: return 10
        }
    }
}

// MARK: - 粒子消散特效（Zap 隱藏元素 / 關閉分頁）

struct ParticleBurst: View {
    let origin: CGPoint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var exploded = false

    private struct Particle: Identifiable {
        let id: Int
        let angle: Double
        let distance: CGFloat
        let size: CGFloat
        let color: Color
        let delay: Double
    }

    private var particles: [Particle] {
        let palette: [Color] = [.blue, .cyan, .gray, .blue, .secondary]
        return (0..<Anim.particleCount).map { i in
            // 確定性偽隨機，避免重繪時跳動
            let seed = Double(i) * 2.399963
            return Particle(
                id: i,
                angle: seed,
                distance: CGFloat(46 + (i * 37) % 90),
                size: CGFloat(3 + (i * 13) % 6),
                color: palette[i % palette.count],
                delay: Double(i % 7) * 0.012)
        }
    }

    var body: some View {
        ZStack {
            ForEach(particles) { particle in
                Circle()
                    .fill(particle.color)
                    .frame(width: particle.size, height: particle.size)
                    .blur(radius: 0.4)
                    .offset(
                        x: exploded ? cos(particle.angle) * particle.distance : 0,
                        y: exploded ? sin(particle.angle) * particle.distance - 24 : 0)
                    .opacity(exploded ? 0 : 0.95)
                    .scaleEffect(exploded ? 0.3 : 1)
                    .animation(
                        reduceMotion
                            ? Anim.reduced
                            : .spring(response: 0.72, dampingFraction: 0.82).delay(particle.delay),
                        value: exploded)
            }
        }
        .position(origin)
        .allowsHitTesting(false)
        .onAppear {
            DispatchQueue.main.async { exploded = true }
        }
    }
}

// MARK: - 按壓回饋（scale + 觸覺）

struct PressableStyle: ButtonStyle {
    var haptic: UIImpactFeedbackGenerator.FeedbackStyle? = .light
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.88 : 1.0)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(Anim.press, value: configuration.isPressed)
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
    /// 私密分頁傳 false：不把網域送去 Google 抓 favicon，只顯示首字
    var allowRemote: Bool = true

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color.blue.opacity(0.85), Color.gray.opacity(0.85)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(String(URLTools.displayDomain(for: urlString).prefix(1)).uppercased())
                .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
            if allowRemote, let favicon = URLTools.faviconURL(for: urlString) {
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !isLoading || reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let angle = Angle.degrees(t.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360)
            ZStack {
                // 內部進度填充：漸層寬度隨進度生長
                GeometryReader { geo in
                    LinearGradient(
                        colors: [Color.blue.opacity(0.22), Color.cyan.opacity(0.22), Color.blue.opacity(0.22)],
                        startPoint: .leading, endPoint: .trailing)
                        .frame(width: max(geo.size.width * progress, 0))
                        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: progress)
                }
                // 邊緣流光：旋轉的角漸層描邊
                Capsule()
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: [
                                .clear, .blue, .cyan, .blue, .clear, .clear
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
    /// 卡片預覽等非主畫面傳 false，靜態光暈不吃 CPU
    var animated: Bool = true
    var theme: AuroraTheme = AuroraTheme.all[0]
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDark: Bool { isPrivate || colorScheme == .dark }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !animated || reduceMotion)) { timeline in
            let t = (animated && !reduceMotion) ? timeline.date.timeIntervalSinceReferenceDate : 0
            MeshGradient(
                width: 3,
                height: 3,
                points: points(at: t),
                colors: colors,
                background: isDark ? Color.black : Color(red: 0.93, green: 0.95, blue: 1.0),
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
        // Safari 風格：乾淨淺/深灰跟隨系統，光暈非常低調；私密為 Safari 深灰
        if isPrivate {
            return [
                Color(red: 0.11, green: 0.11, blue: 0.12),
                Color(red: 0.13, green: 0.13, blue: 0.14),
                Color(red: 0.10, green: 0.10, blue: 0.11),
                Color(red: 0.14, green: 0.14, blue: 0.15),
                Color(red: 0.16, green: 0.16, blue: 0.17),
                Color(red: 0.12, green: 0.12, blue: 0.13),
                Color(red: 0.09, green: 0.09, blue: 0.10),
                Color(red: 0.12, green: 0.12, blue: 0.13),
                Color(red: 0.10, green: 0.10, blue: 0.11)
            ]
        }
        if colorScheme == .dark {
            return [
                Color(red: 0.07, green: 0.07, blue: 0.08),
                Color(red: 0.09, green: 0.09, blue: 0.10),
                Color(red: 0.06, green: 0.06, blue: 0.07),
                Color(red: 0.10, green: 0.10, blue: 0.11),
                Color(red: 0.11, green: 0.11, blue: 0.12),
                Color(red: 0.08, green: 0.08, blue: 0.09),
                Color(red: 0.05, green: 0.05, blue: 0.06),
                Color(red: 0.08, green: 0.08, blue: 0.09),
                Color(red: 0.06, green: 0.06, blue: 0.07)
            ]
        }
        return [
            Color(red: 0.96, green: 0.97, blue: 0.99),
            Color(red: 0.94, green: 0.96, blue: 0.99),
            Color(red: 0.97, green: 0.97, blue: 0.98),
            Color(red: 0.93, green: 0.95, blue: 0.98),
            Color(red: 0.95, green: 0.96, blue: 0.99),
            Color(red: 0.96, green: 0.96, blue: 0.97),
            Color(red: 0.94, green: 0.95, blue: 0.97),
            Color(red: 0.95, green: 0.96, blue: 0.98),
            Color(red: 0.96, green: 0.97, blue: 0.98)
        ]

    }
}

// MARK: - 逐項 stagger 彈入

struct StaggerIn: ViewModifier {
    let index: Int
    let appeared: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(appeared ? 1 : 0)
            .scaleEffect(appeared || reduceMotion ? 1 : 0.72)
            .offset(y: appeared || reduceMotion ? 0 : 16)
            // 還沒出現時不可點，避免點到看不見的項目
            .allowsHitTesting(appeared)
            .animation(
                reduceMotion
                    ? Anim.reduced
                    : Anim.stagger.delay(Double(min(index, 12)) * 0.035),
                value: appeared)
    }
}

extension View {
    func staggerIn(index: Int, appeared: Bool) -> some View {
        modifier(StaggerIn(index: index, appeared: appeared))
    }
}
