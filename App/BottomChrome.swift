import SwiftUI

/// 底部浮動玻璃列的全部狀態，靠 glassEffectID 在同一 GlassEffectContainer 內形變：
/// 一般列（左圓形上一頁／中膠囊地址／右圓形分頁）→ 搜尋展開 → 選單展開 → 迷你膠囊 → 分頁總覽工具列。
struct BottomChrome: View {
    @ObservedObject var store: BrowserStore
    /// 目前分頁要獨立觀察，進度/網域/上一頁狀態才會即時刷新
    @ObservedObject var tab: BrowserTab
    let namespace: Namespace.ID
    @Binding var pageDragOffset: CGFloat
    var onOpenOverview: () -> Void
    var onCloseOverview: () -> Void

    @FocusState private var searchFocused: Bool
    /// GestureState：手勢被系統取消時自動歸零，頁面不會永久偏位
    @GestureState private var capsuleDragState: CGFloat = 0
    @State private var suppressTapUntil: Date = .distantPast
    @State private var suggestionsAppeared = false
    @State private var menuAppeared = BottomChrome.menuFreezeProgress != nil
    /// 選單形變進度 0（膠囊尺寸）→1（面板尺寸），spring 驅動。
    /// 不用 glassEffectID matchedGeometry：2.0.7 實機錄影證實
    /// 膠囊→大面板的玻璃形變會經過巨大圓形泡泡中間態（寬高比
    /// 翻轉＋左右圓形玻璃被 container 合併），且面板先在中段
    /// 半透明浮現。改面板自身 frame 從膠囊尺寸底邊錨定長寬，
    /// 全程圓角矩形，確定性動畫。
    @State private var menuProgress: CGFloat = BottomChrome.menuFreezeProgress ?? 0
    /// 關閉動畫期間面板保持掛載，縮回膠囊尺寸後才卸下
    @State private var menuMounted = BottomChrome.menuFreezeProgress != nil

    /// 驗證探針 -menufreeze25/50/75：把形變凍結在指定進度截圖，
    /// 確認早/中/晚幀都是底邊錨定的圓角矩形、無圓形泡泡。
    /// （截圖時序抓動畫中途幀不可靠：simctl launch 延遲不固定。）
    static var menuFreezeProgress: CGFloat? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-menufreeze25") { return 0.25 }
        if args.contains("-menufreeze50") { return 0.5 }
        if args.contains("-menufreeze75") { return 0.75 }
        return nil
    }
    /// 面板內容實測高度：面板高度 = min(內容, 上限)，橫向/鍵盤時可捲動不溢出
    @State private var suggestionsContentHeight: CGFloat = 60
    @State private var menuContentHeight: CGFloat = 520
    @State private var remoteSuggestions: [String] = []
    @State private var suggestTask: Task<Void, Never>?

    private var glassTint: Color? {
        store.isPrivateMode ? Color.gray.opacity(0.35) : nil
    }

    var body: some View {
        // 面板與底部列間距 16 > container spacing 12，靜止不融合
        VStack(spacing: 16) {
            if store.showSearch {
                suggestionsPanel
                searchRow
            } else if store.showMenu || menuMounted {
                // Safari 式展開：面板從膠囊尺寸（底邊錨定膠囊
                // 位置）往上長高、同時變寬成整塊面板，關閉時
                // 縮回膠囊尺寸。左右圓形按鈕在前段淡出縮小，
                // 不參與形變合併（進度 >0.45 直接不渲染，避免
                // 玻璃形狀不吃 opacity 留下幽靈圖示）。
                menuMorphStack
            } else if store.showOverview {
                overviewToolbar
            } else if store.barMini {
                miniCapsule
            } else {
                circleRow(capsuleVisible: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
        .onChange(of: store.showSearch) { _, open in
            if open {
                suggestionsAppeared = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard store.showSearch else { return }
                    withAnimation { suggestionsAppeared = true }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.38) {
                    guard store.showSearch else { return }
                    searchFocused = true
                }
            } else {
                searchFocused = false
            }
        }
        .onChange(of: store.showMenu) { _, open in
            if open {
                menuMounted = true
                menuAppeared = false
                // 下一 runloop 才啟動 spring，面板先以膠囊尺寸
                // 掛載，形變起點與膠囊逐像素重合、不浮現。
                DispatchQueue.main.async {
                    guard store.showMenu else { return }
                    withAnimation(Anim.morph) { menuProgress = 1 }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                    guard store.showMenu else { return }
                    withAnimation { menuAppeared = true }
                }
            } else {
                withAnimation(Anim.morph) { menuProgress = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if !store.showMenu { menuMounted = false }
                }
            }
        }
        .onChange(of: store.searchText) { _, text in
            fetchRemoteSuggestions(for: text)
        }
        .onChange(of: capsuleDragState) { _, value in
            if value == 0 {
                withAnimation(Anim.morphFast) { pageDragOffset = 0 }
            } else {
                pageDragOffset = value
            }
        }
    }

    // MARK: - 一般列：左圓形上一頁 / 中膠囊 / 右圓形分頁

    private func circleRow(capsuleVisible: Bool) -> some View {
        // 三元件間距 16 > container spacing 12，像 Safari 一樣分開不黏連
        HStack(spacing: 16) {
            backButton
            if capsuleVisible {
                addressCapsule
            } else {
                Spacer()
            }
            tabsButton
        }
    }

    private var backButton: some View {
        Button {
            if tab.canGoBack {
                tab.goBack()
            }
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 52, height: 52)
                .contentShape(Circle())
                .opacity(tab.canGoBack ? 1 : 0.35)
        }
        .buttonStyle(PressableStyle())
        .glassEffect(.regular.tint(glassTint).interactive(), in: Circle())
        .glassEffectID("back", in: namespace)
        .glassEffectTransition(.matchedGeometry)
        .contextMenu {
            Button {
                tab.goForward()
            } label: {
                Label("下一頁", systemImage: "chevron.right")
            }
            .disabled(!tab.canGoForward)
            Button {
                tab.reload()
            } label: {
                Label("重新整理", systemImage: "arrow.clockwise")
            }
        }
    }

    private var tabsButton: some View {
        Button {
            onOpenOverview()
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(lineWidth: 1.8)
                    .frame(width: 21, height: 21)
                    .offset(x: 3.5, y: -3.5)
                    .opacity(0.55)
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(lineWidth: 1.8)
                    .frame(width: 21, height: 21)
                    .offset(x: -3.5, y: 3.5)
                Text("\(store.tabs.count)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .offset(x: -3.5, y: 3.5)
            }
            .frame(width: 52, height: 52)
            .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        .glassEffect(.regular.tint(glassTint).interactive(), in: Circle())
        .accessibilityIdentifier("tabsButton")
            .glassEffectID("tabs", in: namespace)
        .glassEffectTransition(.matchedGeometry)
        .contextMenu {
            Button {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                    _ = store.newTab(isPrivate: false)
                }
            } label: {
                Label("新增分頁", systemImage: "plus")
            }
            Button {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                    _ = store.newTab(isPrivate: true)
                }
            } label: {
                Label("新增私密分頁", systemImage: "eye.slash")
            }
        }
    }

    /// 中膠囊：左選單圖示、中央網域、右重新整理。左右滑切換分頁（跟手＋橡皮筋）。
    private var addressCapsule: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(Anim.morph) {
                    store.showMenu = true
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .frame(width: 42, height: 52)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())

            HStack(spacing: 6) {
                if tab.isPrivate {
                    Image(systemName: "eye.slash.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.purple)
                } else if tab.currentURL != nil {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                Text(tab.displayDomain)
                    .font(.system(size: 16, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                guard Date() > suppressTapUntil else { return }
                openSearch()
            }

            Button {
                if tab.isLoading {
                    tab.stopLoading()
                } else {
                    tab.reload()
                }
            } label: {
                Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 42, height: 52)
                    .contentShape(Rectangle())
                    .rotationEffect(.degrees(tab.isLoading ? 0 : 0))
            }
            .buttonStyle(PressableStyle())
            .opacity(tab.isStartPage && !tab.isLoading ? 0.35 : 1)
        }
        .frame(height: 52)
        .glassEffect(.regular.tint(glassTint).interactive(), in: Capsule())
        .glassEffectID("address", in: namespace)
        .glassEffectTransition(.matchedGeometry)
        .overlay {
            ShimmerProgress(progress: tab.progress, isLoading: tab.isLoading)
        }
        .offset(x: capsuleDragState)
        .simultaneousGesture(tabSwipeGesture)
    }

    private var tabSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .updating($capsuleDragState) { value, state, _ in
                let dx = value.translation.width
                let hasTarget = (dx < 0 && store.selectedIndex < store.tabs.count - 1)
                    || (dx > 0 && store.selectedIndex > 0)
                // 沒有相鄰分頁時橡皮筋阻尼；上限避免拖出螢幕外
                let damped = hasTarget ? dx : dx * 0.32
                state = min(max(damped, -220), 220)
            }
            .onEnded { value in
                let dx = value.translation.width
                let velocity = value.predictedEndTranslation.width - dx
                suppressTapUntil = Date().addingTimeInterval(0.25)
                withAnimation(Anim.morphFast) {
                    pageDragOffset = 0
                    if (dx < -64 || velocity < -140), store.selectedIndex < store.tabs.count - 1 {
                        store.selectAdjacent(offset: 1)
                    } else if (dx > 64 || velocity > 140), store.selectedIndex > 0 {
                        store.selectAdjacent(offset: -1)
                    }
                }
            }
    }

    // MARK: - 迷你膠囊（捲動時縮小，點按展開）

    private var miniCapsule: some View {
        HStack {
            Spacer()
            Button {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.74)) {
                    store.barMini = false
                }
            } label: {
                // 視覺小一號（高 30／寬上限 168／字 12），透明 padding 把觸控區補到 44pt 高
                HStack(spacing: 4) {
                    if tab.isPrivate {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Color.purple)
                    }
                    Text(tab.displayDomain)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 12)
                .frame(height: 30)
                .frame(maxWidth: 168)
                .glassEffect(.regular.tint(glassTint).interactive(), in: Capsule())
                .glassEffectID("address", in: namespace)
                .glassEffectTransition(.matchedGeometry)
                .overlay {
                    ShimmerProgress(progress: tab.progress, isLoading: tab.isLoading)
                }
                .padding(.top, 14)
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            Spacer()
        }
    }

    // MARK: - 搜尋展開（膠囊形變成全寬搜尋欄）

    private func openSearch() {
        store.searchText = tab.currentURL?.absoluteString ?? ""
        withAnimation(.spring(response: 0.52, dampingFraction: 0.78)) {
            store.showSearch = true
            store.barMini = false
        }
    }

    private func closeSearch() {
        withAnimation(.spring(response: 0.5, dampingFraction: 0.8)) {
            store.showSearch = false
        }
    }

    private func submitSearch() {
        let text = store.searchText
        closeSearch()
        store.loadInput(text)
    }

    private var searchRow: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜尋或輸入網址", text: $store.searchText)
                    .font(.system(size: 17))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.webSearch)
                    .submitLabel(.go)
                    .focused($searchFocused)
                    .onSubmit { submitSearch() }
                if !store.searchText.isEmpty {
                    Button {
                        store.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(PressableStyle(haptic: nil))
                }
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .glassEffect(.regular.tint(glassTint).interactive(), in: Capsule())
            .glassEffectID("address", in: namespace)
            .glassEffectTransition(.matchedGeometry)
            .layoutPriority(1)

            Button("取消") {
                closeSearch()
            }
            .font(.system(size: 16, weight: .medium))
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .buttonStyle(PressableStyle())
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    private var suggestionsPanel: some View {
        let query = store.searchText.trimmingCharacters(in: .whitespaces)
        let suggestions = store.suggestions(for: query)
        return ScrollView(showsIndicators: false) {
          VStack(spacing: 0) {
            if !query.isEmpty {
                suggestionRow(
                    icon: URLTools.isSearchQuery(query) ? "magnifyingglass" : "arrow.up.forward.app",
                    title: URLTools.isSearchQuery(query) ? "在 Google 搜尋「\(query)」" : "前往 \(query)",
                    subtitle: nil,
                    faviconURL: nil,
                    index: 0
                ) {
                    submitSearch()
                }
                if !suggestions.isEmpty {
                    Divider().padding(.leading, 58)
                }
            }
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { index, suggestion in
                suggestionRow(
                    icon: suggestion.isFavorite ? "star.fill" : "clock.arrow.circlepath",
                    title: suggestion.title,
                    subtitle: URLTools.displayDomain(for: suggestion.url),
                    faviconURL: suggestion.url,
                    index: index + 1
                ) {
                    closeSearch()
                    store.openURLString(suggestion.url)
                }
                if index < suggestions.count - 1 {
                    Divider().padding(.leading, 58)
                }
            }
            // 引擎即時建議（失敗時自動退回本機建議）
            ForEach(Array(remoteSuggestions.enumerated()), id: \.offset) { index, text in
                if text.lowercased() != query.lowercased() {
                    Divider().padding(.leading, 58)
                    suggestionRow(
                        icon: "magnifyingglass",
                        title: text,
                        subtitle: nil,
                        faviconURL: nil,
                        index: suggestions.count + index + 1
                    ) {
                        store.searchText = text
                        submitSearch()
                    }
                }
            }
            // 貼上並前往
            if query.isEmpty, let clipboard = UIPasteboard.general.string,
               !clipboard.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                suggestionRow(
                    icon: "doc.on.clipboard",
                    title: "貼上並前往",
                    subtitle: String(clipboard.prefix(60)),
                    faviconURL: nil,
                    index: 0
                ) {
                    closeSearch()
                    store.loadInput(clipboard)
                }
                if !suggestions.isEmpty {
                    Divider().padding(.leading, 58)
                }
            }
            if query.isEmpty && suggestions.isEmpty
                && (UIPasteboard.general.string ?? "").isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.secondary)
                    Text("輸入網址或關鍵字開始瀏覽")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
          }
          .padding(.vertical, 6)
          .background(GeometryReader { geo in
              Color.clear
                  .onAppear { suggestionsContentHeight = geo.size.height }
                  .onChange(of: geo.size.height) { _, h in suggestionsContentHeight = h }
          })
        }
        .frame(maxWidth: .infinity)
        .frame(height: min(suggestionsContentHeight, 320))
        .glassEffect(.regular.tint(glassTint), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .glassEffectID("suggestions", in: namespace)
        .glassEffectTransition(.materialize)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: store.searchText)
    }

    private func fetchRemoteSuggestions(for text: String) {
        suggestTask?.cancel()
        let query = text.trimmingCharacters(in: .whitespaces)
        guard store.settings.liveSuggestions, !store.isPrivateMode,
              query.count >= 2,
              let url = store.settings.engine.suggestURL(query: query) else {
            remoteSuggestions = []
            return
        }
        suggestTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled else { return }
                // Google/DDG/Bing 格式：[query, [suggestions...]]
                if let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                   array.count > 1,
                   let list = array[1] as? [String] {
                    await MainActor.run {
                        remoteSuggestions = Array(list.prefix(5))
                    }
                }
            } catch {
                // 失敗退回本機建議，不打擾使用者
            }
        }
    }

    private func suggestionRow(icon: String, title: String, subtitle: String?,
                               faviconURL: String?, index: Int,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let faviconURL {
                    FaviconView(urlString: faviconURL, size: 32, cornerRadius: 9)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline)
                        .lineLimit(1)
                        .foregroundStyle(Color.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Image(systemName: icon == "star.fill" ? "star.fill" : "arrow.up.left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(icon == "star.fill" ? Color.yellow : Color.secondary.opacity(0.6))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(haptic: nil))
        .staggerIn(index: index, appeared: suggestionsAppeared)
    }

    // MARK: - 頁面選單（從膠囊 gooey 展開）

    private func closeMenu() {
        // 與開啟同一條 spring，玻璃縮回膠囊的節奏對稱
        withAnimation(Anim.morph) {
            store.showMenu = false
        }
    }

    private struct MenuItem: Identifiable {
        var id: String
        var title: String
        var icon: String
        var tint: Color
        var isOn: Bool = false
        var isEnabled: Bool = true
        var action: () -> Void
    }

    private var menuItems: [MenuItem] {
        let hasPage = tab.currentURL != nil
        let isFav = tab.currentURL.map { store.isFavorite(urlString: $0.absoluteString) } ?? false
        var items: [MenuItem] = [
            MenuItem(id: "favorite",
                     title: isFav ? "移除最愛" : "加入最愛",
                     icon: isFav ? "star.fill" : "star",
                     tint: .yellow, isEnabled: hasPage) {
                store.toggleFavoriteForCurrentPage()
                closeMenu()
            },
            MenuItem(id: "share", title: "分享", icon: "square.and.arrow.up",
                     tint: .blue, isEnabled: hasPage) {
                if let url = tab.currentURL {
                    closeMenu()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        store.activeSheet = .share(url)
                    }
                }
            },
            MenuItem(id: "find", title: "頁面尋找", icon: "text.magnifyingglass",
                     tint: .teal, isEnabled: hasPage) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    tab.presentFind()
                }
            },
            MenuItem(id: "desktop", title: "桌面版網站", icon: "desktopcomputer",
                     tint: .blue, isOn: tab.desktopMode) {
                tab.toggleDesktopMode()
                closeMenu()
            },
            MenuItem(id: "reload",
                     title: tab.isLoading ? "停止載入" : "重新整理",
                     icon: tab.isLoading ? "xmark" : "arrow.clockwise",
                     tint: .green, isEnabled: hasPage || tab.isLoading) {
                if tab.isLoading { tab.stopLoading() } else { tab.reload() }
                closeMenu()
            },
            MenuItem(id: "newTab", title: "新增分頁", icon: "plus",
                     tint: .purple) {
                closeMenu()
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                    _ = store.newTab(isPrivate: false)
                }
            },
            MenuItem(id: "privateTab", title: "私密分頁", icon: "eye.slash.fill",
                     tint: .purple) {
                closeMenu()
                withAnimation(.spring(response: 0.55, dampingFraction: 0.8)) {
                    _ = store.newTab(isPrivate: true)
                }
            },
            MenuItem(id: "history", title: "歷史紀錄", icon: "clock.arrow.circlepath",
                     tint: .orange) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .history
                }
            },
            MenuItem(id: "favorites", title: "我的最愛", icon: "star.square.on.square",
                     tint: .pink) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .favorites
                }
            },
            MenuItem(id: "reader", title: "閱讀模式", icon: "book.fill",
                     tint: .brown, isEnabled: hasPage) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .reader
                }
            },
            MenuItem(id: "zap", title: "隱藏元素", icon: "wand.and.stars",
                     tint: .purple, isEnabled: hasPage) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    store.zapMode = true
                    tab.setZapMode(true)
                }
            },
            MenuItem(id: "pageControls", title: "頁面控制", icon: "textformat.size",
                     tint: .gray, isEnabled: hasPage) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .pageControls
                }
            },
            MenuItem(id: "readingList", title: "閱讀列表", icon: "books.vertical.fill",
                     tint: .mint) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .readingList
                }
            },
            MenuItem(id: "downloads", title: "下載管理", icon: "arrow.down.circle.fill",
                     tint: .blue) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .downloads
                }
            },
            MenuItem(id: "qr", title: "掃描 QR", icon: "qrcode.viewfinder",
                     tint: .cyan) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .qrScanner
                }
            },
            MenuItem(id: "extensions", title: "擴充功能",
                     icon: "puzzlepiece.extension.fill",
                     tint: .indigo) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .extensions
                }
            },
            MenuItem(id: "settings", title: "設定", icon: "gearshape.fill",
                     tint: .blue) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    store.activeSheet = .settings
                }
            }
        ]
        // 有 panel 的已啟用擴充功能：選單直接開抽屜（聊天面板一步到位）
        if let panelRecord = ExtensionManager.shared.records.first(where: {
            $0.enabled && $0.panelPath != nil
        }) {
            items.insert(MenuItem(
                id: "extensionPanel",
                title: panelRecord.name,
                icon: "sidebar.right",
                tint: .indigo,
                isOn: ExtensionManager.shared.panelExtensionID == panelRecord.id) {
                closeMenu()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    if ExtensionManager.shared.panelExtensionID == panelRecord.id {
                        ExtensionManager.shared.closePanel()
                    } else {
                        ExtensionManager.shared.openPanel(
                            extensionID: panelRecord.id)
                    }
                }
            }, at: items.count - 2)
        }
        // 擴充功能 contextMenus（相容層 registry）：選單呈現、點按送 onClicked
        for record in ExtensionManager.shared.records where record.enabled {
            for menuItem in ExtensionManager.shared.contextMenuItems[record.id] ?? [] {
                guard let title = menuItem["title"] as? String,
                      let menuID = menuItem["id"] as? String else { continue }
                items.append(MenuItem(
                    id: "extmenu-\(record.id)-\(menuID)",
                    title: title,
                    icon: "puzzlepiece.extension",
                    tint: .indigo) {
                    closeMenu()
                    ExtensionManager.shared.pushEvent(
                        extensionID: record.id,
                        event: "contextMenus.onClicked",
                        args: [[
                            "menuItemId": menuID,
                            "pageUrl": tab.currentURL?.absoluteString ?? "",
                            "editable": false
                        ], [
                            "id": ExtensionManager.shared.tabIndex(of: tab),
                            "url": tab.currentURL?.absoluteString ?? "",
                            "title": tab.displayTitle
                        ]])
                })
            }
        }
        return items
    }

    /// 面板形變容器：底邊錨定，面板寬高由 menuProgress 從
    /// 膠囊尺寸（寬 = 全寬 - 左右圓形 52*2 - 間距 16*2，
    /// 高 52、圓角 26）插值到面板尺寸（全寬、內容高、圓角
    /// 30）。spring 過衝讓寬高微微 overshoot 後落定，有
    /// Safari 的彈性但全程是圓角矩形，不經過圓形。
    private var menuMorphStack: some View {
        let targetH = min(menuContentHeight, 520)
        let p = menuProgress
        let panelH = max(52 + (targetH - 52) * p, 44)
        return GeometryReader { geo in
            let capsuleW = max(geo.size.width - 136, 80)
            let panelW = capsuleW
                + (geo.size.width - capsuleW) * min(max(p, 0), 1.02)
            ZStack(alignment: .bottom) {
                if p < 0.45 {
                    circleRow(capsuleVisible: true)
                        .opacity(Double(1 - p / 0.45))
                        .scaleEffect(1 - 0.08 * p, anchor: .bottom)
                        .allowsHitTesting(false)
                }
                menuPanel(width: panelW, height: panelH,
                          fullWidth: geo.size.width, targetH: targetH)
            }
            .frame(width: geo.size.width, height: panelH, alignment: .bottom)
        }
        .frame(height: panelH)
    }

    private func menuPanel(width panelW: CGFloat, height panelH: CGFloat,
                           fullWidth: CGFloat, targetH: CGFloat) -> some View {
      let corner = 26 + 4 * min(max(menuProgress, 0), 1)
      let contentOpacity = Double(min(max((menuProgress - 0.3) / 0.7, 0), 1))
      return ScrollView(showsIndicators: false) {
        VStack(spacing: 14) {
            // 頁面資訊列
            HStack(spacing: 12) {
                if let url = tab.currentURL {
                    FaviconView(urlString: url.absoluteString, size: 40, cornerRadius: 12,
                                allowRemote: !tab.isPrivate)
                } else {
                    Image(systemName: tab.isPrivate ? "eye.slash.fill" : "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.displayTitle)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(tab.isStartPage ? (tab.isPrivate ? "私密起始頁" : "起始頁") : tab.displayDomain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    closeMenu()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
            }
            .staggerIn(index: 0, appeared: menuAppeared)

            let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(Array(menuItems.enumerated()), id: \.element.id) { index, item in
                    Button {
                        item.action()
                    } label: {
                        VStack(spacing: 7) {
                            ZStack {
                                Circle()
                                    .fill(item.tint.opacity(item.isOn ? 0.95 : 0.16))
                                    .frame(width: 44, height: 44)
                                Image(systemName: item.icon)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(item.isOn ? Color.white : item.tint)
                            }
                            Text(item.title)
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                                .foregroundStyle(Color.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .opacity(item.isEnabled ? 1 : 0.35)
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(!item.isEnabled)
                    .staggerIn(index: index + 1, appeared: menuAppeared)
                }
            }
        }
        .padding(16)
        // 內容固定全寬排版，形變中只被面板裁切、不重排格子
        .frame(width: fullWidth)
        .background(GeometryReader { geo in
            Color.clear
                .onAppear { menuContentHeight = geo.size.height }
                .onChange(of: geo.size.height) { _, h in menuContentHeight = h }
        })
      }
        .scrollDisabled(menuProgress < 0.95)
        .frame(width: fullWidth, height: targetH)
        .opacity(contentOpacity)
        .frame(width: panelW, height: panelH, alignment: .bottom)
        // 不用 glassEffect：避免與左右圓形玻璃被 container
        // 合併成圓形泡泡。regularMaterial 視覺接近且確定性。
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(.regularMaterial)
                if store.isPrivateMode {
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(Color.gray.opacity(0.35))
                }
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
        .allowsHitTesting(menuProgress > 0.5)
    }

    // MARK: - 分頁總覽工具列（＋ / 搜尋・分頁數 / 完成，玻璃形變）

    private var overviewToolbar: some View {
        HStack(spacing: 16) {
            Button {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                    _ = store.newTab(isPrivate: store.isPrivateMode)
                    store.showOverview = false
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 19, weight: .semibold))
                    .frame(width: 52, height: 52)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .glassEffect(.regular.tint(glassTint).interactive(), in: Circle())
            .glassEffectID("back", in: namespace)
            .glassEffectTransition(.matchedGeometry)

            Button {
                withAnimation(.spring(response: 0.52, dampingFraction: 0.78)) {
                    store.showOverview = false
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    // 期間使用者若重開總覽/選單，就不要把搜尋疊上去
                    guard !store.showOverview, !store.showMenu else { return }
                    openSearch()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    Text("\(store.tabs.count) 個分頁")
                        .font(.system(size: 16, weight: .medium))
                    if store.isPrivateMode {
                        Image(systemName: "eye.slash.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.purple)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .contentShape(Capsule())
            }
            .buttonStyle(PressableStyle())
            .glassEffect(.regular.tint(glassTint).interactive(), in: Capsule())
            .glassEffectID("address", in: namespace)
            .glassEffectTransition(.matchedGeometry)

            Button("完成") {
                onCloseOverview()
            }
            .accessibilityIdentifier("overviewDoneButton")
            .font(.system(size: 16, weight: .semibold))
            .padding(.horizontal, 20)
            .frame(height: 52)
            .buttonStyle(PressableStyle())
            .glassEffect(.regular.tint(glassTint).interactive(), in: Capsule())
            .glassEffectID("tabs", in: namespace)
            .glassEffectTransition(.matchedGeometry)
        }
    }
}
