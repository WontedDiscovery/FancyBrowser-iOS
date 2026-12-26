import SwiftUI
import UIKit
import LocalAuthentication

struct ContentView: View {
    @StateObject private var store = BrowserStore()
    @ObservedObject private var extensionManager = ExtensionManager.shared
    @Namespace private var glassNamespace

    @State private var pageDragOffset: CGFloat = 0
    @State private var cardFrames: [UUID: CGRect] = [:]
    @State private var cardPreviewFrames: [UUID: CGRect] = [:]
    @State private var flyImage: UIImage?
    @State private var flyFrame: CGRect = .zero
    @State private var flyCorner: CGFloat = 0
    @State private var flyingTabID: UUID?
    /// 飛行中鎖定總覽/底部列輸入（約 0.5 秒），避免中途點擊把
    /// 動畫打斷成雙影；完成或安全計時器到點必定解鎖。
    @State private var isFlightActive = false
    /// 截圖驗證用：把飛行凍結在中途比例（launch argument 專用）
    @State private var debugFreezeFraction: CGFloat?
    @State private var debugProbe = false
    /// 飛行 generation：舊 timer 不得清除新一次飛行
    @State private var flyGeneration = 0
    @State private var didLaunchSetup = false
    @State private var privateUnlocked = false
    @State private var burstSerial = 0
    @State private var burstPoint: CGPoint = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            // root 座標系原點在 safe area 左上；全螢幕 rect 要往外擴
            // safe area，飛行快照才真正覆蓋狀態列到螢幕底。
            let fullRect = CGRect(
                x: -geo.safeAreaInsets.leading,
                y: -geo.safeAreaInsets.top,
                width: geo.size.width + geo.safeAreaInsets.leading + geo.safeAreaInsets.trailing,
                height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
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

                // 頂部真模糊：WebView frame 延伸到狀態列底下，捲入
                // 狀態列區的內容由 TopBlurView（UIVisualEffectView
                // backdrop blur＋漸層 mask）做 variable blur，越靠頂
                // 越糊、內容透出但糊掉（Safari 樣子）。實測 iOS 26
                // 原生 topEdgeEffect 在無系統 bar 的 WKWebView 上不
                // 會自己出現（run #26 截圖文字在狀態列下仍銳利），
                // 所以用真 backdrop blur，不用底色漸層洗白。
                if !store.selectedTab.isStartPage && !store.showOverview {
                    // 高度只比狀態列多 10pt 淡出尾巴：2.0.7 是 +28
                    // 且 mask 曲線太緩，模糊帶壓到狀態列下方已露出
                    // 的標題上半部（Ian 實機回報「模糊有點太下來
                    // 了」）。收回狀態列範圍、出下緣立刻銳利。
                    TopBlurView(safeTop: geo.safeAreaInsets.top)
                        .frame(width: geo.size.width,
                               height: geo.safeAreaInsets.top + 10)
                        .position(x: geo.size.width / 2,
                                  y: -geo.safeAreaInsets.top
                                      + (geo.safeAreaInsets.top + 10) / 2)
                        .allowsHitTesting(false)
                        .zIndex(1)
                }

                if store.showOverview {
                    TabOverviewView(
                        store: store,
                        flyingTabID: flyingTabID,
                        onSelect: { tab in selectFromOverview(tab, fullRect: fullRect) })
                        // 背景不透明、立即出現（Safari 式），不做整頁淡入疊影
                        .transition(reduceMotion ? .opacity : .identity)
                        .allowsHitTesting(!isFlightActive)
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
                            // 點選單外關閉也走同一條形變 spring，
                            // 玻璃縮回底部膠囊（搜尋同理）
                            withAnimation(reduceMotion ? Anim.reduced : Anim.morph) {
                                store.showSearch = false
                                store.showMenu = false
                            }
                        }
                        .zIndex(3)
                }

                // 飛入/飛出總覽的單一頁面快照：寬度填滿 flyFrame、
                // 頂部對齊、超出高度裁切——與卡片預覽完全相同的
                // 裁切方式，落點/起點與預覽逐像素對齊，不雙影。
                // 底下鋪網頁底色，快照高度不足時不透出底層。
                if let flyImage {
                    ZStack(alignment: .top) {
                        Color(uiColor: store.selectedTab.underPageColor ?? .systemBackground)
                        Image(uiImage: flyImage)
                            .resizable()
                            .frame(
                                width: flyFrame.width,
                                height: flyFrame.width * flyImage.size.height
                                    / max(flyImage.size.width, 1))
                    }
                    .frame(width: flyFrame.width, height: flyFrame.height, alignment: .top)
                    .clipShape(UnevenRoundedRectangle(
                        cornerRadii: RectangleCornerRadii(
                            topLeading: 0, bottomLeading: flyCorner,
                            bottomTrailing: flyCorner, topTrailing: 0),
                        style: .continuous))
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

                // 擴充功能 panel 底部抽屜（sidePanel 對映）
                if let panelID = extensionManager.panelExtensionID,
                   let record = extensionManager.record(for: panelID) {
                    VStack(spacing: 0) {
                        Spacer()
                        ExtensionPanelDrawer(record: record)
                            .frame(height: geo.size.height * 0.66)
                    }
                    .ignoresSafeArea(edges: .bottom)
                    .transition(.move(edge: .bottom))
                    .zIndex(6.5)
                }

                // 私密分頁 Face ID 鎖
                if store.settings.privateLock, store.isPrivateMode, !privateUnlocked {
                    privateLockOverlay
                        .zIndex(7)
                }

                if debugProbe {
                    // 截圖驗證：卡片/預覽 frame 與叉叉中心是否重疊
                    let tabID = store.selectedID
                    let card = cardFrames[tabID] ?? .zero
                    let preview = cardPreviewFrames[tabID] ?? .zero
                    let xCenter = CGPoint(x: card.maxX - 24, y: card.minY + 24)
                    VStack {
                        Spacer()
                        Text("PROBE card=\(Int(card.minX)),\(Int(card.minY)),\(Int(card.width))x\(Int(card.height)) preview=\(Int(preview.minX)),\(Int(preview.minY)),\(Int(preview.width))x\(Int(preview.height)) xCenter=\(Int(xCenter.x)),\(Int(xCenter.y)) xInPreview=\(preview.contains(xCenter)) tabs=\(store.tabs.count)")
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(Color.white)
                            .padding(10)
                            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
                            .padding(.horizontal, 12)
                            .padding(.bottom, 120)
                    }
                    .allowsHitTesting(false)
                    .zIndex(8)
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
                            onOpenOverview: { openOverview(fullRect: fullRect) },
                            onCloseOverview: { closeOverview(fullRect: fullRect) })
                    }
                    .frame(maxWidth: 640)
                    .frame(maxWidth: .infinity)
                }
                .allowsHitTesting(!isFlightActive)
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
            case .extensions:
                ExtensionsSheet(store: store)
            }
        }
        .sheet(item: Binding(
            get: { extensionManager.popupExtensionID.map {
                ExtensionSheetBox(id: $0) } },
            set: { extensionManager.popupExtensionID = $0?.id })) { box in
            ExtensionPopupSheet(extensionID: box.id)
        }
        .sheet(item: Binding(
            get: { extensionManager.optionsExtensionID.map {
                ExtensionSheetBox(id: $0) } },
            set: { extensionManager.optionsExtensionID = $0?.id })) { box in
            ExtensionOptionsSheet(extensionID: box.id)
        }
        .alert(extensionManager.pendingPrompt?.title ?? "擴充功能要求權限",
               isPresented: Binding(
                   get: { extensionManager.pendingPrompt != nil },
                   set: { _ in })) {
            Button("允許") {
                if let prompt = extensionManager.pendingPrompt {
                    extensionManager.resolvePrompt(prompt, granted: true)
                }
            }
            Button("拒絕", role: .cancel) {
                if let prompt = extensionManager.pendingPrompt {
                    extensionManager.resolvePrompt(prompt, granted: false)
                }
            }
        } message: {
            Text(extensionManager.pendingPrompt?.detail ?? "")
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

    // 頂部真模糊：TopBlurView 自疊 variable blur（見檔尾）。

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

    /// Safari 式單一快照形變：
    /// - 開啟前先抓最新快照（捲動位置與活頁面一致，不跳位）；
    /// - 總覽背景不透明立即出現、底層活頁面立即隱藏，飛行期間
    ///   只有一張快照在動，絕不與活頁面/卡片預覽疊影；
    /// - 快照頂部對齊填寬裁切，與卡片預覽同一裁切，精準落進
    ///   並填滿預覽區；完成當下才顯示卡片預覽並移除快照（同
    ///   一 transaction，不 crossfade）；
    /// - 返回時總覽全程保留，快照放大到全螢幕後才移除總覽、
    ///   顯示活頁面（同一 transaction）。
    private func openOverview(fullRect: CGRect, freezeAt: CGFloat? = nil) {
        guard !store.showOverview, !isFlightActive else { return }
        let tab = store.selectedTab
        Haptics.tap(.light)
        debugFreezeFraction = freezeAt
        if reduceMotion || tab.isStartPage {
            flyingTabID = nil
            flyImage = nil
            withAnimation(reduceMotion ? Anim.reduced : nil) {
                store.showOverview = true
            }
            return
        }
        tab.captureSnapshot { [self] image in
            guard !store.showOverview, !isFlightActive else { return }
            guard let image = image ?? tab.snapshot else {
                withTransaction(Transaction(animation: nil)) {
                    store.showOverview = true
                }
                return
            }
            flyGeneration += 1
            let generation = flyGeneration
            flyingTabID = tab.id
            flyImage = image
            flyFrame = fullRect
            flyCorner = 0
            isFlightActive = true
            withTransaction(Transaction(animation: nil)) {
                store.showOverview = true
            }
            // 等卡片版面完成、拿到預覽區最終位置後飛過去
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                flyToCard(tabID: tab.id, fullRect: fullRect,
                          attempt: 0, generation: generation)
            }
            scheduleFlightSafety(generation: generation, closing: false)
        }
    }

    private func flyToCard(tabID: UUID, fullRect: CGRect,
                           attempt: Int, generation: Int) {
        guard generation == flyGeneration, store.showOverview else { return }
        if let target = cardPreviewFrames[tabID], target.width > 10 {
            if let freeze = debugFreezeFraction {
                // 截圖驗證：凍結在中途，不跑動畫、不完成
                flyGeneration += 1
                flyFrame = interpolated(from: fullRect, to: target, fraction: freeze)
                flyCorner = 22 * freeze
                return
            }
            withAnimation(.spring(response: 0.52, dampingFraction: 0.88),
                          completionCriteria: .logicallyComplete) {
                flyFrame = target
                flyCorner = 22
            } completion: {
                finishOpenFlight(generation: generation)
            }
        } else if attempt < 8 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                flyToCard(tabID: tabID, fullRect: fullRect,
                          attempt: attempt + 1, generation: generation)
            }
        } else {
            finishOpenFlight(generation: generation)
        }
    }

    private func finishOpenFlight(generation: Int) {
        guard generation == flyGeneration, isFlightActive else { return }
        withTransaction(Transaction(animation: nil)) {
            flyingTabID = nil
            flyImage = nil
            isFlightActive = false
        }
    }

    private func selectFromOverview(_ tab: BrowserTab, fullRect: CGRect,
                                    freezeAt: CGFloat? = nil) {
        guard store.showOverview, !isFlightActive else { return }
        Haptics.tap(.light)
        debugFreezeFraction = freezeAt
        let sourceFrame = cardPreviewFrames[tab.id]
        if reduceMotion || tab.isStartPage || tab.snapshot == nil
            || sourceFrame == nil || (sourceFrame?.width ?? 0) <= 10 {
            withTransaction(Transaction(animation: nil)) {
                store.selectTab(tab)
                store.showOverview = false
                flyingTabID = nil
                flyImage = nil
            }
            return
        }
        flyGeneration += 1
        let generation = flyGeneration
        flyingTabID = tab.id
        flyImage = tab.snapshot
        flyFrame = sourceFrame!
        flyCorner = 22
        isFlightActive = true
        withTransaction(Transaction(animation: nil)) {
            store.selectTab(tab)
        }
        DispatchQueue.main.async {
            guard generation == flyGeneration else { return }
            if let freeze = debugFreezeFraction {
                flyGeneration += 1
                flyFrame = interpolated(from: sourceFrame!, to: fullRect,
                                        fraction: freeze)
                flyCorner = 22 * (1 - freeze)
                return
            }
            withAnimation(.spring(response: 0.52, dampingFraction: 0.88),
                          completionCriteria: .logicallyComplete) {
                flyFrame = fullRect
                flyCorner = 0
            } completion: {
                finishCloseFlight(generation: generation)
            }
        }
        scheduleFlightSafety(generation: generation, closing: true)
    }

    private func finishCloseFlight(generation: Int) {
        guard generation == flyGeneration, isFlightActive else { return }
        withTransaction(Transaction(animation: nil)) {
            store.showOverview = false
            flyingTabID = nil
            flyImage = nil
            isFlightActive = false
        }
    }

    /// 動畫完成回呼若因任何原因沒觸發，1.2 秒後強制收尾解鎖，
    /// 不讓輸入永久鎖死或快照殘留。
    private func scheduleFlightSafety(generation: Int, closing: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            guard generation == flyGeneration, isFlightActive else { return }
            if closing {
                finishCloseFlight(generation: generation)
            } else {
                finishOpenFlight(generation: generation)
            }
        }
    }

    private func interpolated(from: CGRect, to: CGRect,
                              fraction: CGFloat) -> CGRect {
        CGRect(
            x: from.origin.x + (to.origin.x - from.origin.x) * fraction,
            y: from.origin.y + (to.origin.y - from.origin.y) * fraction,
            width: from.width + (to.width - from.width) * fraction,
            height: from.height + (to.height - from.height) * fraction)
    }

    private func closeOverview(fullRect: CGRect) {
        selectFromOverview(store.selectedTab, fullRect: fullRect)
    }

    /// 截圖/自動化驗證用全螢幕 rect（root 座標系）
    private var debugFullRect: CGRect {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }
        let bounds = window?.bounds ?? UIScreen.main.bounds
        let top = window?.safeAreaInsets.top ?? 0
        return CGRect(x: 0, y: -top, width: bounds.width, height: bounds.height)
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
        if args.contains("-closelasttab") {
            // 關閉唯一分頁探針：總覽中滑關最後一個分頁的路徑，
            // 關完應回到全新起始頁且 App 存活（2.0.10 實機閃退）。
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                store.showOverview = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.2) {
                withTransaction(Transaction(animation: nil)) {
                    store.closeTab(store.selectedTab)
                    store.showOverview = false
                }
            }
        } else if args.contains("-tabsclose") {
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
        } else if args.contains("-menumorph") {
            // 選單形變中途截圖：2.0s 以 morph spring 開啟，
            // workflow 在不同等待時間各截一張，抓玻璃拉長中途。
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                withAnimation(.spring(response: 0.52, dampingFraction: 0.80)) {
                    store.showMenu = true
                }
            }
        } else if args.contains(where: { $0.hasPrefix("-menufreeze") }) {
            // 形變凍結探針：面板進度由 BottomChrome 固定，只載入頁面當背景
            store.selectedTab.load(URL(string: "https://example.com")!)
        } else if args.contains("-menuclose") {
            // 選單縮回中途截圖：先無動畫開啟，3.0s 以 morph 縮回。
            store.selectedTab.load(URL(string: "https://example.com")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                store.showMenu = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                withAnimation(.spring(response: 0.52, dampingFraction: 0.80)) {
                    store.showMenu = false
                }
            }
        } else if args.contains("-exttest") || args.contains("-extpanel")
                    || args.contains("-extensions") {
            // 擴充功能探針：安裝自備測試 fixture（僅模擬器驗證用）
            ExtensionFixture.installIfNeeded()
            store.selectedTab.load(URL(string: "https://example.com")!)
            if args.contains("-extensions") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    store.activeSheet = .extensions
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    if let record = ExtensionFixture.record() {
                        ExtensionManager.shared.openPanel(
                            extensionID: record.id)
                    }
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
            tab.load(URL(string: "https://en.m.wikipedia.org/wiki/Wikipedia")!)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) {
                tab.webView.evaluateJavaScript(
                    "window.scrollTo(0, 900)",
                    completionHandler: nil)
            }
        } else if args.contains("-overviewopen") || args.contains("-overviewmid")
                    || args.contains("-overviewreturnmid") || args.contains("-overviewprobe") {
            // 總覽飛行/叉叉驗證：兩個本機分頁，進總覽（可凍結中途）
            func localPage(_ tab: BrowserTab, title: String, color: String) {
                tab.isStartPage = false
                tab.urlString = "https://\(title).example/"
                tab.webView.loadHTMLString("""
                <!doctype html><html><head><title>\(title)</title>
                <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
                <style>body{margin:0;font-family:-apple-system;background:#fff;color:#111;padding:0 20px}
                h1{color:\(color)}p{font-size:20px;line-height:1.55}a{color:#0645ad}</style></head>
                <body><h1>\(title)</h1>
                <script>for(var i=1;i<=40;i++)document.write('<p>第'+i+'段：特點是<a href="#">自由內容</a>、自由編輯、自由版權，全球最大且最受大眾歡迎的參考工具書。</p>')</script>
                </body></html>
                """, baseURL: nil)
            }
            let tabA = store.selectedTab
            localPage(tabA, title: "PageA", color: "#0645ad")
            let tabB = store.newTab(isPrivate: false, zoom: false)
            localPage(tabB, title: "PageB", color: "#a33")
            store.selectedID = tabA.id
            if args.contains("-overviewprobe") { debugProbe = true }
            let freeze: CGFloat? = args.contains("-overviewmid") ? 0.45 : nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                openOverview(fullRect: debugFullRect, freezeAt: freeze)
                if args.contains("-overviewreturnmid") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        selectFromOverview(store.selectedTab,
                                           fullRect: debugFullRect, freezeAt: 0.45)
                    }
                }
            }
        } else if args.contains("-google") {
            // 一般網站全幅延伸到玻璃列底下（無灰色保留帶）
            store.selectedTab.load(URL(string: "https://www.google.com/search?q=argon")!)
        } else if args.contains("-youtube") || args.contains("-ytprobe") {
            // 驗證網站 fixed 底部導航欄坐在工具列上方不被蓋住
            let tab = store.selectedTab
            tab.load(URL(string: "https://m.youtube.com")!)
            if args.contains("-ytprobe") {
                // 探針：列出底部候選元素的 rect/position，注入黃色 overlay
                DispatchQueue.main.asyncAfter(deadline: .now() + 9.0) {
                    tab.webView.evaluateJavaScript("""
                    (function(){
                      var out=['innerH='+window.innerHeight+' clientH='+
                        document.documentElement.clientHeight];
                      var all=document.body.getElementsByTagName('*');
                      for(var i=0;i<all.length;i++){
                        var el=all[i],r=el.getBoundingClientRect();
                        if(r.width>300&&r.height>=28&&r.height<=130&&r.bottom>560){
                          var st=getComputedStyle(el);
                          out.push(el.tagName+'.'+String(el.className).slice(0,40)+
                            ' top='+Math.round(r.top)+' bot='+Math.round(r.bottom)+
                            ' h='+Math.round(r.height)+' pos='+st.position+
                            ' disp='+st.display+' vis='+st.visibility);
                        }
                      }
                      var d=document.createElement('div');
                      d.style.cssText='position:fixed;top:200px;left:0;right:0;'+
                        'background:yellow;color:#000;font-size:11px;z-index:2147483647;'+
                        'white-space:pre-wrap;padding:6px';
                      d.textContent=out.slice(0,14).join('\n');
                      d.id='ytprobe';document.documentElement.appendChild(d);setInterval(function(){if(!document.getElementById('ytprobe'))document.documentElement.appendChild(d);},1000);
                    })()
                    """, completionHandler: nil)
                }
            }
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
                        // 網站自帶底部欄時改用「frame 下移＋contentInset.top=0」：
                        // contentInset.top=55 會把 fixed 底部欄渲染位置推到
                        // frame 底邊以下（run #35 實測：frame 高 714、紅色
                        // 導航只在 y=713 露一條線，YouTube 底部欄完全被裁），
                        // 再怎麼縮 frame 都只是把那條線往上移、欄本體永遠
                        // 在 frame 外。改成 frame 頂邊下移到狀態列下方
                        // （offset topInset+8）、高度扣掉工具列與頂部偏移、
                        // contentInset.top=0，fixed 底部欄底緣正好落在
                        // 工具列上方且完整在 frame 內；頁面頂部與網站自帶
                        // fixed 頂欄位置不變（仍在狀態列下方）。一般網站
                        // 維持全幅＋contentInset.top 做頂部真模糊。
                        WebTabView(tab: tab,
                                   topInset: tab.hasSiteBottomBar ? 0 : topInset + 8,
                                   bottomAdditionalInset: tab.hasSiteBottomBar
                                       ? 0 : bottomAdditionalInset)
                            .frame(width: geo.size.width,
                                   height: max(0, geo.size.height
                                       - (tab.hasSiteBottomBar
                                           ? bottomAdditionalInset + topInset + 8 : 0)))
                            .offset(y: tab.hasSiteBottomBar ? topInset + 8 : 0)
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

/// 狀態列區 variable blur：UIVisualEffectView 的 backdrop blur
/// （真模糊底下捲動的網頁內容）＋垂直漸層 mask，頂部全模糊、
/// 在狀態列下緣附近陡降到接近 0（只留 10pt 淡出尾巴避免
/// 硬切），內容透出但糊掉，不是底色漸層洗白、也不是灰色塊。
/// mask 停點以實際 safeTop 計算，不同機型狀態列高度不同。
struct TopBlurView: UIViewRepresentable {
    let safeTop: CGFloat

    func makeUIView(context: Context) -> TopBlurUIView {
        let view = TopBlurUIView()
        view.safeTop = safeTop
        return view
    }

    func updateUIView(_ uiView: TopBlurUIView, context: Context) {
        if uiView.safeTop != safeTop {
            uiView.safeTop = safeTop
            uiView.setNeedsLayout()
        }
    }
}

/// mask frame 必須在 layoutSubviews 同步：makeUIView/updateUIView
/// 當下 bounds 還是 zero，mask frame 為零會讓整個 blur 不見
/// （run #27 證實：狀態列下文字仍銳利）。
///
/// material blur 的 tint 會把文字洗淡，所以優先把 backdrop
/// layer 的 filters 換成系統 variableBlur filter（無 tint、mask
/// 控制模糊半徑，Safari scroll edge 同款機制）；取不到 filter
/// 時退回 systemThinMaterial＋漸層 mask。
final class TopBlurUIView: UIVisualEffectView {
    /// 實際 safe area top（狀態列高度），mask 停點以它計算，
    /// 不寫死單一機型。由 TopBlurView 傳入。
    var safeTop: CGFloat = 59

    private let gradientMask = CAGradientLayer()
    private var variableBlurFilter: NSObject?
    private var appliedSize: CGSize = .zero
    private var appliedSafeTop: CGFloat = 0
    private var filterApplied = false

    /// mask 停點（y 座標 pt、alpha）：狀態列上段維持強模糊，
    /// 下緣前陡降，出狀態列只剩極弱尾巴。2.0.7 的曲線是
    /// 0.95→0.65@55%→0（總高 safeTop+28），狀態列下緣還剩
    /// 約一半模糊半徑，壓糊已露出的標題；現在 safeTop 處
    /// alpha 只剩約 0.1，標題完整銳利，又有 30pt 左右的
    /// 漸變距離不會硬切。
    private func maskStops(height: CGFloat) -> [(y: CGFloat, alpha: CGFloat)] {
        [
            (0, 0.95),
            (max(safeTop - 22, 0), 0.90),
            (max(safeTop - 8, 0), 0.38),
            (safeTop + 2, 0.10),
            (height, 0)
        ]
    }

    init() {
        // fallback 先用 systemThinMaterial（比 ultraThin 糊得多）；
        // variableBlur 套用成功後會換掉 backdrop filters 並藏起 tint。
        super.init(effect: UIBlurEffect(style: .systemThinMaterial))
        isUserInteractionEnabled = false
        // fallback 的漸層 mask 與 variable blur 共用同一組停點，
        // 在 layoutSubviews 依 bounds/safeTop 更新。
        gradientMask.startPoint = CGPoint(x: 0.5, y: 0)
        gradientMask.endPoint = CGPoint(x: 0.5, y: 1)
        layer.mask = gradientMask
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyVariableBlur()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientMask.frame = bounds
        if bounds.height > 0 {
            let stops = maskStops(height: bounds.height)
            gradientMask.colors = stops.map {
                UIColor.black.withAlphaComponent(min($0.alpha + 0.05, 1)).cgColor
            }
            gradientMask.locations = stops.map {
                NSNumber(value: Double(min(max($0.y / bounds.height, 0), 1)))
            }
        }
        applyVariableBlur()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 深/淺色切換時系統會重裝 backdrop filters，強制下一輪
        // layout 重新套用 variableBlur，否則會退回 material。
        filterApplied = false
        setNeedsLayout()
    }

    /// 真 variable blur：把 backdrop layer 的 filters 換成系統
    /// variableBlur filter（無 tint，mask alpha 控制每點模糊半徑，
    /// Safari scroll edge 同款機制）。
    ///
    /// 2.0.6 實機沒模糊的根因有兩個：
    /// 1. 這個函式從未被呼叫（dead code）；
    /// 2. 寫的是 NSClassFromString("CIFilter")，但 variableBlur 是
    ///    CAFilter 的 filter，CIFilter 沒有這個名字。
    /// 於是只剩被漸層 mask 弱化的 ultraThinMaterial，模擬器看似
    /// 有洗淡、實機標題完全銳利。現在在 didMoveToWindow 與每次
    /// layout 都嘗試套用（backdrop subview 在 init 時可能不存在），
    /// 套用成功後移除 mask、藏起 tint subview。
    private func applyVariableBlur() {
        guard bounds.width > 0, bounds.height > 0,
              let backdropLayer = subviews.first?.layer else { return }
        if filterApplied, appliedSize == bounds.size,
           appliedSafeTop == safeTop,
           let filter = variableBlurFilter,
           backdropLayer.filters?.contains(where: {
               ($0 as? NSObject) === filter
           }) == true {
            return
        }
        guard let filterClass = NSClassFromString("CAFilter") as? NSObject.Type
        else { return }
        let selector = NSSelectorFromString("filterWithName:")
        guard filterClass.responds(to: selector),
              let filter = filterClass.perform(selector, with: "variableBlur")?
                .takeUnretainedValue() as? NSObject
        else { return }
        // 半徑 14：22 在模擬器截圖糊成一片霧、文字形狀全消失；
        // 14 仍明顯不可讀但保留內容形狀，接近 Safari 參考圖。
        filter.setValue(14.0, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        filter.setValue(makeMaskImage(size: bounds.size),
                        forKey: "inputMaskImage")
        backdropLayer.filters = [filter]
        // backdrop scale 對齊螢幕倍率，避免未模糊邊緣像素化
        backdropLayer.setValue(UIScreen.main.scale, forKey: "scale")
        // 藏起 material tint subview，只留 backdrop blur，
        // 否則 tint 會把文字洗淡/形成灰帶。
        for subview in subviews.dropFirst() {
            subview.alpha = 0
            subview.isHidden = true
        }
        layer.mask = nil
        variableBlurFilter = filter
        appliedSize = bounds.size
        appliedSafeTop = safeTop
        filterApplied = true
    }

    /// mask 圖片：停點見 maskStops，filter 以圖片 alpha 線性
    /// 對應模糊半徑（alpha 0.95 ≈ radius 13.3，狀態列下緣
    /// alpha 約 0.1 ≈ radius 1.4，幾乎銳利）。
    private func makeMaskImage(size: CGSize) -> CGImage? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let stops = maskStops(height: size.height)
        let image = renderer.image { context in
            let colors = stops.map {
                UIColor.black.withAlphaComponent($0.alpha).cgColor
            } as CFArray
            let locations = stops.map {
                min(max($0.y / size.height, 0), 1)
            }
            guard let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: colors, locations: locations) else { return }
            context.cgContext.drawLinearGradient(
                gradient,
                start: CGPoint(x: 0, y: 0),
                end: CGPoint(x: 0, y: size.height),
                options: [])
        }
        return image.cgImage
    }
}


struct ExtensionSheetBox: Identifiable {
    var id: String
}
