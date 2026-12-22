import SwiftUI
import WebKit

// MARK: - 動態強度

enum MotionIntensity: String, Codable, CaseIterable {
    case extreme = "極致"
    case balanced = "平衡"
    case minimal = "精簡"

    static var current: MotionIntensity {
        MotionIntensity(rawValue: UserDefaults.standard.string(forKey: "motionIntensity") ?? "") ?? .balanced
    }
}

// MARK: - 搜尋引擎

enum SearchEngine: String, Codable, CaseIterable {
    case google = "Google"
    case duckduckgo = "DuckDuckGo"
    case bing = "Bing"
    case yahoo = "Yahoo"
    case ecosia = "Ecosia"
    case kagi = "Kagi"
    case custom = "自訂"

    func searchURL(query: String, customTemplate: String) -> URL? {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        switch self {
        case .google: return URL(string: "https://www.google.com/search?q=\(encoded)")
        case .duckduckgo: return URL(string: "https://duckduckgo.com/?q=\(encoded)")
        case .bing: return URL(string: "https://www.bing.com/search?q=\(encoded)")
        case .yahoo: return URL(string: "https://search.yahoo.com/search?p=\(encoded)")
        case .ecosia: return URL(string: "https://www.ecosia.org/search?q=\(encoded)")
        case .kagi: return URL(string: "https://kagi.com/search?q=\(encoded)")
        case .custom:
            let template = customTemplate.contains("%s") ? customTemplate : "https://www.google.com/search?q=%s"
            return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
        }
    }

    /// 即時建議 API（無支援的引擎回 nil，退回本機建議）
    func suggestURL(query: String) -> URL? {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        switch self {
        case .google:
            return URL(string: "https://suggestqueries.google.com/complete/search?client=firefox&q=\(encoded)")
        case .duckduckgo:
            return URL(string: "https://duckduckgo.com/ac/?q=\(encoded)&type=list")
        case .bing:
            return URL(string: "https://api.bing.com/osjson.aspx?query=\(encoded)")
        default:
            return nil
        }
    }
}

// MARK: - 起始頁光暈主題（6 套 + 私密專屬）

struct AuroraTheme: Identifiable {
    let id: String
    let name: String
    /// 9 個 MeshGradient 控制點顏色（RGB）
    let light: [(Double, Double, Double)]
    let dark: [(Double, Double, Double)]

    func colors(isDark: Bool) -> [Color] {
        (isDark ? dark : light).map { Color(red: $0.0, green: $0.1, blue: $0.2) }
    }

    static let all: [AuroraTheme] = [
        AuroraTheme(id: "aurora", name: "流光",
            light: [(0.62,0.78,1.00),(0.78,0.68,1.00),(1.00,0.78,0.88),
                    (0.55,0.92,0.95),(0.85,0.80,1.00),(1.00,0.85,0.70),
                    (0.70,0.85,1.00),(0.92,0.78,1.00),(0.65,0.95,0.90)],
            dark:  [(0.05,0.08,0.22),(0.16,0.08,0.32),(0.24,0.08,0.20),
                    (0.04,0.16,0.20),(0.14,0.12,0.34),(0.26,0.14,0.10),
                    (0.06,0.10,0.26),(0.20,0.10,0.30),(0.05,0.18,0.16)]),
        AuroraTheme(id: "ocean", name: "海洋",
            light: [(0.55,0.85,1.00),(0.40,0.75,0.98),(0.70,0.95,0.95),
                    (0.35,0.80,0.90),(0.55,0.90,0.92),(0.80,0.97,0.92),
                    (0.45,0.70,0.98),(0.60,0.88,0.95),(0.75,0.98,0.88)],
            dark:  [(0.02,0.10,0.24),(0.02,0.16,0.30),(0.04,0.22,0.24),
                    (0.02,0.18,0.28),(0.05,0.24,0.30),(0.08,0.28,0.22),
                    (0.03,0.12,0.30),(0.05,0.20,0.32),(0.06,0.26,0.20)]),
        AuroraTheme(id: "sunset", name: "夕陽",
            light: [(1.00,0.72,0.55),(1.00,0.60,0.65),(0.98,0.75,0.85),
                    (1.00,0.80,0.55),(0.99,0.68,0.72),(0.95,0.70,0.95),
                    (1.00,0.85,0.65),(0.98,0.75,0.80),(0.90,0.75,1.00)],
            dark:  [(0.28,0.10,0.06),(0.32,0.08,0.14),(0.26,0.10,0.24),
                    (0.30,0.16,0.06),(0.34,0.12,0.16),(0.22,0.12,0.30),
                    (0.30,0.20,0.08),(0.28,0.14,0.20),(0.18,0.12,0.32)]),
        AuroraTheme(id: "forest", name: "森林",
            light: [(0.65,0.92,0.70),(0.55,0.88,0.75),(0.85,0.95,0.70),
                    (0.50,0.85,0.65),(0.70,0.92,0.72),(0.90,0.96,0.75),
                    (0.60,0.88,0.80),(0.75,0.94,0.78),(0.85,0.97,0.85)],
            dark:  [(0.04,0.18,0.08),(0.03,0.20,0.12),(0.10,0.22,0.06),
                    (0.03,0.16,0.10),(0.06,0.24,0.10),(0.12,0.26,0.08),
                    (0.04,0.18,0.14),(0.08,0.24,0.12),(0.10,0.28,0.14)]),
        AuroraTheme(id: "grape", name: "葡萄",
            light: [(0.80,0.65,1.00),(0.90,0.60,0.98),(1.00,0.70,0.92),
                    (0.70,0.60,0.98),(0.85,0.68,1.00),(0.98,0.78,0.95),
                    (0.75,0.70,1.00),(0.90,0.72,1.00),(0.95,0.85,1.00)],
            dark:  [(0.16,0.06,0.30),(0.24,0.06,0.32),(0.30,0.08,0.26),
                    (0.12,0.06,0.30),(0.20,0.10,0.38),(0.28,0.12,0.30),
                    (0.14,0.10,0.34),(0.22,0.12,0.36),(0.26,0.16,0.38)]),
        AuroraTheme(id: "sakura", name: "櫻花",
            light: [(1.00,0.82,0.88),(1.00,0.75,0.85),(1.00,0.88,0.80),
                    (0.98,0.80,0.92),(1.00,0.85,0.90),(1.00,0.92,0.85),
                    (0.95,0.85,0.95),(1.00,0.88,0.92),(0.98,0.92,0.95)],
            dark:  [(0.30,0.12,0.18),(0.34,0.10,0.20),(0.32,0.16,0.14),
                    (0.28,0.12,0.24),(0.34,0.16,0.22),(0.32,0.20,0.16),
                    (0.24,0.14,0.26),(0.30,0.18,0.24),(0.26,0.20,0.26)])
    ]

    static func named(_ id: String) -> AuroraTheme {
        all.first(where: { $0.id == id }) ?? all[0]
    }
}

// MARK: - App 設定（持久化）

final class AppSettings: ObservableObject {
    @Published var themeID: String { didSet { save() } }
    @Published var motion: MotionIntensity {
        didSet {
            UserDefaults.standard.set(motion.rawValue, forKey: "motionIntensity")
            save()
        }
    }
    @Published var engine: SearchEngine { didSet { save() } }
    @Published var customEngineTemplate: String { didSet { save() } }
    @Published var contentBlocking: Bool { didSet { save() } }
    @Published var httpsUpgrade: Bool { didSet { save() } }
    @Published var popupBlocking: Bool { didSet { save() } }
    @Published var privateLock: Bool { didSet { save() } }
    @Published var liveSuggestions: Bool { didSet { save() } }
    // 起始頁區塊
    @Published var showFavoritesSection: Bool { didSet { save() } }
    @Published var showMostVisitedSection: Bool { didSet { save() } }
    @Published var showPrivacySection: Bool { didSet { save() } }
    @Published var showReadingSection: Bool { didSet { save() } }
    @Published var showRecentlyClosedSection: Bool { didSet { save() } }

    var theme: AuroraTheme { AuroraTheme.named(themeID) }

    private struct Snapshot: Codable {
        var themeID = "aurora"
        var motion = MotionIntensity.balanced
        var engine = SearchEngine.google
        var customEngineTemplate = ""
        var contentBlocking = true
        var httpsUpgrade = true
        var popupBlocking = true
        var privateLock = false
        var liveSuggestions = true
        var showFavoritesSection = true
        var showMostVisitedSection = true
        var showPrivacySection = true
        var showReadingSection = true
        var showRecentlyClosedSection = true
    }

    init() {
        let snap: Snapshot
        if let data = UserDefaults.standard.data(forKey: "settings.v2"),
           let decoded = try? JSONDecoder().decode(Snapshot.self, from: data) {
            snap = decoded
        } else {
            snap = Snapshot()
        }
        themeID = snap.themeID
        motion = snap.motion
        engine = snap.engine
        customEngineTemplate = snap.customEngineTemplate
        contentBlocking = snap.contentBlocking
        httpsUpgrade = snap.httpsUpgrade
        popupBlocking = snap.popupBlocking
        privateLock = snap.privateLock
        liveSuggestions = snap.liveSuggestions
        showFavoritesSection = snap.showFavoritesSection
        showMostVisitedSection = snap.showMostVisitedSection
        showPrivacySection = snap.showPrivacySection
        showReadingSection = snap.showReadingSection
        showRecentlyClosedSection = snap.showRecentlyClosedSection
        UserDefaults.standard.set(motion.rawValue, forKey: "motionIntensity")
    }

    private func save() {
        let snap = Snapshot(themeID: themeID, motion: motion, engine: engine,
                            customEngineTemplate: customEngineTemplate,
                            contentBlocking: contentBlocking, httpsUpgrade: httpsUpgrade,
                            popupBlocking: popupBlocking, privateLock: privateLock,
                            liveSuggestions: liveSuggestions,
                            showFavoritesSection: showFavoritesSection,
                            showMostVisitedSection: showMostVisitedSection,
                            showPrivacySection: showPrivacySection,
                            showReadingSection: showReadingSection,
                            showRecentlyClosedSection: showRecentlyClosedSection)
        if let data = try? JSONEncoder().encode(snap) {
            UserDefaults.standard.set(data, forKey: "settings.v2")
        }
    }
}

// MARK: - 設定頁

struct SettingsSheet: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var showClearConfirm = false
    @State private var appeared = false

    init(store: BrowserStore) {
        self.store = store
        self.settings = store.settings
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("起始頁主題") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
                        ForEach(Array(AuroraTheme.all.enumerated()), id: \.element.id) { index, theme in
                            Button {
                                withAnimation(Anim.morphFast) { settings.themeID = theme.id }
                                Haptics.select()
                            } label: {
                                VStack(spacing: 6) {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(LinearGradient(
                                            colors: [theme.colors(isDark: false)[0],
                                                     theme.colors(isDark: false)[4],
                                                     theme.colors(isDark: false)[8]],
                                            startPoint: .topLeading, endPoint: .bottomTrailing))
                                        .frame(height: 52)
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .stroke(settings.themeID == theme.id ? Color.indigo : Color.clear,
                                                        lineWidth: 2.5)
                                        }
                                    Text(theme.name)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(Color.primary)
                                }
                            }
                            .buttonStyle(PressableStyle())
                            .staggerIn(index: index, appeared: appeared)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("動態") {
                    Picker("動態強度", selection: $settings.motion) {
                        ForEach(MotionIntensity.allCases, id: \.self) { level in
                            Text(level.rawValue).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("極致：彈性最強、粒子最多；精簡：短促收斂。系統「減少動態效果」開啟時一律降級為短淡化。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("搜尋") {
                    Picker("搜尋引擎", selection: $settings.engine) {
                        ForEach(SearchEngine.allCases, id: \.self) { engine in
                            Text(engine.rawValue).tag(engine)
                        }
                    }
                    if settings.engine == .custom {
                        TextField("自訂網址範本（%s 為關鍵字）", text: $settings.customEngineTemplate)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .font(.footnote)
                    }
                    Toggle("即時搜尋建議", isOn: $settings.liveSuggestions)
                }

                Section("隱私與安全") {
                    Toggle("內容封鎖（廣告/追蹤器）", isOn: $settings.contentBlocking)
                        .onChange(of: settings.contentBlocking) { _, _ in store.applySettingsToAllTabs() }
                    Toggle("HTTPS 優先升級", isOn: $settings.httpsUpgrade)
                    Toggle("阻擋彈出視窗", isOn: $settings.popupBlocking)
                    Toggle("私密分頁 Face ID 鎖", isOn: $settings.privateLock)
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            store.activeSheet = .privacy
                        }
                    } label: {
                        Label("隱私報告", systemImage: "hand.raised.fill")
                    }
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Label("清除所有網站資料", systemImage: "trash")
                    }
                }

                Section("起始頁區塊") {
                    Toggle("我的最愛", isOn: $settings.showFavoritesSection)
                    Toggle("最常造訪", isOn: $settings.showMostVisitedSection)
                    Toggle("隱私報告摘要", isOn: $settings.showPrivacySection)
                    Toggle("閱讀列表", isOn: $settings.showReadingSection)
                    Toggle("最近關閉", isOn: $settings.showRecentlyClosedSection)
                }

                Section("進階") {
                    settingsLink("閱讀列表", icon: "book.fill", sheet: .readingList)
                    settingsLink("下載管理", icon: "arrow.down.circle.fill", sheet: .downloads)
                    settingsLink("Userscript / 自訂 CSS", icon: "curlybraces", sheet: .userscripts)
                    settingsLink("已隱藏元素規則", icon: "eye.slash.fill", sheet: .zapRules)
                    settingsLink("開發者工具", icon: "hammer.fill", sheet: .devTools)
                }

                Section {
                    HStack {
                        Text("流光瀏覽器")
                        Spacer()
                        Text("2.0.0").foregroundStyle(.secondary)
                    }
                    .font(.footnote)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog("清除所有網站資料？", isPresented: $showClearConfirm, titleVisibility: .visible) {
                Button("清除 Cookie、快取與網站資料", role: .destructive) {
                    store.clearAllWebsiteData()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("一般分頁的登入狀態與網站儲存資料會被移除，歷史與最愛不受影響。")
            }
            .onAppear {
                appeared = false
                DispatchQueue.main.async { withAnimation { appeared = true } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func settingsLink(_ title: String, icon: String, sheet: ActiveSheet) -> some View {
        Button {
            dismiss()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                store.activeSheet = sheet
            }
        } label: {
            Label(title, systemImage: icon)
        }
    }
}
