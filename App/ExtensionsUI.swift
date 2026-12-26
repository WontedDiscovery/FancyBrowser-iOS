import SwiftUI
import UIKit
import WebKit
import UniformTypeIdentifiers

/// 通用 WKWebView 包裝（panel / popup / options 用）
struct ExtensionWebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

// MARK: - 管理頁

struct ExtensionsSheet: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject private var manager = ExtensionManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var prepared: PreparedExtensionPackage?
    @State private var importError: String?
    @State private var installIDText = ""
    @State private var downloading = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showImporter = true
                    } label: {
                        Label("從「檔案」匯入 .zip / .crx",
                              systemImage: "square.and.arrow.down")
                    }
                    HStack {
                        TextField("Chrome Web Store 擴充功能 ID（32 字元）",
                                  text: $installIDText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.footnote, design: .monospaced))
                        Button(downloading ? "下載中…" : "安裝") {
                            Task { await downloadByID() }
                        }
                        .disabled(downloading
                                  || !ExtensionPackage.isValidExtensionID(installIDText))
                    }
                    Text("以 ID 安裝會向 Google 下載該擴充功能的 .crx 並驗證 ID 與權限，確認後才啟用。Argon 不內建任何第三方擴充功能。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("安裝")
                }

                Section("已安裝") {
                    if manager.records.isEmpty {
                        ContentUnavailableView(
                            "尚無擴充功能",
                            systemImage: "puzzlepiece.extension",
                            description: Text("匯入 .zip / .crx，或輸入 Chrome Web Store ID 安裝。私密分頁不執行擴充功能。"))
                    }
                    ForEach(manager.records) { record in
                        NavigationLink {
                            ExtensionDetailView(store: store, recordID: record.id)
                        } label: {
                            extensionRow(record)
                        }
                    }
                }

                Section {
                    NavigationLink {
                        ExtensionDiagnosticsView()
                    } label: {
                        Label("診斷與活動記錄", systemImage: "stethoscope")
                    }
                } footer: {
                    Text("原型支援：MV3/MV2 載入、panel 抽屜、popup、options、storage/scripting/tabs 等 WebKit API，以及 sidePanel/tabGroups/debugger 子集相容層。登入與配對是否被擴充功能後端接受，需實機驗證。")
                }
            }
            .navigationTitle("擴充功能")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.zip, .data],
                          allowsMultipleSelection: false) { result in
                handleImport(result)
            }
            .sheet(item: Binding(
                get: { prepared.map { PreparedBox(package: $0) } },
                set: { prepared = $0?.package })) { box in
                ExtensionInstallConfirmView(package: box.package) { confirmed in
                    if confirmed {
                        do {
                            _ = try manager.install(box.package)
                            store.showToast("已安裝「\(box.package.name)」",
                                            icon: "puzzlepiece.extension.fill")
                        } catch {
                            importError = error.localizedDescription
                        }
                    }
                    prepared = nil
                }
            }
            .alert("匯入失敗", isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } })) {
                Button("好", role: .cancel) { importError = nil }
            } message: {
                Text(importError ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func extensionRow(_ record: InstalledExtension) -> some View {
        HStack(spacing: 12) {
            extensionIcon(record)
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text("\(record.version) · \(manager.loadStates[record.id] ?? (record.enabled ? "待載入" : "已停用"))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { record.enabled },
                set: { manager.setEnabled($0, for: record) }))
                .labelsHidden()
        }
    }

    @ViewBuilder
    func extensionIcon(_ record: InstalledExtension) -> some View {
        if let iconPath = record.iconPath,
           let image = UIImage(contentsOfFile:
               ExtensionPackage.patchedURL(for: record)
                   .appendingPathComponent(iconPath).path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 8))
        } else {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.blue.opacity(0.15))
                .overlay {
                    Image(systemName: "puzzlepiece.extension.fill")
                        .foregroundStyle(Color.blue)
                }
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            prepared = try ExtensionPackage.prepare(
                data: data, sourceDescription: "檔案匯入（\(url.lastPathComponent)）")
        } catch {
            importError = error.localizedDescription
        }
    }

    private func downloadByID() async {
        let id = installIDText
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ExtensionPackage.isValidExtensionID(id) else { return }
        downloading = true
        defer { downloading = false }
        // Chrome Web Store 更新端點（使用者主動觸發的下載）
        var components = URLComponents(
            string: "https://clients2.google.com/service/update2/crx")!
        components.queryItems = [
            URLQueryItem(name: "response", value: "redirect"),
            // prodversion 太舊會拿到 204 空回應（新擴充功能要求
            // minimum_chrome_version 137+），拉到 145
            URLQueryItem(name: "prodversion", value: "145.0.0.0"),
            URLQueryItem(name: "acceptformat", value: "crx2,crx3"),
            URLQueryItem(name: "x", value: "id=\(id)&installsource=ondemand&uc")
        ]
        do {
            guard let url = components.url else { throw URLError(.badURL) }
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                             + "AppleWebKit/537.36 (KHTML, like Gecko) "
                             + "Chrome/145.0.0.0 Safari/537.36",
                             forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse,
               !(200..<300).contains(http.statusCode) {
                throw NSError(domain: "ArgonExtension", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey:
                                  "下載失敗（HTTP \(http.statusCode)），請確認 ID 正確"])
            }
            prepared = try ExtensionPackage.prepare(
                data: data, sourceDescription: "Chrome Web Store ID 安裝",
                expectedID: id)
        } catch {
            importError = error.localizedDescription
        }
    }
}

private struct PreparedBox: Identifiable {
    var package: PreparedExtensionPackage
    var id: String { package.extensionID + package.version }
}

// MARK: - 安裝確認（權限揭露）

struct ExtensionInstallConfirmView: View {
    let package: PreparedExtensionPackage
    let onDecision: (Bool) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(package.name).font(.title3.weight(.semibold))
                        Text("版本 \(package.version) · Manifest V\(package.manifestVersion)")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(package.extensionID)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        Text(package.sourceDescription)
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if !package.requestedPermissions.isEmpty {
                    Section("要求的權限") {
                        ForEach(package.requestedPermissions, id: \.self) { permission in
                            Label(permission, systemImage: "key.fill")
                                .font(.system(.body, design: .monospaced))
                        }
                    }
                }
                if !package.hostPermissions.isEmpty {
                    Section("網站存取範圍") {
                        ForEach(package.hostPermissions, id: \.self) { host in
                            Label(host, systemImage: "globe")
                                .font(.system(.footnote, design: .monospaced))
                        }
                    }
                }
                if !package.compatPermissions.isEmpty {
                    Section {
                        ForEach(package.compatPermissions, id: \.self) { permission in
                            Label(permission, systemImage: "wrench.and.screwdriver.fill")
                                .font(.system(.body, design: .monospaced))
                        }
                    } header: {
                        Text("Argon 相容層接手")
                    } footer: {
                        Text("WebKit 原生不支援這些 API，Argon 以相容層提供子集：sidePanel 顯示為底部抽屜、tabGroups 對映 Argon 分頁群組、debugger 僅限授權群組且可隨時停止。nativeMessaging 僅供相容層與 Argon 溝通，iPhone 上沒有桌面 host。")
                    }
                }
                Section {
                    Button("安裝並啟用") { onDecision(true) }
                        .font(.body.weight(.semibold))
                    Button("取消", role: .cancel) { onDecision(false) }
                }
            }
            .navigationTitle("安裝擴充功能")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - 詳情

struct ExtensionDetailView: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject private var manager = ExtensionManager.shared
    @Environment(\.dismiss) private var dismiss
    let recordID: String
    @State private var confirmRemove = false

    private var record: InstalledExtension? { manager.record(for: recordID) }

    var body: some View {
        Group {
            if let record {
                List {
                    Section {
                        LabeledContent("狀態",
                                       value: manager.loadStates[record.id] ?? "—")
                        LabeledContent("版本", value: record.version)
                        LabeledContent("Manifest", value: "V\(record.manifestVersion)")
                        LabeledContent("來源", value: record.sourceDescription)
                        Toggle("啟用", isOn: Binding(
                            get: { record.enabled },
                            set: { manager.setEnabled($0, for: record) }))
                    }
                    Section("開啟") {
                        if record.panelPath != nil {
                            Button {
                                dismiss()
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                    manager.openPanel(extensionID: record.id)
                                }
                            } label: {
                                Label("開啟 Panel（底部抽屜）",
                                      systemImage: "sidebar.right")
                            }
                            .disabled(!record.enabled)
                        }
                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                                manager.performAction(extensionID: record.id)
                            }
                        } label: {
                            Label("執行 Action / Popup",
                                  systemImage: "cursorarrow.click")
                        }
                        .disabled(!record.enabled)
                        if record.optionsPath != nil {
                            Button {
                                manager.openOptions(extensionID: record.id)
                            } label: {
                                Label("選項頁", systemImage: "gearshape")
                            }
                            .disabled(!record.enabled)
                        }
                    }
                    if !record.compatPermissions.isEmpty
                        || record.requestedPermissions.contains("debugger") {
                        Section {
                            if let attached = manager.debuggerAttached[record.id],
                               !attached.isEmpty {
                                Label("正在操作 \(attached.count) 個分頁",
                                      systemImage: "dot.radiowaves.left.and.right")
                                    .foregroundStyle(Color.orange)
                            }
                            Button(role: .destructive) {
                                manager.stopDebugger(extensionID: record.id)
                            } label: {
                                Label("停止分頁操作並撤銷授權",
                                      systemImage: "hand.raised.fill")
                            }
                            ForEach(store.groups) { group in
                                Toggle("授權群組「\(group.name)」",
                                       isOn: groupAuthorizationBinding(record, group))
                            }
                        } header: {
                            Text("分頁操作授權（debugger 子集）")
                        } footer: {
                            Text("擴充功能只能操作它建立的分頁群組或你在此授權的群組；操作會記錄在活動記錄，敏感動作仍走擴充功能自己的核准流程。")
                        }
                    }
                    Section("權限") {
                        ForEach(record.requestedPermissions, id: \.self) { permission in
                            Text(permission)
                                .font(.system(.footnote, design: .monospaced))
                        }
                        ForEach(record.hostPermissions, id: \.self) { host in
                            Label(host, systemImage: "globe")
                                .font(.system(.footnote, design: .monospaced))
                        }
                        if !record.compatPermissions.isEmpty {
                            Text("相容層接手：\(record.compatPermissions.joined(separator: ", "))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section {
                        Button("移除擴充功能", role: .destructive) {
                            confirmRemove = true
                        }
                    }
                }
            } else {
                ContentUnavailableView("擴充功能已移除",
                                       systemImage: "puzzlepiece.extension")
            }
        }
        .navigationTitle(record?.name ?? "擴充功能")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("移除「\(record?.name ?? "")」？",
                            isPresented: $confirmRemove,
                            titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                if let record { manager.remove(record) }
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("套件副本與設定會一併刪除。")
        }
    }

    private func groupAuthorizationBinding(
        _ record: InstalledExtension, _ group: TabGroup) -> Binding<Bool> {
        Binding(
            get: { record.debuggerGroupIDs.contains(group.id.uuidString) },
            set: { granted in
                guard var updated = manager.record(for: record.id) else { return }
                if granted {
                    if !updated.debuggerGroupIDs.contains(group.id.uuidString) {
                        updated.debuggerGroupIDs.append(group.id.uuidString)
                    }
                } else {
                    updated.debuggerGroupIDs.removeAll(
                        where: { $0 == group.id.uuidString })
                }
                manager.replaceRecord(updated)
            })
    }
}

// MARK: - 診斷

struct ExtensionDiagnosticsView: View {
    @ObservedObject private var manager = ExtensionManager.shared
    @State private var copied = false

    var body: some View {
        List {
            Section {
                Button {
                    UIPasteboard.general.string = diagnosticText
                    copied = true
                    Haptics.success()
                } label: {
                    Label(copied ? "已複製診斷文字" : "複製診斷文字",
                          systemImage: "doc.on.doc")
                }
            } footer: {
                Text("診斷不含憑證、cookie 或頁面內容。實機測試卡住時，把這段文字貼回來即可定位步驟。")
            }
            Section("擴充功能狀態") {
                if manager.records.isEmpty {
                    Text("尚無擴充功能").foregroundStyle(.secondary)
                }
                ForEach(manager.records) { record in
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(record.name) \(record.version)")
                            .font(.body.weight(.medium))
                        Text(manager.loadStates[record.id] ?? "—")
                            .font(.footnote).foregroundStyle(.secondary)
                        if let context = manager.contexts[record.id],
                           !context.errors.isEmpty {
                            ForEach(Array(context.errors.enumerated()),
                                    id: \.offset) { _, error in
                                Text(error.localizedDescription)
                                    .font(.footnote)
                                    .foregroundStyle(Color.red)
                            }
                        }
                    }
                }
            }
            Section("活動記錄（分頁操作）") {
                if manager.activityLog.isEmpty {
                    Text("尚無記錄").foregroundStyle(.secondary)
                }
                ForEach(Array(manager.activityLog.reversed().enumerated()),
                        id: \.offset) { _, line in
                    Text(line).font(.system(.footnote, design: .monospaced))
                }
            }
            Section("診斷記錄") {
                if manager.diagnosticLog.isEmpty {
                    Text("尚無記錄").foregroundStyle(.secondary)
                }
                ForEach(Array(manager.diagnosticLog.reversed().enumerated()),
                        id: \.offset) { _, line in
                    Text(line).font(.system(.footnote, design: .monospaced))
                }
            }
        }
        .navigationTitle("診斷與活動記錄")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var diagnosticText: String {
        var lines: [String] = []
        lines.append("Argon 擴充功能診斷")
        lines.append("iOS \(UIDevice.current.systemVersion)")
        for record in manager.records {
            lines.append("- \(record.name) \(record.version) id=\(record.id) "
                         + "MV\(record.manifestVersion) "
                         + "狀態=\(manager.loadStates[record.id] ?? "—") "
                         + "patch=\(record.patchLevel)")
            lines.append("  權限: \(record.requestedPermissions.joined(separator: ","))")
            lines.append("  host: \(record.hostPermissions.joined(separator: ","))")
            lines.append("  相容層: \(record.compatPermissions.joined(separator: ","))"
                         + " compatVersion=\(ExtensionPackage.compatStamp(for: record).map(String.init) ?? "無戳記")"
                         + "/\(ExtensionCompat.compatVersion)")
            lines.append("  background 型態: \(ExtensionPackage.backgroundDescription(for: record))")
            lines.append("  background 狀態: \(manager.backgroundStates[record.id] ?? "尚未載入")")
            lines.append("  compat 心跳: \(manager.compatHeartbeats[record.id] ?? "無（compat 未在任何 context 執行或 bridge 未通）")")
            lines.append("  panel=\(record.panelPath ?? "無") "
                         + "popup=\(record.popupPath ?? "無") "
                         + "options=\(record.optionsPath ?? "無")")
            switch manager.panelStates[record.id] {
            case .loading:
                lines.append("  panel 狀態: 載入中")
            case .finished:
                lines.append("  panel 狀態: 已載入完成")
            case .failed(let reason):
                lines.append("  panel 狀態: 載入失敗 \(reason)")
            case .none:
                lines.append("  panel 狀態: 尚未開啟")
            }
            if let webView = manager.panelWebViews[record.id] {
                lines.append("  panel URL: \(webView.url?.absoluteString ?? "無")"
                             + " isLoading=\(webView.isLoading)")
            }
            if let context = manager.contexts[record.id] {
                lines.append("  baseURL=\(context.baseURL.absoluteString)")
                lines.append("  已授權權限: \(context.currentPermissions.map { $0.rawValue }.sorted().joined(separator: ","))")
                lines.append("  網站存取: \(context.currentPermissionMatchPatterns.map { $0.string }.sorted().joined(separator: ","))")
                for error in context.errors {
                    lines.append("  context 錯誤: \(ExtensionManager.describe(error))")
                }
            }
        }
        lines.append("--- 活動記錄 ---")
        lines.append(contentsOf: manager.activityLog.suffix(50))
        lines.append("--- 診斷記錄 ---")
        lines.append(contentsOf: manager.diagnosticLog.suffix(80))
        return lines.joined(separator: "\n")
    }
}

// MARK: - Panel 底部抽屜

struct ExtensionPanelDrawer: View {
    @ObservedObject private var manager = ExtensionManager.shared
    let record: InstalledExtension

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Capsule()
                    .fill(Color.secondary.opacity(0.4))
                    .frame(width: 40, height: 5)
                Spacer()
            }
            .padding(.top, 8)
            HStack(spacing: 10) {
                Text(record.name)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let attached = manager.debuggerAttached[record.id],
                   !attached.isEmpty {
                    Label("操作分頁中", systemImage: "dot.radiowaves.left.and.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.orange)
                    Button("停止") {
                        manager.stopDebugger(extensionID: record.id)
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Button {
                    manager.reloadPanel(extensionID: record.id)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("重新載入 Panel")
                Button {
                    manager.closePanel()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("關閉 Panel")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()
            if let webView = manager.panelWebView(for: record) {
                ZStack {
                    ExtensionWebViewHost(webView: webView)
                    // 載入狀態可見：黑屏無訊息不可再發生
                    switch manager.panelStates[record.id] {
                    case .loading:
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在為你開啟面板，請稍候…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(20)
                        .background(.regularMaterial,
                                    in: RoundedRectangle(cornerRadius: 16))
                    case .failed(let reason):
                        VStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                                .foregroundStyle(.orange)
                            Text("面板載入未完成")
                                .font(.headline)
                            Text(reason)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                            Button("重新載入") {
                                manager.reloadPanel(extensionID: record.id)
                            }
                            .buttonStyle(.borderedProminent)
                            Text("若仍無法開啟，請到「擴充功能 → 診斷與活動記錄」複製診斷文字傳回，我會接著處理。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(uiColor: .systemBackground))
                    case .finished, .none:
                        EmptyView()
                    }
                }
            } else if manager.panelStates[record.id] == .loading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在為你開啟面板，請稍候…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(
                    "Panel 尚未就緒",
                    systemImage: "sidebar.right",
                    description: Text(manager.loadStates[record.id]
                                      ?? "擴充功能未載入"))
                    .frame(maxHeight: .infinity)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .clipShape(UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: 24, bottomLeading: 0,
                bottomTrailing: 0, topTrailing: 24),
            style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 24, y: -6)
    }
}

// MARK: - Popup / Options sheet

struct ExtensionPopupSheet: View {
    @ObservedObject private var manager = ExtensionManager.shared
    let extensionID: String

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(manager.record(for: extensionID)?.name ?? "擴充功能")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("完成") { manager.popupExtensionID = nil }
                    .font(.subheadline.weight(.semibold))
            }
            .padding(16)
            Divider()
            if let action = manager.popupActions[extensionID],
               let webView = action.popupWebView {
                ExtensionWebViewHost(webView: webView)
            } else {
                ContentUnavailableView("Popup 尚未就緒",
                                       systemImage: "cursorarrow.click")
                    .frame(maxHeight: .infinity)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct ExtensionOptionsSheet: View {
    @ObservedObject private var manager = ExtensionManager.shared
    let extensionID: String

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(manager.record(for: extensionID)?.name ?? "擴充功能") 選項")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button("完成") { manager.optionsExtensionID = nil }
                    .font(.subheadline.weight(.semibold))
            }
            .padding(16)
            Divider()
            if let webView = manager.optionsWebViews[extensionID] {
                ExtensionWebViewHost(webView: webView)
            } else {
                ContentUnavailableView("選項頁尚未就緒",
                                       systemImage: "gearshape")
                    .frame(maxHeight: .infinity)
            }
        }
        .presentationDetents([.large])
    }
}
