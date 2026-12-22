import SwiftUI
import LocalAuthentication

struct ContentView: View {
    @StateObject private var store = BrowserStore()
    @Namespace private var glassNamespace

    @State private var pageDragOffset: CGFloat = 0
    @State private var cardFrames: [UUID: CGRect] = [:]
    @State private var cardPreviewFrames: [UUID: CGRect] = [:]
    @State private var flyOpacity: Double = 1
    @State private var isClosingOverview = false
    @State private var flyImage: UIImage?
    @State private var flyFrame: CGRect = .zero
    @State private var flyCorner: CGFloat = 0
    @State private var flyingTabID: UUID?
    /// 飛行 generation：舊 timer 不得清除新一次飛行
    @State private var flyGeneration = 0
    @State private var didLaunchSetup = false
    @State private var privateUnlocked = false
    @State private var burstSerial = 0
    @State private var burstPoint: CGPoint = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // 私密模式整體色調 morph 的底色
                (store.isPrivateMode
                    ? Color(red: 0.11, green: 0.11, blue: 0.12)
                    : Color(uiColor: .systemBackground))
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.6), value: store.isPrivateMode)

                pages(width: geo.size.width, topInset: geo.safeAreaInsets.top, bottomSafe: geo.safeAreaInsets.bottom)
                    .ignoresSafeArea()
                    // 總覽開啟時底層頁面直接隱藏（快照飛行圖就是那一頁），
                    // 不讓網頁透出與總覽 UI 疊影；切換不帶淡化動畫。
                    .opacity(store.showOverview ? 0 : 1)
                    .animation(nil, value: store.showOverview)

                // 頂部真模糊不靠遮罩：WebView frame 延伸到狀態列底下，
                // iOS 26 原生 topEdgeEffect（soft）在 FancyWebView 強制開啟，
                // 捲入狀態列區的內容被系統 variable blur、內容透出但糊掉
                // （Safari 樣子）；舊版底色漸層遮罩會把文字洗白，已移除。

                if store.showOverview {
                    TabOverviewView(
                        store: store,
                        flyingTabID: flyingTabID,
                        onSelect: { tab in selectFromOverview(tab, screenSize: geo.size) })
                        // 背景不透明、立即出現（Safari 式），不做整頁淡入疊影
                        .transition(reduceMotion ? .opacity : .identity)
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
                        .opacity(flyOpacity)
                        .frame(width: flyFrame.width, height: flyFrame.height)
                        .clipShape(RoundedRectangle(cornerRadius: flyCorner, style: .continuous))
                        .shadow(color: .black.opacity(0.28), radius: 24, y: 12)
                        .position(x: flyFrame.midX, y: flyFrame.midY)
                        .allowsHitTesting(false)
                        .zIndex(4)
                }

                // 粒子爆發（Zap / 關閉分頁）
                if burstSerial > 0 {
                    ParticleBurst(origin: burstPoint)
                        .id(burstSerial)
                        .zIndex(6)
                }

                // Zap 選取模式提示列
                if store.zapMode {
                    VStack {
                        HStack(spacing: 10) {
                            Image(systemName: "wand.and.stars")
                                .foregroundStyle(Color.purple)
                            Text("點選要隱藏的元素")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button("取消") {
                                store.zapMode = false
                                store.selectedTab.setZapMode(false)
                            }
                            .font(.subheadline.weight(.semibold))
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .glassEffect(.regular.tint(Color.purple.opacity(0.25)), in: Capsule())
                        .padding(.horizontal, 20)
                        .padding(.top, 54)
                        Spacer()
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(6)
                }

                // 私密分頁 Face ID 鎖
                if store.settings.privateLock, store.isPrivateMode, !privateUnlocked {
                    privateLockOverlay
                        .zIndex(7)
                }

                VStack(spacing: 0) {
                    Spacer()
                    if let toast = store.toast {
                        toastView(toast)
                            .padding(.bottom, 14)
                            .transition(.move(edge: .bottom).combined(with: .opacity)
                                .combined(with: .scale(scale: 0.85)))
                    }
                    // container spacing 必須小於元件實際間距（16），
                    // 否則靜止時相鄰玻璃會融合黏連（Apple 文件明載）。
                    // 12 仍保留形變時靠近融合的 gooey 感。
                    GlassEffectContainer(spacing: 12) {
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
            .onPreferenceChange(CardPreviewFrameKey.self) { frames in
                cardPreviewFrames = frames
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
            case .settings:
                SettingsSheet(store: store)
            case .reader:
                ReaderSheet(tab: store.selectedTab, store: store)
            case .privacy:
                PrivacyReportSheet(store: store)
            case .downloads:
                DownloadsSheet(store: store)
            case .readingList:
                ReadingListSheet(store: store)
            case .userscripts:
                UserscriptsSheet(store: store)
            case .zapRules:
                ZapRulesSheet(store: store)
            case .devTools:
                DevToolsSheet(tab: store.selectedTab, store: store)
            case .qrScanner:
                QRScannerSheet { code in
                    store.loadInput(code)
                }
            case .pageControls:
                PageControlsSheet(store: store, tab: store.selectedTab)
            }
        }
        .background { keyboardShortcuts }
        .onChange(of: store.particleBurst?.serial) { _, serial in
            if let burst = store.particleBurst {
                burstPoint = burst.point
                burstSerial = burst.serial
            }
            _ = serial
        }
        .onChange(of: store.isPrivateMode) { _, isPrivate in
            if !isPrivate { privateUnlocked = false }
        }
        .onAppear {
            guard !didLaunchSetup else { return }
            didLaunchSetup = true
            handleLaunchArguments()
        }
    }

    // MARK: - 頁面層（切換時橫向滑動＋視差＋微縮放）

    /// 底部列總佔高（不含裝置 safe area）：一般列 52+6+8、迷你膠囊 30+6+8。
    /// 一般網站當 contentInset.bottom、網站自帶底部欄時當 frame 內縮量。
    /// 搜尋/選單/總覽是暫時覆蓋層，維持一般列高度避免網頁跳版。
    private var bottomAdditionalInset: CGFloat {
        (store.barMini && !store.showOverview && !store.showSearch && !store.showMenu) ? 44 : 66
    }

    private func pages(width: CGFloat, topInset: CGFloat, bottomSafe: CGFloat) -> some View {
        ZStack {
            ForEach(Array(store.tabs.enumerated()), id: \.element.id) { index, tab in
                let distance = index - store.selectedIndex
                if abs(distance) <= 1 {
                    PageContainer(store: store, tab: tab, isNewTab: store.newTabZoomID == tab.id,
                                  topInset: topInset,
                                  bottomAdditionalInset: bottomSafe + bottomAdditionalInset) {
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

    // 頂部真模糊：原生 topEdgeEffect soft，見 WebTab.swift FancyWebView。

    // MARK: - Toast

    private func toastView(_ toast: ToastMessage) -> some View {
        HStack(spacing: 9) {
            Image(systemName: toast.icon)
                .foregroundStyle(Color.blue)
            Text(toast.text)
                .font(.subheadline.weight(.medium))
                .lineLimit(2)
            if toast.undoClose {
                Button("復原") {
                    store.toast = nil
                    store.restoreLastClosed()
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(Color.blue)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .glassEffect(.regular, in: Capsule())
        .padding(.horizontal, 24)
    }

    // MARK: - 分頁總覽開關（目前頁縮小飛入網格 / 卡片放大回全屏）

    private func openOverview(screenSize: CGSize) {
        guard !store.showOverview else { return }
        let tab = store.selectedTab
        tab.refreshSnapshot(force: true)
        Haptics.tap(.light)
        flyGeneration += 1
        let generation = flyGeneration
        isClosingOverview = false
        if !reduceMotion, let snapshot = tab.snapshot {
            flyingTabID = tab.id
            flyImage = snapshot
            flyOpacity = 1
            flyFrame = CGRect(origin: .zero, size: screenSize)
            flyCorner = 0
            withAnimation(Anim.morph) {
                store.showOverview = true
            }
            // 等卡片版面完成、拿到預覽區位置後飛過去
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
        if let target = cardPreviewFrames[tabID] ?? cardFrames[tabID], target.width > 10 {
            withAnimation(.spring(response: 0.58, dampingFraction: 0.86)) {
                flyFrame = target
                flyCorner = 18
            }
            // 落點後與卡片預覽交叉淡出，不突然消失造成跳動/雙影
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.50) {
                guard generation == flyGeneration else { return }
                flyingTabID = nil
                withAnimation(.easeOut(duration: 0.16)) { flyOpacity = 0 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.70) {
                if generation == flyGeneration {
                    flyImage = nil
                    flyOpacity = 1
                }
            }
        } else if attempt < 6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) {
                flyToCard(tabID: tabID, attempt: attempt + 1, generation: generation)
            }
        } else {
            flyingTabID = nil
            flyImage = nil
            flyOpacity = 1
        }
    }

    private func selectFromOverview(_ tab: BrowserTab, screenSize: CGSize) {
        guard store.showOverview, !isClosingOverview else { return }
        Haptics.tap(.light)
        flyGeneration += 1
        let generation = flyGeneration
        isClosingOverview = true
        let sourceFrame = cardPreviewFrames[tab.id] ?? cardFrames[tab.id]
        if !reduceMotion, let snapshot = tab.snapshot, let frame = sourceFrame, frame.width > 10 {
            flyingTabID = tab.id
            flyImage = snapshot
            flyOpacity = 1
            flyFrame = frame
            flyCorner = 18
            store.selectTab(tab)
            DispatchQueue.main.async {
                guard generation == flyGeneration else { return }
                withAnimation(.spring(response: 0.56, dampingFraction: 0.86)) {
                    flyFrame = CGRect(origin: .zero, size: screenSize)
                    flyCorner = 0
                }
            }
            // 快照接近全屏時才移除總覽，底層頁面在快照下出現，不疊影
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.40) {
                guard generation == flyGeneration else { return }
                store.showOverview = false
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.56) {
                guard generation == flyGeneration else { return }
                withAnimation(.easeOut(duration: 0.16)) { flyOpacity = 0 }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.76) {
                if generation == flyGeneration {
                    flyingTabID = nil
                    flyImage = nil
                    flyOpacity = 1
                    isClosingOverview = false
                }
            }
        } else {
            flyingTabID = nil
            flyImage = nil
            flyOpacity = 1
            store.selectTab(tab)
            withAnimation(reduceMotion ? Anim.reduced : Anim.morph) {
                store.showOverview = false
            }
            isClosingOverview = false
        }
    }

    private func closeOverview(screenSize: CGSize) {
        selectFromOverview(store.selectedTab, screenSize: screenSize)
    }


    // MARK: - 私密分頁鎖（Face ID / 密碼）

    private var privateLockOverlay: some View {
        ZStack {
            AuroraBackground(isPrivate: true, theme: store.settings.theme)
            VStack(spacing: 18) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(Color.purple.opacity(0.9))
                Text("私密分頁已鎖定")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Color.white)
                Text(lockStatusText)
                    .font(.subheadline)
                    .foregroundStyle(Color.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                Button {
                    authenticatePrivate()
                } label: {
                    Label("使用 Face ID / 密碼解鎖", systemImage: "faceid")
                        .font(.headline)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 13)
                }
                .buttonStyle(PressableStyle())
                .glassEffect(.regular.tint(Color.gray.opacity(0.40)).interactive(), in: Capsule())
                .foregroundStyle(Color.white)
            }
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .onAppear { authenticatePrivate() }
    }

    private var lockStatusText: String {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) {
            return "需要驗證身分才能查看私密分頁內容。"
        }
        return "此裝置未設定 Face ID 或密碼，無法驗證。請先在系統設定中設定密碼，或在瀏覽器設定中關閉私密鎖。"
    }

    private func authenticatePrivate() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return }
        context.evaluatePolicy(
            .deviceOwnerAuthentication,
            localizedReason: "解鎖私密分頁"
        ) { success, _ in
            DispatchQueue.main.async {
                if success {
                    withAnimation(Anim.morph) { privateUnlocked = true }
                    Haptics.success()
                }
            }
        }
    }

    // MARK: - 鍵盤快捷鍵（iPad / 外接鍵盤）

    private var keyboardShortcuts: some View {
        Group {
            Button("") {
                withAnimation(Anim.morph) { _ = store.newTab(isPrivate: false) }
            }
            .keyboardShortcut("t", modifiers: .command)
            Button("") {
                withAnimation(Anim.morph) { _ = store.newTab(isPrivate: true) }
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("") { store.closeTab(store.selectedTab) }
                .keyboardShortcut("w", modifiers: .command)
            Button("") { store.restoreLastClosed() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("") {
                store.searchText = store.selectedTab.currentURL?.absoluteString ?? ""
                withAnimation(Anim.morph) { store.showSearch = true }
            }
            .keyboardShortcut("l", modifiers: .command)
            Button("") { store.selectedTab.reload() }
                .keyboardShortcut("r", modifiers: .command)
            Button("") { store.selectedTab.presentFind() }
                .keyboardShortcut("f", modifiers: .command)
            Button("") { store.selectedTab.goBack() }
                .keyboardShortcut("[", modifiers: .command)
            Button("") { store.selectedTab.goForward() }
                .keyboardShortcut("]", modifiers: .command)
            Button("") {
                if let url = store.selectedTab.currentURL {
                    store.toggleFavorite(title: store.selectedTab.displayTitle,
                                         urlString: url.absoluteString)
                }
            }
            .keyboardShortcut("d", modifiers: .command)
        }
        .opacity(0)
        .allowsHitTesting(false)
    }

    // MARK: - Launch arguments（模擬器截圖用狀態）

    private func handleLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-tabsclose") {
            store.selectedTab.load(URL(string: "https://example.com")!)
            _ = store.newTab(isPrivate: false, url: URL(string: "https://www.apple.com/tw/")!, zoom: false)
            store.selectedID = store.tabs[0].id
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                store.showOverview = true
            }
            // 自動關閉第二個分頁，截圖驗證卡片移除與復原 toast
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) {
                if store.tabs.count > 1 {
                    withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) {
                        store.closeTab(store.tabs[1])
                    }
                }
            }
        } else if args.contains("-tabs") {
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
                store.searchText = "Argon"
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
        } else if args.contains("-settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                store.activeSheet = .settings
            }
        } else if args.contains("-reader") {
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                store.activeSheet = .reader
            }
        } else if args.contains("-privacy") {
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                store.activeSheet = .privacy
            }
        } else if args.contains("-fixedtest") {
            // 驗證網站 fixed 底部欄完整坐在工具列上方
            let tab = store.selectedTab
            tab.isStartPage = false
            tab.urlString = "https://fixedtest.example/"
            tab.webView.loadHTMLString("""
            <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
            <style>body{margin:0;font-family:-apple-system;background:#111;color:#fff}
            .nav{position:fixed;left:0;right:0;bottom:0;height:56px;background:#c00;color:#fff;
            display:flex;align-items:center;justify-content:space-around;font-size:18px;font-weight:700}
            .nav a{color:#fff;text-decoration:none}
            .sp{height:160vh;padding:80px 24px}</style></head>
            <body><div class="sp">Fixed bottom bar test<div id="info"></div></div><script>function u(){var r=document.querySelector(".nav").getBoundingClientRect();document.getElementById("info").textContent="innerH="+innerHeight+" outerH="+outerHeight+" clientH="+document.documentElement.clientHeight+" navTop="+r.top+" navBot="+r.bottom}addEventListener("resize",u);setTimeout(u,500);setTimeout(u,2000)</script><div class="nav"><a href="#">Home</a><a href="#">Shorts</a><a href="#">Subs</a><a href="#">You</a></div></body></html>
            """, baseURL: nil)
        } else if args.contains("-bottomend") {
            // 一般網站全幅＋捲到底＋迷你膠囊：最後一行完整在膠囊上方，
            // 內容延伸到玻璃底下（無灰色保留帶）
            let tab = store.selectedTab
            tab.isStartPage = false
            tab.urlString = "https://bottomend.example/"
            tab.webView.loadHTMLString("""
            <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
            <style>body{margin:0;font-family:-apple-system;background:#123;color:#fff}
            .row{height:56px;display:flex;align-items:center;padding:0 24px;font-size:20px}
            .row:nth-child(odd){background:#1d4e79}.row:nth-child(even){background:#2e75b6}
            .last{height:64px;background:#2e9e5b;display:flex;align-items:center;
            padding:0 24px;font-size:22px;font-weight:700}</style></head>
            <body><script>for(var i=1;i<=40;i++)document.write('<div class="row">內容列 '+i+'</div>')</script>
            <div class="last">最後一行 LAST LINE</div></body></html>
            """, baseURL: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                tab.webView.evaluateJavaScript(
                    "window.scrollTo(0, document.documentElement.scrollHeight)",
                    completionHandler: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    store.barMini = true
                }
            }
        } else if args.contains("-topblur") || args.contains("-topblur0") {
            // 驗證頂部真模糊：長文捲動後文字鑽進狀態列區，
            // 應呈現內容透出但被 variable blur 糊掉（Safari 樣子），
            // 不是底色漸層洗白。-topblur0 不捲動，驗證初始第一行
            // 停在狀態列下方。頁面跟隨系統深/淺色。
            let tab = store.selectedTab
            tab.isStartPage = false
            tab.urlString = "https://topblur.example/"
            tab.webView.loadHTMLString("""
            <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
            <style>body{margin:0;font-family:-apple-system;background:#fff;color:#111;padding:0 20px}
            p{font-size:21px;line-height:1.55;margin:14px 0}
            a{color:#0645ad;text-decoration:none}
            #probe{padding-top:env(safe-area-inset-top)}
            @media (prefers-color-scheme: dark){body{background:#000;color:#f2f2f2}a{color:#6ea8fe}}
            </style></head>
            <body><div id="probe"></div><p><b>第一行 FIRST LINE</b> <span id="info"></span></p>
            <script>
            for(var i=1;i<=60;i++)document.write('<p>第'+i+'段：特點是<a href="#">自由內容</a>、自由編輯、自由版權。是目前全球網路上最大且最受大眾歡迎的<a href="#">參考工具書</a>，名列全球二十大最受歡迎的網站，其在<a href="#">搜尋引擎</a>中排名亦較為靠前。</p>');
            function u(){var p=getComputedStyle(document.getElementById("probe")).paddingTop;
            document.getElementById("info").textContent="innerH="+innerHeight+" envTop="+p}
            addEventListener("resize",u);setTimeout(u,400);setTimeout(u,1800);
            </script></body></html>
            """, baseURL: nil)
            if args.contains("-topblur") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    tab.webView.evaluateJavaScript(
                        "window.scrollTo(0, 640)",
                        completionHandler: nil)
                }
            }
        } else if args.contains("-wiki") {
            // 真 Wikipedia 長文捲動：對照 Ian 參考圖的狀態列模糊
            let tab = store.selectedTab
            tab.load(URL(string: "https://zh.wikipedia.org/wiki/%E7%B6%AD%E5%9F%BA%E7%99%BE%E7%A7%91")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
                tab.webView.evaluateJavaScript(
                    "window.scrollTo(0, 900)",
                    completionHandler: nil)
            }
        } else if args.contains("-google") {
            // 一般網站全幅延伸到玻璃列底下（無灰色保留帶）
            store.selectedTab.load(URL(string: "https://www.google.com/search?q=argon")!)
        } else if args.contains("-youtube") {
            // 驗證網站 fixed 底部導航欄坐在工具列上方不被蓋住
            store.selectedTab.load(URL(string: "https://m.youtube.com")!)
        } else if args.contains("-web") {
            store.selectedTab.load(URL(string: "https://example.com")!)
        }
        // -start：預設起始頁，不做任何事
    }
}

/// 單一頁面容器：新分頁從底部縮放＋模糊溶解進場。
struct PageContainer: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let isNewTab: Bool
    var topInset: CGFloat = 0
    var bottomAdditionalInset: CGFloat = 66
    var onSearchTap: () -> Void

    @State private var entered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(store: BrowserStore, tab: BrowserTab, isNewTab: Bool, topInset: CGFloat = 0,
         bottomAdditionalInset: CGFloat = 66,
         onSearchTap: @escaping () -> Void) {
        _store = ObservedObject(wrappedValue: store)
        _tab = ObservedObject(wrappedValue: tab)
        self.isNewTab = isNewTab
        self.topInset = topInset
        self.bottomAdditionalInset = bottomAdditionalInset
        self.onSearchTap = onSearchTap
        _entered = State(initialValue: !isNewTab)
    }

    var body: some View {
        Group {
            if tab.isStartPage {
                StartPageView(store: store, tab: tab, topInset: topInset, onSearchTap: onSearchTap)
            } else {
                // 一般網站：WebView 全幅延伸到浮動玻璃列底下，內容透出玻璃
                // （Safari 樣子），contentInset.bottom 讓捲到底的最後一行
                // 完整停在工具列/迷你膠囊上方、不被壓住。
                // 偵測到網站自帶 fixed/sticky 底部導航欄（YouTube 等）才
                // 切換 frame 內縮保留區：網站底部欄坐在工具列上方，
                // 工具列後方鋪網頁底色（那塊灰色只有這類網站需要）。
                // frame 頂邊延伸到螢幕最上（狀態列底下），底邊不變：
                // 一般網站全高、網站自帶底部欄時底邊仍內縮到工具列上方，
                // 2.0.3 雙模式底部版面不受影響。初始內容靠
                // contentInset.top = topInset+8 停在狀態列下方，
                // 捲動時內容鑽進狀態列區被原生 soft edge effect 真模糊。
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        WebTabView(tab: tab, topInset: topInset + 8,
                                   bottomAdditionalInset: tab.hasSiteBottomBar
                                       ? 0 : bottomAdditionalInset)
                            .frame(width: geo.size.width,
                                   height: max(0, geo.size.height
                                       - (tab.hasSiteBottomBar ? bottomAdditionalInset : 0)))
                            .animation(Anim.morphFast, value: tab.hasSiteBottomBar)
                        Spacer(minLength: 0)
                    }
                }
                    .background(
                        tab.isPrivate
                            ? Color(red: 0.11, green: 0.11, blue: 0.12)
                            : Color(uiColor: tab.underPageColor ?? .systemBackground))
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
