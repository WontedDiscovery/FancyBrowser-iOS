import SwiftUI
import UIKit

// MARK: - 資料模型

struct Favorite: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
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
}

enum ActiveSheet: Identifiable {
    case history
    case favorites
    case share(URL)
    var id: String {
        switch self {
        case .history: return "history"
        case .favorites: return "favorites"
        case .share(let url): return "share-\(url.absoluteString)"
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
    static func resolve(_ rawInput: String) -> URL? {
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
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.google.com"
        components.path = "/search"
        components.queryItems = [URLQueryItem(name: "q", value: input)]
        return components.url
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
    @Published var tabs: [BrowserTab] = []
    @Published var selectedID: UUID
    @Published var favorites: [Favorite] = []
    @Published var history: [HistoryEntry] = []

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
            finishedTab.refreshSnapshot()
        }
        tab.onScroll = { [weak self] tabID, offset in
            self?.handleScroll(tabID: tabID, offset: offset)
        }
    }

    @discardableResult
    func newTab(isPrivate: Bool, url: URL? = nil, zoom: Bool = true) -> BrowserTab {
        let tab = BrowserTab(isPrivate: isPrivate)
        wire(tab)
        tabs.append(tab)
        selectedID = tab.id
        barMini = false
        if let url {
            tab.load(url)
        }
        if zoom {
            newTabZoomID = tab.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65) { [weak self] in
                if self?.newTabZoomID == tab.id { self?.newTabZoomID = nil }
            }
        }
        return tab
    }

    func closeTab(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasSelected = tab.id == selectedID
        tabs.remove(at: index)
        if tabs.isEmpty {
            let fresh = BrowserTab(isPrivate: false)
            wire(fresh)
            tabs = [fresh]
            selectedID = fresh.id
        } else if wasSelected {
            let next = tabs[min(index, tabs.count - 1)]
            selectedID = next.id
        }
        barMini = false
    }

    func duplicateTab(_ tab: BrowserTab) {
        let copy = BrowserTab(isPrivate: tab.isPrivate)
        wire(copy)
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs.insert(copy, at: index + 1)
        } else {
            tabs.append(copy)
        }
        if let url = tab.currentURL {
            copy.load(url)
        }
        showToast("已複製分頁", icon: "plus.square.on.square")
    }

    func selectTab(_ tab: BrowserTab) {
        guard tab.id != selectedID else { return }
        selectedID = tab.id
        barMini = false
        lastScrollOffset = nil
        Haptics.select()
    }

    func selectAdjacent(offset: Int) {
        let target = selectedIndex + offset
        guard tabs.indices.contains(target) else { return }
        selectTab(tabs[target])
    }

    // MARK: 載入與搜尋

    func loadInput(_ input: String) {
        guard let url = URLTools.resolve(input) else { return }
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

    func showToast(_ text: String, icon: String) {
        toastWorkItem?.cancel()
        withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) {
            toast = ToastMessage(text: text, icon: icon)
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

    private func loadPersisted() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "favorites.v1"),
           let decoded = try? JSONDecoder().decode([Favorite].self, from: data) {
            favorites = decoded
        }
        if let data = defaults.data(forKey: "history.v1"),
           let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) {
            history = decoded
        }
    }

    private func savePersisted() {
        let defaults = UserDefaults.standard
        if let data = try? JSONEncoder().encode(favorites) {
            defaults.set(data, forKey: "favorites.v1")
        }
        if let data = try? JSONEncoder().encode(history) {
            defaults.set(data, forKey: "history.v1")
        }
    }
}
