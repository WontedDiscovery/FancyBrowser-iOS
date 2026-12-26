import SwiftUI
import UIKit

// MARK: - 資料模型

struct Favorite: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var folder: String = ""

    enum CodingKeys: String, CodingKey { case id, title, url, folder }

    init(id: UUID = UUID(), title: String, url: String, folder: String = "") {
        self.id = id
        self.title = title
        self.url = url
        self.folder = folder
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decode(String.self, forKey: .title)
        url = try container.decode(String.self, forKey: .url)
        folder = try container.decodeIfPresent(String.self, forKey: .folder) ?? ""
    }
}

struct TabGroup: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var colorIndex: Int = 0
}

struct ClosedTab: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var isPrivate: Bool
    var date: Date = Date()
}

struct HistoryEntry: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var date: Date = Date()
}

struct ToastMessage: Identifiable, Equatable {
    var id: UUID = UUID()
    var text: String
    var icon: String
    var undoClose = false
}

enum ActiveSheet: Identifiable {
    case history
    case favorites
    case share(URL)
    case settings
    case reader
    case privacy
    case downloads
    case readingList
    case userscripts
    case zapRules
    case devTools
    case qrScanner
    case pageControls
    case extensions
    var id: String {
        switch self {
        case .history: return "history"
        case .favorites: return "favorites"
        case .share(let url): return "share-\(url.absoluteString)"
        case .settings: return "settings"
        case .reader: return "reader"
        case .privacy: return "privacy"
        case .downloads: return "downloads"
        case .readingList: return "readingList"
        case .userscripts: return "userscripts"
        case .zapRules: return "zapRules"
        case .devTools: return "devTools"
        case .qrScanner: return "qrScanner"
        case .pageControls: return "pageControls"
        case .extensions: return "extensions"
        }
    }
}

// MARK: - 觸覺回饋

enum Haptics {
    static func tap(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }
    static func select() {
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }
    static func success() {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }
}

// MARK: - 網址工具

enum URLTools {
    /// 把使用者輸入轉成要載入的 URL：像網址就直接前往，否則用 Google 搜尋。
    static func resolve(_ rawInput: String, engine: SearchEngine = .google,
                        customTemplate: String = "") -> URL? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return url
        }
        let looksLikeHost = !input.contains(" ")
            && (input.contains(".") || input.hasPrefix("localhost"))
            && !input.hasPrefix(".")
        if looksLikeHost, let url = URL(string: "https://" + input) {
            return url
        }
        return engine.searchURL(query: input, customTemplate: customTemplate)
    }

    static func isSearchQuery(_ rawInput: String) -> Bool {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if input.isEmpty { return false }
        if let url = URL(string: input), let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return false
        }
        return input.contains(" ") || !(input.contains(".") || input.hasPrefix("localhost"))
    }

    static func displayDomain(for urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host() else { return urlString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func faviconURL(for urlString: String) -> URL? {
        guard let url = URL(string: urlString), let host = url.host() else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?domain=\(host)&sz=128")
    }
}

// MARK: - 瀏覽器狀態中心

final class BrowserStore: ObservableObject {
    let settings = AppSettings()
    @Published var tabs: [BrowserTab] = []
    @Published var selectedID: UUID
    @Published var favorites: [Favorite] = []
    @Published var history: [HistoryEntry] = []
    @Published var groups: [TabGroup] = []
    @Published var recentlyClosed: [ClosedTab] = []
    @Published var readingList: [ReadingItem] = []
    @Published var downloads: [DownloadRecord] = []
    @Published var userscripts: [Userscript] = []
    @Published var zapRules: [ZapRule] = []
    @Published var siteSettings: [String: SiteSettings] = [:]
    @Published var visitCounts: [String: Int] = [:]
    @Published var consoleLogs: [String] = []
    /// Zap 選取模式（點選頁面元素隱藏）
    @Published var zapMode = false
    /// 粒子爆發（origin + 序號，ContentView 監聽）
    @Published var particleBurst: (point: CGPoint, serial: Int)?

    // UI 狀態（互斥：開啟任一層自動關閉其他層，避免旗標疊加後「復活」）
    @Published var showOverview = false {
        didSet { if showOverview { showSearch = false; showMenu = false } }
    }
    @Published var showSearch = false {
        didSet { if showSearch { showMenu = false; showOverview = false } }
    }
    @Published var showMenu = false {
        didSet { if showMenu { showSearch = false; showOverview = false } }
    }
    @Published var barMini = false
    @Published var toast: ToastMessage?
    @Published var activeSheet: ActiveSheet?
    @Published var searchText = ""
    /// 新分頁進場動畫觸發器（縮放＋模糊溶解）
    @Published var newTabZoomID: UUID?

    private var toastWorkItem: DispatchWorkItem?
    private var lastScrollOffset: CGFloat?
    private var lastScrollTime: Date = Date()

    init() {
        let first = BrowserTab(isPrivate: false)
        tabs = [first]
        selectedID = first.id
        loadPersisted()
        wire(first)
        // 擴充功能宿主：controller 已在 BrowserTab 建立時 attach，
        // 這裡接上 store 並載入已啟用的擴充功能。
        ExtensionManager.shared.store = self
        ExtensionManager.shared.startIfNeeded()
    }

    var selectedTab: BrowserTab {
        tabs.first(where: { $0.id == selectedID }) ?? tabs[0]
    }

    var selectedIndex: Int {
        tabs.firstIndex(where: { $0.id == selectedID }) ?? 0
    }

    var isPrivateMode: Bool { selectedTab.isPrivate }

    // MARK: 分頁操作

    private func wire(_ tab: BrowserTab) {
        tab.store = self
        ExtensionManager.shared.tabOpened(tab)
        tab.onConsoleLog = { [weak self] line in
            DispatchQueue.main.async {
                guard let self else { return }
                self.consoleLogs.append(line)
                if self.consoleLogs.count > 300 {
                    self.consoleLogs = Array(self.consoleLogs.suffix(300))
                }
            }
        }
        tab.onZapElement = { [weak self] selector, point in
            DispatchQueue.main.async {
                self?.handleZap(tab: tab, selector: selector, point: point)
            }
        }
        tab.onDownloadFinished = { [weak self] filename, path, size in
            DispatchQueue.main.async {
                guard let self else { return }
                self.downloads.insert(
                    DownloadRecord(id: UUID(), filename: filename, path: path, date: Date(), size: size),
                    at: 0)
                self.savePersisted()
            }
        }
        tab.onNewTabRequest = { [weak self] url, isPrivate in
            self?.newTab(isPrivate: isPrivate, url: url, zoom: true)
        }
        tab.onToast = { [weak self] text, icon in
            self?.showToast(text, icon: icon)
        }
        tab.onPageFinished = { [weak self] finishedTab in
            guard let self else { return }
            if !finishedTab.isPrivate, let url = finishedTab.currentURL {
                self.recordHistory(title: finishedTab.displayTitle, url: url.absoluteString)
            }
            // 只擷取目前可見分頁：背景分頁 webView 未渲染，
            // 快照會是空白並覆蓋掉好圖（run #26 卡片預覽空白）。
            if finishedTab.id == selectedID {
                finishedTab.refreshSnapshot()
            }
            self.applySettings(to: finishedTab)
        }
        tab.onScroll = { [weak self] tabID, offset in
            self?.handleScroll(tabID: tabID, offset: offset)
        }
    }

    @discardableResult
    func newTab(isPrivate: Bool, url: URL? = nil, zoom: Bool = true,
                select: Bool = true) -> BrowserTab {
        let previous = selectedTab
        let tab = BrowserTab(isPrivate: isPrivate)
        tabs.append(tab)
        wire(tab)
        if select {
            selectedID = tab.id
            barMini = false
            ExtensionManager.shared.tabActivated(tab, previous: previous)
        }
        if let url {
            tab.load(url)
        }
        if zoom && select {
            newTabZoomID = tab.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                if self?.newTabZoomID == tab.id { self?.newTabZoomID = nil }
            }
        }
        return tab
    }

    func closeTab(_ tab: BrowserTab, recordClosed: Bool = true) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if recordClosed, let url = tab.currentURL {
            recentlyClosed.insert(
                ClosedTab(title: tab.displayTitle, url: url.absoluteString, isPrivate: tab.isPrivate),
                at: 0)
            if recentlyClosed.count > 20 {
                recentlyClosed = Array(recentlyClosed.prefix(20))
            }
            savePersisted()
            showToast("已關閉分頁", icon: "xmark.circle", undoClose: true)
        }
        let wasSelected = tab.id == selectedID
        if tabs.count == 1 {
            // 關閉唯一分頁：先建新起始頁分頁並原子替換，tabs 永遠
            // 不可短暫變空——@Published 一發布，SwiftUI 重渲染讀
            // selectedTab（tabs[0]）會直接閃退（2.0.10 實機錄影：
            // 總覽滑關唯一分頁後 App 退出回主畫面）。
            let fresh = BrowserTab(isPrivate: false)
            tabs = [fresh]
            selectedID = fresh.id
            wire(fresh)
            ExtensionManager.shared.tabClosed(tab)
            ExtensionManager.shared.tabActivated(fresh, previous: nil)
        } else {
            ExtensionManager.shared.tabClosed(tab)
            tabs.remove(at: index)
            if wasSelected {
                let next = tabs[min(index, tabs.count - 1)]
                selectedID = next.id
                ExtensionManager.shared.tabActivated(next, previous: nil)
            }
        }
        barMini = false
    }

    func duplicateTab(_ tab: BrowserTab) {
        let copy = BrowserTab(isPrivate: tab.isPrivate)
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs.insert(copy, at: index + 1)
        } else {
            tabs.append(copy)
        }
        wire(copy)
        if let url = tab.currentURL {
            copy.load(url)
        }
        showToast("已複製分頁", icon: "plus.square.on.square")
    }

    func selectTab(_ tab: BrowserTab) {
        guard tab.id != selectedID else { return }
        let previous = selectedTab
        selectedID = tab.id
        barMini = false
        lastScrollOffset = nil
        Haptics.select()
        ExtensionManager.shared.tabActivated(tab, previous: previous)
    }

    func selectAdjacent(offset: Int) {
        let target = selectedIndex + offset
        guard tabs.indices.contains(target) else { return }
        selectTab(tabs[target])
    }

    // MARK: 載入與搜尋

    func loadInput(_ input: String) {
        guard let url = URLTools.resolve(input, engine: settings.engine,
                                         customTemplate: settings.customEngineTemplate) else { return }
        selectedTab.load(url)
        barMini = false
    }

    func openURLString(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        // 私密分頁點最愛/歷史時，開在一般分頁，避免混淆；一般模式直接載入目前分頁。
        if selectedTab.isPrivate {
            newTab(isPrivate: false, url: url, zoom: true)
        } else {
            selectedTab.load(url)
        }
        barMini = false
    }

    struct Suggestion: Identifiable {
        var id: String
        var title: String
        var url: String
        var isFavorite: Bool
    }

    func suggestions(for query: String) -> [Suggestion] {
        // 私密模式不顯示歷史/最愛建議（避免肩窺與 favicon 外送）
        guard !isPrivateMode else { return [] }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var result: [Suggestion] = []
        let favs = favorites.filter {
            q.isEmpty || $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q)
        }
        for fav in favs where !seen.contains(fav.url) {
            seen.insert(fav.url)
            result.append(Suggestion(id: "fav-\(fav.id)", title: fav.title, url: fav.url, isFavorite: true))
        }
        let hist = history.filter {
            q.isEmpty || $0.title.lowercased().contains(q) || $0.url.lowercased().contains(q)
        }
        for entry in hist where !seen.contains(entry.url) {
            seen.insert(entry.url)
            result.append(Suggestion(id: "his-\(entry.id)", title: entry.title, url: entry.url, isFavorite: false))
            if result.count >= 8 { break }
        }
        return Array(result.prefix(8))
    }

    // MARK: 我的最愛 / 歷史

    func isFavorite(urlString: String) -> Bool {
        favorites.contains(where: { $0.url == urlString })
    }

    func toggleFavoriteForCurrentPage() {
        guard let url = selectedTab.currentURL else { return }
        toggleFavorite(title: selectedTab.displayTitle, urlString: url.absoluteString)
    }

    func toggleFavorite(title: String, urlString: String) {
        if let index = favorites.firstIndex(where: { $0.url == urlString }) {
            favorites.remove(at: index)
            showToast("已移除我的最愛", icon: "star.slash")
        } else {
            favorites.append(Favorite(title: title, url: urlString))
            showToast("已加入我的最愛", icon: "star.fill")
            Haptics.success()
        }
        savePersisted()
    }

    func removeFavorite(_ favorite: Favorite) {
        favorites.removeAll(where: { $0.id == favorite.id })
        savePersisted()
    }

    func moveFavorite(from source: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: source, toOffset: destination)
        savePersisted()
    }

    func recordHistory(title: String, url: String) {
        if let host = URL(string: url)?.host() {
            visitCounts[host, default: 0] += 1
        }
        if history.first?.url == url {
            history[0].title = title
            history[0].date = Date()
        } else {
            history.removeAll(where: { $0.url == url })
            history.insert(HistoryEntry(title: title, url: url), at: 0)
            if history.count > 300 {
                history = Array(history.prefix(300))
            }
        }
        savePersisted()
    }

    func removeHistory(_ entry: HistoryEntry) {
        history.removeAll(where: { $0.id == entry.id })
        savePersisted()
    }

    func clearHistory() {
        history.removeAll()
        savePersisted()
        showToast("歷史紀錄已清除", icon: "trash")
    }

    // MARK: 捲動縮小底部列

    private func handleScroll(tabID: UUID, offset: CGFloat) {
        guard tabID == selectedID else { return }
        let now = Date()
        // 先更新基準值再判斷：搜尋/選單/總覽期間也追蹤，
        // 關閉後第一個事件不會對著舊值算出速度尖峰
        let delta = lastScrollOffset.map { offset - $0 } ?? 0
        let dt = max(now.timeIntervalSince(lastScrollTime), 0.001)
        let velocity = delta / CGFloat(dt)
        lastScrollOffset = offset
        lastScrollTime = now
        guard !showOverview, !showSearch, !showMenu else { return }

        if offset < 30 {
            if barMini {
                withAnimation(Anim.morphFast) { barMini = false }
            }
        } else if offset > 140, velocity > 60, !barMini, !selectedTab.isStartPage {
            withAnimation(Anim.morphFast) { barMini = true }
        } else if velocity < -500, barMini {
            // 快速往回捲，展開完整列
            withAnimation(Anim.morphFast) { barMini = false }
        }
    }

    // MARK: Toast

    func showToast(_ text: String, icon: String, undoClose: Bool = false) {
        toastWorkItem?.cancel()
        withAnimation(Anim.morphFast) {
            toast = ToastMessage(text: text, icon: icon, undoClose: undoClose)
        }
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
                self?.toast = nil
            }
        }
        toastWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    // MARK: 持久化

    func loadPersisted() {
        let defaults = UserDefaults.standard
        func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
            guard let data = defaults.data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(type, from: data)
        }
        favorites = load([Favorite].self, "favorites.v1") ?? []
        history = load([HistoryEntry].self, "history.v1") ?? []
        groups = load([TabGroup].self, "groups.v2") ?? []
        recentlyClosed = load([ClosedTab].self, "recentlyClosed.v2") ?? []
        readingList = load([ReadingItem].self, "readingList.v2") ?? []
        downloads = load([DownloadRecord].self, "downloads.v2") ?? []
        userscripts = load([Userscript].self, "userscripts.v2") ?? []
        zapRules = load([ZapRule].self, "zapRules.v2") ?? []
        siteSettings = load([String: SiteSettings].self, "siteSettings.v2") ?? [:]
        visitCounts = load([String: Int].self, "visitCounts.v2") ?? [:]
    }

    func savePersisted() {
        let defaults = UserDefaults.standard
        func save<T: Encodable>(_ value: T, _ key: String) {
            if let data = try? JSONEncoder().encode(value) {
                defaults.set(data, forKey: key)
            }
        }
        save(favorites, "favorites.v1")
        save(history, "history.v1")
        save(groups, "groups.v2")
        save(recentlyClosed, "recentlyClosed.v2")
        save(readingList, "readingList.v2")
        save(downloads, "downloads.v2")
        save(userscripts, "userscripts.v2")
        save(zapRules, "zapRules.v2")
        save(siteSettings, "siteSettings.v2")
        save(visitCounts, "visitCounts.v2")
    }
}
