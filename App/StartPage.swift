import SwiftUI

/// 起始頁：流動光暈背景 + 我的最愛（預設空白，絕不預填）+ 最近瀏覽。
struct StartPageView: View {
    @ObservedObject var store: BrowserStore
    let tab: BrowserTab
    /// 狀態列/動態島高度（父層 ignoresSafeArea，需由 ContentView 傳入）
    var topInset: CGFloat = 0
    var onSearchTap: () -> Void

    @State private var appeared = false

    private var topMaskColor: Color {
        tab.isPrivate
            ? Color(red: 0.11, green: 0.11, blue: 0.12)
            : Color(uiColor: .systemBackground)
    }

    var body: some View {
        ZStack {
            AuroraBackground(isPrivate: tab.isPrivate, theme: store.settings.theme)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 26) {
                    header
                    searchPill
                    if tab.isPrivate {
                        privateNotice
                    }
                    if store.settings.showFavoritesSection {
                        favoritesSection
                    }
                    if !tab.isPrivate, store.settings.showMostVisitedSection,
                       !store.mostVisited.isEmpty {
                        mostVisitedSection
                    }
                    if store.settings.showPrivacySection {
                        privacySection
                    }
                    if store.settings.showReadingSection, !store.readingList.isEmpty {
                        readingSection
                    }
                    if store.settings.showRecentlyClosedSection, !store.recentlyClosed.isEmpty {
                        recentlyClosedSection
                    }
                    if !tab.isPrivate, !store.history.isEmpty {
                        recentSection
                    }
                    Spacer(minLength: 130)
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 22)
                .padding(.top, topInset + 18)
            }
            // 捲動時內容在狀態列底下淡出，不與時間/動態島重疊
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [topMaskColor.opacity(0.96), topMaskColor.opacity(0)],
                    startPoint: .top, endPoint: .bottom)
                    .frame(height: topInset + 30)
                Spacer()
            }
            .ignoresSafeArea(edges: .top)
            .allowsHitTesting(false)
        }
        .onAppear {
            appeared = false
            DispatchQueue.main.async {
                withAnimation { appeared = true }
            }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(systemName: tab.isPrivate ? "eye.slash.fill" : "sparkles")
                .font(.system(size: 34, weight: .semibold))
                .foregroundStyle(tab.isPrivate ? Color.purple.opacity(0.9) : Color.blue)
                .scaleEffect(appeared ? 1 : 0.5)
                .opacity(appeared ? 1 : 0)
                .animation(.spring(response: 0.55, dampingFraction: 0.6), value: appeared)
            Text(tab.isPrivate ? "私密瀏覽" : "流光瀏覽器")
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
            Text(tab.isPrivate ? "這個分頁不會留下歷史與 Cookie" : "輕觸下方開始探索")
                .font(.subheadline)
                .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.65) : Color.secondary)
        }
        .staggerIn(index: 0, appeared: appeared)
    }

    private var searchPill: some View {
        Button {
            onSearchTap()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                Text("搜尋或輸入網址")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .font(.body)
            .padding(.horizontal, 18)
            .frame(height: 54)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .glassEffect(.regular.interactive(), in: Capsule())
        .staggerIn(index: 1, appeared: appeared)
    }

    private var privateNotice: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.shield.fill")
                .font(.title3)
                .foregroundStyle(Color.purple.opacity(0.9))
            Text("私密分頁使用獨立的非持久資料儲存，關閉分頁後即清除。下載的檔案仍會存到「文件」。")
                .font(.footnote)
                .foregroundStyle(Color.white.opacity(0.8))
                .multilineTextAlignment(.leading)
            Spacer()
        }
        .padding(16)
        .glassEffect(.regular.tint(Color.gray.opacity(0.30)), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .staggerIn(index: 2, appeared: appeared)
    }

    @ViewBuilder
    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("我的最愛")
                    .font(.headline)
                    .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
                Spacer()
                if !store.favorites.isEmpty {
                    Button("編輯") {
                        store.activeSheet = .favorites
                    }
                    .font(.subheadline)
                }
            }

            if store.favorites.isEmpty {
                emptyFavorites
            } else {
                let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 4)
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(Array(store.favorites.enumerated()), id: \.element.id) { index, favorite in
                        Button {
                            store.openURLString(favorite.url)
                        } label: {
                            VStack(spacing: 8) {
                                FaviconView(urlString: favorite.url, size: 56, cornerRadius: 16)
                                    .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                                Text(favorite.title)
                                    .font(.caption)
                                    .lineLimit(1)
                                    .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.85) : Color.primary)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PressableStyle())
                        .contextMenu {
                            Button(role: .destructive) {
                                store.removeFavorite(favorite)
                            } label: {
                                Label("移除我的最愛", systemImage: "star.slash")
                            }
                        }
                        .staggerIn(index: index + 2, appeared: appeared)
                    }
                }
            }
        }
        .staggerIn(index: 2, appeared: appeared)
    }

    private var emptyFavorites: some View {
        VStack(spacing: 10) {
            Image(systemName: "star")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.6) : Color.secondary)
            Text("還沒有我的最愛")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
            Text("瀏覽網頁時點地址列左邊的選單，\n選「加入我的最愛」就會出現在這裡。")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.6) : Color.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最近瀏覽")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(Array(store.history.prefix(5).enumerated()), id: \.element.id) { index, entry in
                    Button {
                        store.openURLString(entry.url)
                    } label: {
                        HStack(spacing: 12) {
                            FaviconView(urlString: entry.url, size: 34, cornerRadius: 10)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .foregroundStyle(Color.primary)
                                Text(URLTools.displayDomain(for: entry.url))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(haptic: nil))
                    .staggerIn(index: index + 4, appeared: appeared)
                    if index < min(store.history.count, 5) - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .staggerIn(index: 4, appeared: appeared)
    }
}

// MARK: - 起始頁自訂區塊（最常造訪 / 隱私摘要 / 閱讀列表 / 最近關閉）

extension StartPageView {
    var mostVisitedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最常造訪")
                .font(.headline)
                .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: 4)
            LazyVGrid(columns: columns, spacing: 18) {
                ForEach(Array(store.mostVisited.enumerated()), id: \.offset) { index, item in
                    Button {
                        store.openURLString(item.url)
                    } label: {
                        VStack(spacing: 8) {
                            FaviconView(urlString: item.url, size: 56, cornerRadius: 16)
                                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                            Text(URLTools.displayDomain(for: item.url))
                                .font(.caption)
                                .lineLimit(1)
                                .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.85) : Color.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle())
                    .staggerIn(index: index + 3, appeared: appeared)
                }
            }
        }
    }

    var privacySection: some View {
        Button {
            store.activeSheet = .privacy
        } label: {
            HStack(spacing: 12) {
                Image(systemName: store.settings.contentBlocking ? "shield.fill" : "shield.slash")
                    .font(.title3)
                    .foregroundStyle(store.settings.contentBlocking ? Color.green : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("隱私報告")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
                    Text(store.settings.contentBlocking
                         ? "內容封鎖啟用中 · \(ContentBlocker.ruleCount) 條規則"
                         : "內容封鎖已停用，點按查看報告")
                        .font(.caption)
                        .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.65) : Color.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .staggerIn(index: 5, appeared: appeared)
    }

    var readingSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("閱讀列表")
                    .font(.headline)
                    .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
                Spacer()
                Button("全部") { store.activeSheet = .readingList }
                    .font(.subheadline)
            }
            VStack(spacing: 0) {
                ForEach(Array(store.readingList.prefix(3).enumerated()), id: \.element.id) { index, item in
                    Button {
                        store.activeSheet = .readingList
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.isRead ? "book" : "book.fill")
                                .foregroundStyle(item.isRead ? Color.secondary : Color.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
                                Text(URLTools.displayDomain(for: item.url))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if !item.isRead {
                                Circle().fill(Color.blue).frame(width: 8, height: 8)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(haptic: nil))
                    if index < min(store.readingList.count, 3) - 1 {
                        Divider().padding(.leading, 44)
                    }
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .staggerIn(index: 6, appeared: appeared)
    }

    var recentlyClosedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("最近關閉")
                .font(.headline)
                .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
            VStack(spacing: 0) {
                ForEach(Array(store.recentlyClosed.prefix(3).enumerated()), id: \.element.id) { index, closed in
                    Button {
                        store.restoreClosed(closed)
                    } label: {
                        HStack(spacing: 12) {
                            FaviconView(urlString: closed.url, size: 34, cornerRadius: 10,
                                        allowRemote: !closed.isPrivate)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(closed.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                    .foregroundStyle(tab.isPrivate ? Color.white : Color.primary)
                                Text(URLTools.displayDomain(for: closed.url))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "arrow.uturn.backward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressableStyle(haptic: nil))
                    if index < min(store.recentlyClosed.count, 3) - 1 {
                        Divider().padding(.leading, 60)
                    }
                }
            }
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .staggerIn(index: 7, appeared: appeared)
    }
}
