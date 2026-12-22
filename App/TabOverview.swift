import SwiftUI

/// 分頁卡片在根座標系的位置，供飛入/飛出動畫使用。
struct CardFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 分頁卡片預覽區在根座標系的位置，飛行動畫精準落入預覽區（不含標題列）。
struct CardPreviewFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 分頁總覽：網格卡片 stagger 彈入、滑動關閉（旋轉飛出）、長按選單。
struct TabOverviewView: View {
    @ObservedObject var store: BrowserStore
    /// 飛行動畫進行中要隱藏的卡片（目前分頁）
    let flyingTabID: UUID?
    var onSelect: (BrowserTab) -> Void

    @State private var appeared = false
    @State private var searchText = ""
    @State private var selectedGroupID: UUID?
    @State private var showNewGroup = false
    @State private var newGroupName = ""
    @Environment(\.colorScheme) private var colorScheme

    private var visibleTabs: [BrowserTab] {
        store.tabs.filter { tab in
            if let selectedGroupID, tab.groupID != selectedGroupID { return false }
            let query = searchText.trimmingCharacters(in: .whitespaces).lowercased()
            if query.isEmpty { return true }
            return tab.displayTitle.lowercased().contains(query)
                || tab.displayDomain.lowercased().contains(query)
        }
    }

    private var groupColors: [Color] {
        [.indigo, .pink, .mint, .orange, .cyan, .purple]
    }

    private var isDark: Bool { store.isPrivateMode || colorScheme == .dark }

    var body: some View {
        ZStack {
            // 背景：依私密模式/深色模式 morph 色調
            (isDark
                ? Color(red: 0.11, green: 0.11, blue: 0.12)
                : Color(red: 0.95, green: 0.95, blue: 0.97))
                .ignoresSafeArea()
                .animation(.easeInOut(duration: 0.55), value: store.isPrivateMode)

            AuroraBackground(isPrivate: store.isPrivateMode, theme: store.settings.theme)
                .opacity(0.32)
                .allowsHitTesting(false)

            ScrollView(showsIndicators: false) {
                VStack(spacing: 18) {
                    Text(store.isPrivateMode ? "私密分頁" : "分頁")
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .foregroundStyle(isDark ? Color.white : Color.primary)
                        .padding(.top, 58)
                        .staggerIn(index: 0, appeared: appeared)

                    // 分頁搜尋
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("搜尋分頁", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PressableStyle(haptic: nil))
                        }
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 46)
                    .glassEffect(.regular, in: Capsule())
                    .padding(.horizontal, 18)
                    .staggerIn(index: 1, appeared: appeared)

                    // 群組篩選列
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            groupChip(title: "全部", color: .indigo, selected: selectedGroupID == nil) {
                                withAnimation(Anim.morphFast) { selectedGroupID = nil }
                            }
                            ForEach(store.groups) { group in
                                groupChip(
                                    title: group.name,
                                    color: groupColors[group.colorIndex % groupColors.count],
                                    selected: selectedGroupID == group.id
                                ) {
                                    withAnimation(Anim.morphFast) { selectedGroupID = group.id }
                                }
                                .contextMenu {
                                    Button(role: .destructive) {
                                        if selectedGroupID == group.id { selectedGroupID = nil }
                                        store.removeGroup(group)
                                    } label: {
                                        Label("刪除群組", systemImage: "trash")
                                    }
                                }
                            }
                            Button {
                                newGroupName = ""
                                showNewGroup = true
                            } label: {
                                Label("新群組", systemImage: "plus")
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                            }
                            .buttonStyle(PressableStyle())
                            .glassEffect(.regular.interactive(), in: Capsule())
                        }
                        .padding(.horizontal, 18)
                    }
                    .staggerIn(index: 2, appeared: appeared)

                    if visibleTabs.isEmpty {
                        ContentUnavailableView(
                            "沒有符合的分頁",
                            systemImage: "rectangle.on.rectangle.slash",
                            description: Text("換個關鍵字或群組試試。"))
                            .padding(.top, 40)
                    }

                    // iPhone 兩欄、iPad/橫向自動多欄
                    let columns = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16)]
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(Array(visibleTabs.enumerated()), id: \.element.id) { index, tab in
                            TabCardView(
                                store: store,
                                tab: tab,
                                isSelected: tab.id == store.selectedID,
                                isHiddenForFlight: tab.id == flyingTabID,
                                onSelect: { onSelect(tab) })
                                // 卡片只淡入、不縮放/位移：transform 會污染
                                // preference 回報的預覽區 frame，飛行落點
                                // 變成縮小內縮的白框（實機影片根因之一）。
                                .opacity(appeared || tab.id == flyingTabID ? 1 : 0)
                                .animation(
                                    .easeOut(duration: 0.28)
                                        .delay(Double(min(index, 8)) * 0.03),
                                    value: appeared)
                        }
                    }
                    .padding(.horizontal, 18)
                    Spacer(minLength: 110)
                }
            }
        }
        .onAppear {
            appeared = false
            DispatchQueue.main.async {
                withAnimation { appeared = true }
            }
            // 不在進總覽時重擷所有分頁：底層頁面已隱藏、背景分頁
            // 未渲染，擷到的空白圖會覆蓋好快照（run #26 證實）。
            // 目前分頁快照已在開啟飛行前擷取，其他分頁用既有快照。
        }
        .alert("新增分頁群組", isPresented: $showNewGroup) {
            TextField("群組名稱", text: $newGroupName)
            Button("取消", role: .cancel) {}
            Button("新增") {
                let name = newGroupName.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return }
                let group = store.addGroup(name: name)
                withAnimation(Anim.morphFast) { selectedGroupID = group.id }
            }
        }
    }

    private func groupChip(title: String, color: Color, selected: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? Color.white : Color.primary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .glassEffect(
            selected ? .regular.tint(color.opacity(0.85)).interactive() : .regular.interactive(),
            in: Capsule())
    }
}

struct TabCardView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool
    let isHiddenForFlight: Bool
    var onSelect: () -> Void

    @State private var dragOffset: CGSize = .zero
    @State private var isFlyingOut = false
    @State private var cardCenter: CGPoint = .zero

    var body: some View {
        VStack(spacing: 0) {
            // 標題列：標題區與叉叉是兩個獨立 Button，互不攔截。
            // （舊版整卡 onTapGesture+DragGesture+contextMenu 疊在一起，
            //   實機上叉叉與整卡點擊都被手勢吃掉、按了沒反應。）
            HStack(spacing: 0) {
                Button {
                    guard !isFlyingOut else { return }
                    onSelect()
                } label: {
                    HStack(spacing: 7) {
                        if let url = tab.currentURL {
                            FaviconView(urlString: url.absoluteString, size: 20, cornerRadius: 6,
                                        allowRemote: !tab.isPrivate)
                        } else {
                            Image(systemName: tab.isPrivate ? "eye.slash.fill" : "sparkles")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(tab.isPrivate ? Color.purple : Color.blue)
                                .frame(width: 20, height: 20)
                        }
                        Text(tab.displayTitle)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(Color.primary)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("tabTitleButton")

                Button {
                    flyOutAndClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.10), in: Circle())
                        // 視覺 26pt、觸控區 44pt
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("關閉分頁")
                .accessibilityIdentifier("closeTabButton")
            }
            .padding(.leading, 10)
            .padding(.trailing, 2)
            .padding(.vertical, 2)
            // 標題列（含叉叉）永遠在預覽之上
            .zIndex(1)

            // 頁面預覽（整塊是選取 Button，長按選單只掛在預覽上）
            Button {
                guard !isFlyingOut else { return }
                onSelect()
            } label: {
            ZStack(alignment: .top) {
                if let snapshot = tab.snapshot {
                    Image(uiImage: snapshot)
                        .resizable()
                        .scaledToFill()
                } else {
                    AuroraBackground(isPrivate: tab.isPrivate, animated: false)
                    VStack(spacing: 8) {
                        Image(systemName: tab.isPrivate ? "eye.slash.fill" : "sparkles")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.85) : Color.blue)
                        Text(tab.displayDomain)
                            .font(.caption)
                            .foregroundStyle(tab.isPrivate ? Color.white.opacity(0.7) : Color.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                    }
                }
                if tab.pinned {
                    VStack {
                        HStack {
                            Spacer()
                            Image(systemName: "pin.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(6)
                                .background(Color.blue.opacity(0.85), in: Circle())
                        }
                        Spacer()
                    }
                    .padding(8)
                }
                if tab.isPrivate {
                    VStack {
                        HStack {
                            Label("私密", systemImage: "eye.slash.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.purple.opacity(0.85), in: Capsule())
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(8)
                }
            }
            .frame(height: 210, alignment: .top)
            .clipped()
            // 關鍵：把 hit area 限制在預覽 frame 內。scaledToFill
            // 圖片會溢出 frame，.clipped() 只裁視覺不裁 hit testing，
            // 溢出區原本蓋住標題列叉叉，點叉叉變成點預覽選取分頁。
            .contentShape(Rectangle())
            // 飛行中只藏預覽圖，卡片外框/標題留著當落點，不產生雙重影像
            .opacity(isHiddenForFlight ? 0 : 1)
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: CardPreviewFrameKey.self,
                        value: [tab.id: geo.frame(in: .named("root"))])
                }
            }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("tabPreviewButton")
            .zIndex(0)
            .contextMenu { cardContextMenu }
        }
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(isSelected ? Color.blue.opacity(0.85) : Color.black.opacity(0.06),
                        lineWidth: isSelected ? 2.6 : 1)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.18), radius: 16, y: 8)
        .background {
            GeometryReader { geo in
                Color.clear
                    .preference(
                        key: CardFrameKey.self,
                        value: [tab.id: geo.frame(in: .named("root"))])
                    .onAppear {
                        let frame = geo.frame(in: .named("root"))
                        cardCenter = CGPoint(x: frame.midX, y: frame.midY)
                    }
            }
        }
        // 飛行中的卡片不可點/拖
        .allowsHitTesting(!isHiddenForFlight)
        .offset(dragOffset)
        .rotationEffect(.degrees(Double(dragOffset.width) / 22))
        .rotation3DEffect(
            .degrees(Double(dragOffset.width) / 14),
            axis: (x: 0, y: 1, z: 0),
            perspective: 0.55)
        .scaleEffect(isFlyingOut ? 0.85 : 1)
        // 拖曳用 simultaneousGesture：不攔截叉叉/選取 Button 的點擊，
        // 水平滑超過門檻才關閉；垂直捲動交給總覽 ScrollView。
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    guard abs(value.translation.width) > abs(value.translation.height) else { return }
                    dragOffset = CGSize(
                        width: value.translation.width,
                        height: value.translation.height * 0.35)
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let velocity = value.predictedEndTranslation.width - dx
                    if abs(dx) > 95 || abs(velocity) > 220 {
                        flyOutAndClose(direction: dx >= 0 ? 1 : -1)
                    } else if dragOffset != .zero {
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) {
                            dragOffset = .zero
                        }
                    }
                }
        )
    }

    @ViewBuilder
    private var cardContextMenu: some View {
        Button {
            store.togglePin(tab)
        } label: {
            Label(tab.pinned ? "取消釘選" : "釘選分頁",
                  systemImage: tab.pinned ? "pin.slash" : "pin")
        }
        Menu {
            Button {
                store.moveTab(tab, toGroup: nil)
            } label: {
                Label("無群組", systemImage: tab.groupID == nil ? "checkmark" : "tray")
            }
            ForEach(store.groups) { group in
                Button {
                    store.moveTab(tab, toGroup: group.id)
                } label: {
                    Label(group.name, systemImage: tab.groupID == group.id ? "checkmark" : "folder")
                }
            }
        } label: {
            Label("移動到群組", systemImage: "folder")
        }
        Button {
            store.duplicateTab(tab)
        } label: {
            Label("複製分頁", systemImage: "plus.square.on.square")
        }
        Button {
            withAnimation(Anim.morph) { store.closeOtherTabs(keeping: tab) }
        } label: {
            Label("關閉其他分頁", systemImage: "xmark.square")
        }
        Button(role: .destructive) {
            withAnimation(Anim.morph) { store.closeAllTabs() }
        } label: {
            Label("關閉全部分頁", systemImage: "trash")
        }
        if let url = tab.currentURL {
            Button {
                store.toggleFavorite(title: tab.displayTitle, urlString: url.absoluteString)
            } label: {
                Label(store.isFavorite(urlString: url.absoluteString) ? "移除我的最愛" : "加入我的最愛",
                      systemImage: "star")
            }
        }
        Button(role: .destructive) {
            flyOutAndClose()
        } label: {
            Label("關閉分頁", systemImage: "xmark")
        }
    }

    private func flyOutAndClose(direction: CGFloat = 1) {
        guard !isFlyingOut else { return }
        isFlyingOut = true
        let wasLastTab = store.tabs.count <= 1
        Haptics.tap(.medium)
        if cardCenter != .zero {
            store.triggerParticles(at: cardCenter)
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.8)) {
            dragOffset = CGSize(width: direction * 520, height: -60)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
            if wasLastTab {
                // 關掉唯一分頁：closeTab 會建立全新起始頁分頁，
                // 同步關閉總覽直接顯示起始頁，不留在總覽、
                // 也不假裝關了又長回來（分頁數維持 1，但是新分頁）。
                withTransaction(Transaction(animation: nil)) {
                    store.closeTab(tab)
                    store.showOverview = false
                }
            } else {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.82)) {
                    store.closeTab(tab)
                }
            }
        }
    }
}
