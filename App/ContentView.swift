import SwiftUI

struct ContentView: View {
    @StateObject private var store = BrowserStore()
    @Namespace private var glassNamespace

    @State private var pageDragOffset: CGFloat = 0
    @State private var cardFrames: [UUID: CGRect] = [:]
    @State private var flyImage: UIImage?
    @State private var flyFrame: CGRect = .zero
    @State private var flyCorner: CGFloat = 0
    @State private var flyingTabID: UUID?
    /// 飛行 generation：舊 timer 不得清除新一次飛行
    @State private var flyGeneration = 0
    @State private var didLaunchSetup = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 私密模式整體色調 morph 的底色
                (store.isPrivateMode
                    ? Color(red: 0.04, green: 0.03, blue: 0.11)
                    : Color(uiColor: .systemBackground))
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.6), value: store.isPrivateMode)

                pages(width: geo.size.width)
                    .ignoresSafeArea()

                if store.showOverview {
                    TabOverviewView(
                        store: store,
                        flyingTabID: flyingTabID,
                        onSelect: { tab in selectFromOverview(tab, screenSize: geo.size) })
                        .transition(.opacity)
                        .zIndex(2)
                }

                // 搜尋/選單的模糊遮罩：關閉瞬間立即停止攔截觸控，
                // 不會留下透明層擋點擊（舊專案 bug 的修法）。
                if store.showSearch || store.showMenu {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .opacity(0.55)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .allowsHitTesting(store.showSearch || store.showMenu)
                        .onTapGesture {
                            withAnimation(reduceMotion ? Anim.reduced : Anim.morphFast) {
                                store.showSearch = false
                                store.showMenu = false
                            }
                        }
                        .zIndex(3)
                }

                // 飛入/飛出總覽的頁面快照
                if let flyImage {
                    Image(uiImage: flyImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: flyFrame.width, height: flyFrame.height)
                        .clipShape(RoundedRectangle(cornerRadius: flyCorner, style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
                        .position(x: flyFrame.midX, y: flyFrame.midY)
                        .allowsHitTesting(false)
                        .zIndex(4)
                }

                VStack(spacing: 0) {
                    Spacer()
                    if let toast = store.toast {
                        toastView(toast)
                            .padding(.bottom, 14)
                            .transition(.move(edge: .bottom).combined(with: .opacity)
                                .combined(with: .scale(scale: 0.85)))
                    }
                    GlassEffectContainer(spacing: 26) {
                        // iPad/寬版面：底部列置中限寬，不拉滿整屏
                        BottomChrome(
                            store: store,
                            tab: store.selectedTab,
                            namespace: glassNamespace,
                            pageDragOffset: $pageDragOffset,
                            onOpenOverview: { openOverview(screenSize: geo.size) },
                            onCloseOverview: { closeOverview(screenSize: geo.size) })
                    }
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                }
                .zIndex(5)
            }
            .coordinateSpace(name: "root")
            .onPreferenceChange(CardFrameKey.self) { frames in
                cardFrames = frames
            }
        }
        .preferredColorScheme(store.isPrivateMode ? .dark : nil)
        .animation(reduceMotion ? Anim.reduced : Anim.morph, value: store.selectedID)
        .animation(Anim.morphFast, value: store.barMini)
        .animation(.easeInOut(duration: 0.55), value: store.isPrivateMode)
        .onChange(of: store.selectedID) { oldID, _ in
            store.tabs.first(where: { $0.id == oldID })?.refreshSnapshot()
        }
        .sheet(item: $store.activeSheet) { sheet in
            switch sheet {
            case .history:
                HistorySheet(store: store)
            case .favorites:
                FavoritesSheet(store: store)
            case .share(let url):
                ShareSheet(url: url)
                    .presentationDetents([.medium, .large])
            }
        }
        .onAppear {
            guard !didLaunchSetup else { return }
            didLaunchSetup = true
            handleLaunchArguments()
        }
    }

    // MARK: - 頁面層（切換時橫向滑動＋視差＋微縮放）

    private func pages(width: CGFloat) -> some View {
        ZStack {
            ForEach(Array(store.tabs.enumerated()), id: \.element.id) { index, tab in
                let distance = index - store.selectedIndex
                if abs(distance) <= 1 {
                    PageContainer(store: store, tab: tab, isNewTab: store.newTabZoomID == tab.id) {
                        store.searchText = tab.currentURL?.absoluteString ?? ""
                        withAnimation(.spring(response: 0.52, dampingFraction: 0.78)) {
                            store.showSearch = true
                        }
                    }
                    .offset(x: CGFloat(distance) * width
                        + pageDragOffset * (distance == 0 ? 1 : 0.55))
                    .scaleEffect(reduceMotion ? 1 : (distance == 0
                        ? (store.showSearch || store.showMenu ? 0.97 : 1)
                        : 0.94))
                    .opacity(distance == 0 ? 1 : 0.45)
                    // 鄰頁只露臉不可點，避免第二指誤觸
                    .allowsHitTesting(distance == 0)
                    .zIndex(distance == 0 ? 1 : 0)
                }
            }
        }
    }

    // MARK: - Toast

    private func toastView(_ toast: ToastMessage) -> some View {
        HStack(spacing: 9) {
            Image(systemName: toast.icon)
                .foregroundStyle(Color.indigo)
            Text(toast.text)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 24)
    }

    // MARK: - 分頁總覽開關（目前頁縮小飛入網格 / 卡片放大回全屏）

    private func openOverview(screenSize: CGSize) {
        let tab = store.selectedTab
        tab.refreshSnapshot(force: true)
        Haptics.tap(.light)
        flyGeneration += 1
        let generation = flyGeneration
        if !reduceMotion, let snapshot = tab.snapshot {
            flyingTabID = tab.id
            flyImage = snapshot
            flyFrame = CGRect(origin: .zero, size: screenSize)
            flyCorner = 0
            withAnimation(Anim.morph) {
                store.showOverview = true
            }
            // 等卡片版面完成、拿到目標位置後飛過去
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                flyToCard(tabID: tab.id, attempt: 0, generation: generation)
            }
        } else {
            flyingTabID = nil
            flyImage = nil
            withAnimation(reduceMotion ? Anim.reduced : Anim.morph) {
                store.showOverview = true
            }
        }
    }

    private func flyToCard(tabID: UUID, attempt: Int, generation: Int) {
        // 已被新一次飛行/關閉取代就放棄，不跟新動畫打架
        guard generation == flyGeneration, store.showOverview else { return }
        if let target = cardFrames[tabID], target.width > 10 {
            withAnimation(.spring(response: 0.58, dampingFraction: 0.82)) {
                flyFrame = target
                flyCorner = 22
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.62) {
                if generation == flyGeneration {
                    flyingTabID = nil
                    flyImage = nil
                }
            }
        } else if attempt < 6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                flyToCard(tabID: tabID, attempt: attempt + 1, generation: generation)
            }
        } else {
            flyingTabID = nil
            flyImage = nil
        }
    }

    private func selectFromOverview(_ tab: BrowserTab, screenSize: CGSize) {
        Haptics.tap(.light)
        flyGeneration += 1
        let generation = flyGeneration
        if !reduceMotion, let snapshot = tab.snapshot, let frame = cardFrames[tab.id], frame.width > 10 {
            flyingTabID = tab.id
            flyImage = snapshot
            flyFrame = frame
            flyCorner = 22
            store.selectTab(tab)
            DispatchQueue.main.async {
                guard generation == flyGeneration else { return }
                withAnimation(.spring(response: 0.56, dampingFraction: 0.84)) {
                    flyFrame = CGRect(origin: .zero, size: screenSize)
                    flyCorner = 0
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.42) {
                guard generation == flyGeneration else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    store.showOverview = false
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.64) {
                if generation == flyGeneration {
                    flyingTabID = nil
                    flyImage = nil
                }
            }
        } else {
            flyingTabID = nil
            flyImage = nil
            store.selectTab(tab)
            withAnimation(reduceMotion ? Anim.reduced : Anim.morph) {
                store.showOverview = false
            }
        }
    }

    private func closeOverview(screenSize: CGSize) {
        selectFromOverview(store.selectedTab, screenSize: screenSize)
    }

    // MARK: - Launch arguments（模擬器截圖用狀態）

    private func handleLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-tabs") {
            store.selectedTab.load(URL(string: "https://example.com")!)
            _ = store.newTab(isPrivate: false, url: URL(string: "https://www.apple.com/tw/")!, zoom: false)
            _ = store.newTab(isPrivate: true, zoom: false)
            store.selectedID = store.tabs[0].id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                // 截圖時直接開總覽（不跑飛行，確保畫面穩定）
                withAnimation(.spring(response: 0.52, dampingFraction: 0.84)) {
                    store.showOverview = true
                }
            }
        } else if args.contains("-search") {
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                store.searchText = "流光"
                withAnimation(.spring(response: 0.52, dampingFraction: 0.78)) {
                    store.showSearch = true
                }
            }
        } else if args.contains("-menu") {
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                withAnimation(.spring(response: 0.52, dampingFraction: 0.76)) {
                    store.showMenu = true
                }
            }
        } else if args.contains("-private") {
            _ = store.newTab(isPrivate: true, zoom: false)
        } else if args.contains("-library") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                store.activeSheet = .favorites
            }
        } else if args.contains("-history") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                store.activeSheet = .history
            }
        }
        // -start：預設起始頁，不做任何事
    }
}

/// 單一頁面容器：新分頁從底部縮放＋模糊溶解進場。
struct PageContainer: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let isNewTab: Bool
    var onSearchTap: () -> Void

    @State private var entered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: BrowserStore, tab: BrowserTab, isNewTab: Bool, onSearchTap: @escaping () -> Void) {
        _store = ObservedObject(wrappedValue: store)
        _tab = ObservedObject(wrappedValue: tab)
        self.isNewTab = isNewTab
        self.onSearchTap = onSearchTap
        _entered = State(initialValue: !isNewTab)
    }

    var body: some View {
        Group {
            if tab.isStartPage {
                StartPageView(store: store, tab: tab, onSearchTap: onSearchTap)
            } else {
                WebTabView(tab: tab)
                    .background(Color(uiColor: .systemBackground))
            }
        }
        .scaleEffect(entered || reduceMotion ? 1 : 0.55, anchor: .bottomTrailing)
        .blur(radius: entered || reduceMotion ? 0 : 14)
        .opacity(entered ? 1 : 0)
        .onAppear {
            if isNewTab {
                entered = false
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? Anim.reduced
                                  : .spring(response: 0.58, dampingFraction: 0.8)) {
                        entered = true
                    }
                }
            } else {
                entered = true
            }
        }
    }
}
