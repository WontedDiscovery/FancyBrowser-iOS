import SwiftUI
import UIKit
import WebKit

// MARK: - 資料模型

/// 使用者腳本（JS 或 CSS）。matchHost 為空字串代表適用全部網站，
/// 否則只在 host 相同（或其子網域，依注入端判斷）的頁面注入。
struct Userscript: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var name: String
    var code: String
    /// true = CSS，false = JavaScript
    var isCSS: Bool
    /// true = 文件開始（documentStart），false = 文件結束（documentEnd）
    var runAtStart: Bool
    var enabled: Bool
    var matchHost: String
}

/// 「隱藏元素」規則：在指定 host 的頁面隱藏符合 selector 的元素。
struct ZapRule: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var host: String
    var selector: String
    var date: Date = Date()
}

// MARK: - 使用者腳本列表

struct UserscriptsSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    /// 正在新增/編輯的腳本（新增時先建一筆草稿，儲存才寫回 store）
    @State private var editingScript: Userscript?

    var body: some View {
        NavigationStack {
            Group {
                if store.userscripts.isEmpty {
                    ContentUnavailableView {
                        Label("尚無使用者腳本", systemImage: "scroll")
                    } description: {
                        Text("加入自訂 JavaScript 或 CSS，\n在每個網頁自動注入執行。")
                    } actions: {
                        Button("新增腳本") { startNewScript() }
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(store.userscripts) { script in
                            scriptRow(script)
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        deleteScript(script)
                                    } label: {
                                        Label("刪除", systemImage: "trash")
                                    }
                                }
                                .contextMenu {
                                    Button {
                                        editingScript = script
                                    } label: {
                                        Label("編輯", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        deleteScript(script)
                                    } label: {
                                        Label("刪除", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
            .navigationTitle("使用者腳本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        startNewScript()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("新增腳本")
                }
            }
            .sheet(item: $editingScript) { script in
                UserscriptEditorView(
                    script: script,
                    isNew: !store.userscripts.contains(where: { $0.id == script.id })
                ) { saved in
                    saveScript(saved)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: 列

    private func scriptRow(_ script: Userscript) -> some View {
        HStack(spacing: 12) {
            Button {
                editingScript = script
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: script.isCSS ? "paintbrush" : "chevron.left.forwardslash.chevron.right")
                        .font(.body)
                        .foregroundStyle(script.enabled ? Color.accentColor : Color.secondary)
                        .frame(width: 36, height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.secondary.opacity(0.12)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(script.name.isEmpty ? "未命名腳本" : script.name)
                            .font(.subheadline)
                            .lineLimit(1)
                            .foregroundStyle(script.enabled ? Color.primary : Color.secondary)
                        Text(subtitle(for: script))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("啟用 \(script.name)", isOn: enabledBinding(for: script))
                .labelsHidden()
        }
    }

    private func subtitle(for script: Userscript) -> String {
        let type = script.isCSS ? "CSS" : "JavaScript"
        let timing = script.runAtStart ? "文件開始" : "文件結束"
        let host = script.matchHost.isEmpty ? "全部網站" : script.matchHost
        return "\(type)・\(timing)・\(host)"
    }

    private func enabledBinding(for script: Userscript) -> Binding<Bool> {
        Binding(
            get: {
                store.userscripts.first(where: { $0.id == script.id })?.enabled ?? script.enabled
            },
            set: { newValue in
                guard let index = store.userscripts.firstIndex(where: { $0.id == script.id }) else { return }
                store.userscripts[index].enabled = newValue
                store.saveUserscripts()
                Haptics.select()
            })
    }

    // MARK: 操作

    private func startNewScript() {
        editingScript = Userscript(
            name: "",
            code: "",
            isCSS: false,
            runAtStart: false,
            enabled: true,
            matchHost: "")
    }

    private func saveScript(_ script: Userscript) {
        if let index = store.userscripts.firstIndex(where: { $0.id == script.id }) {
            store.userscripts[index] = script
        } else {
            store.userscripts.append(script)
        }
        store.saveUserscripts()
        Haptics.success()
    }

    private func deleteScript(_ script: Userscript) {
        withAnimation(Anim.morphFast) {
            store.userscripts.removeAll(where: { $0.id == script.id })
        }
        store.saveUserscripts()
    }
}

// MARK: - 腳本編輯表單

private struct UserscriptEditorView: View {
    let isNew: Bool
    let onSave: (Userscript) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draft: Userscript

    init(script: Userscript, isNew: Bool, onSave: @escaping (Userscript) -> Void) {
        self.isNew = isNew
        self.onSave = onSave
        _draft = State(initialValue: script)
    }

    private var canSave: Bool {
        !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !draft.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本") {
                    TextField("名稱", text: $draft.name)
                        .autocorrectionDisabled(false)
                    Toggle("啟用", isOn: $draft.enabled)
                }

                Section("類型與注入時機") {
                    Picker("類型", selection: $draft.isCSS) {
                        Text("JavaScript").tag(false)
                        Text("CSS").tag(true)
                    }
                    .pickerStyle(.segmented)

                    Picker("注入時機", selection: $draft.runAtStart) {
                        Text("文件開始").tag(true)
                        Text("文件結束").tag(false)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    TextField("例如 example.com（留空 = 全部網站）", text: $draft.matchHost)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                } header: {
                    Text("適用網域")
                } footer: {
                    Text("只填 host 即可；留空代表每個網站都注入。")
                }

                Section(draft.isCSS ? "CSS 程式碼" : "JavaScript 程式碼") {
                    TextEditor(text: $draft.code)
                        .font(.system(.body, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                        .frame(minHeight: 220)
                }
            }
            .navigationTitle(isNew ? "新增腳本" : "編輯腳本")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("儲存") {
                        onSave(normalizedDraft())
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    /// 儲存前整理：名稱去頭尾空白；網域轉小寫，並去掉誤貼的 scheme 與路徑。
    private func normalizedDraft() -> Userscript {
        var result = draft
        result.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var host = draft.matchHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if host.hasPrefix("https://") {
            host = String(host.dropFirst("https://".count))
        } else if host.hasPrefix("http://") {
            host = String(host.dropFirst("http://".count))
        }
        if let slash = host.firstIndex(of: "/") {
            host = String(host[..<slash])
        }
        result.matchHost = host
        return result
    }
}

// MARK: - 隱藏元素規則

struct ZapRulesSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var showClearConfirm = false

    /// 依 host 分組（host 字母序，組內新的在前）
    private var grouped: [(host: String, rules: [ZapRule])] {
        let groups = Dictionary(grouping: store.zapRules, by: { $0.host })
        return groups.keys.sorted().map { host in
            (host: host, rules: (groups[host] ?? []).sorted(by: { $0.date > $1.date }))
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.zapRules.isEmpty {
                    ContentUnavailableView(
                        "尚無隱藏規則",
                        systemImage: "eye.slash",
                        description: Text("在網頁上點選要隱藏的元素後，\n規則會依網站列在這裡。"))
                } else {
                    List {
                        ForEach(grouped, id: \.host) { group in
                            Section {
                                ForEach(group.rules) { rule in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(rule.selector)
                                            .font(.system(.subheadline, design: .monospaced))
                                            .lineLimit(2)
                                            .textSelection(.enabled)
                                        Text(rule.date.formatted(date: .abbreviated, time: .shortened))
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                    .swipeActions(edge: .trailing) {
                                        Button(role: .destructive) {
                                            withAnimation(Anim.morphFast) {
                                                store.removeZapRule(rule)
                                            }
                                        } label: {
                                            Label("刪除", systemImage: "trash")
                                        }
                                    }
                                }
                            } header: {
                                HStack {
                                    Text(group.host)
                                    Spacer()
                                    Text("\(group.rules.count) 條")
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("隱藏元素規則")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                if !store.zapRules.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("全部清除", role: .destructive) {
                            showClearConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog(
                "清除全部隱藏規則？",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("全部清除", role: .destructive) {
                    withAnimation(Anim.morphFast) {
                        store.clearZapRules()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("共 \(store.zapRules.count) 條規則將被刪除，之後造訪這些網站時元素會重新顯示。")
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - 開發者工具

struct DevToolsSheet: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    private enum DevToolsTab: String, CaseIterable, Identifiable {
        case console = "Console"
        case runJS = "執行 JS"
        case source = "原始碼"
        var id: String { rawValue }
    }

    @State private var selectedTab: DevToolsTab = .console

    // 執行 JS
    @State private var jsInput = ""
    @State private var jsResult: String?
    @State private var jsIsError = false
    @State private var jsRunning = false

    // 原始碼
    @State private var sourceText = ""
    @State private var sourceError: String?
    @State private var sourceLoading = false
    @State private var sourceLoaded = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("工具", selection: $selectedTab) {
                    ForEach(DevToolsTab.allCases) { tool in
                        Text(tool.rawValue).tag(tool)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 8)

                Text(tab.currentURL?.absoluteString ?? tab.displayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal)

                Group {
                    switch selectedTab {
                    case .console:
                        consoleView
                    case .runJS:
                        runJSView
                    case .source:
                        sourceView
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(Anim.morphFast, value: selectedTab)
            .navigationTitle("開發者工具")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                if selectedTab == .console, !store.consoleLogs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("清除") { store.clearConsoleLogs() }
                    }
                }
                if selectedTab == .source {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            loadSource()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(sourceLoading)
                        .accessibilityLabel("重新載入原始碼")
                    }
                }
            }
            .onChange(of: selectedTab) { _, newTab in
                if newTab == .source, !sourceLoaded {
                    loadSource()
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: Console

    private var consoleView: some View {
        Group {
            if store.consoleLogs.isEmpty {
                ContentUnavailableView(
                    "尚無 Console 輸出",
                    systemImage: "terminal",
                    description: Text("網頁的 console.log 等訊息\n會出現在這裡。"))
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(store.consoleLogs.enumerated()), id: \.offset) { pair in
                                Text(pair.element)
                                    .font(.system(.caption, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .id(pair.offset)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.bottom, 12)
                    }
                    .onAppear {
                        proxy.scrollTo(store.consoleLogs.count - 1, anchor: .bottom)
                    }
                    .onChange(of: store.consoleLogs.count) { _, count in
                        withAnimation(Anim.morphFast) {
                            proxy.scrollTo(count - 1, anchor: .bottom)
                        }
                    }
                }
            }
        }
    }

    // MARK: 執行 JS

    private var runJSView: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $jsInput)
                    .font(.system(.body, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .frame(minHeight: 120, maxHeight: 200)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.secondary.opacity(0.3), lineWidth: 1))
                if jsInput.isEmpty {
                    Text("輸入 JavaScript，例如 document.title")
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
            }

            Button {
                runJavaScript()
            } label: {
                HStack(spacing: 6) {
                    if jsRunning {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "play.fill")
                    }
                    Text(jsRunning ? "執行中…" : "執行")
                        .font(.subheadline.weight(.semibold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(Capsule().fill(Color.accentColor))
                .foregroundStyle(Color.white)
            }
            .buttonStyle(PressableStyle())
            .disabled(jsRunning || jsInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(jsInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)

            if let jsResult {
                ScrollView {
                    Text(jsResult)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(jsIsError ? Color.red : Color.primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((jsIsError ? Color.red : Color.secondary).opacity(0.10)))
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal)
        .padding(.bottom, 12)
    }

    private func runJavaScript() {
        let code = jsInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !jsRunning else { return }
        jsRunning = true
        tab.webView.evaluateJavaScript(code) { result, error in
            DispatchQueue.main.async {
                jsRunning = false
                if let error {
                    jsIsError = true
                    jsResult = "錯誤：\(error.localizedDescription)"
                } else {
                    jsIsError = false
                    jsResult = Self.describeJSResult(result)
                }
            }
        }
    }

    private static func describeJSResult(_ result: Any?) -> String {
        guard let result else { return "undefined（無回傳值）" }
        if let string = result as? String {
            return string.isEmpty ? "（空字串）" : string
        }
        if let number = result as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if JSONSerialization.isValidJSONObject(result),
           let data = try? JSONSerialization.data(
               withJSONObject: result,
               options: [.prettyPrinted, .sortedKeys]),
           let text = String(data: data, encoding: .utf8) {
            return text
        }
        return String(describing: result)
    }

    // MARK: 原始碼

    private var sourceView: some View {
        Group {
            if sourceLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("載入原始碼中…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let sourceError {
                ContentUnavailableView {
                    Label("無法取得原始碼", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(sourceError)
                } actions: {
                    Button("重試") { loadSource() }
                        .buttonStyle(.borderedProminent)
                }
            } else if sourceText.isEmpty {
                ContentUnavailableView(
                    "尚無原始碼",
                    systemImage: "doc.text",
                    description: Text("目前頁面沒有可顯示的 HTML。"))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(sourceText.count >= 20000
                         ? "顯示前 20,000 字（可能已截斷）"
                         : "共 \(sourceText.count) 字")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal)
                    ScrollView([.vertical, .horizontal]) {
                        Text(sourceText)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.bottom, 12)
                    }
                }
            }
        }
    }

    private func loadSource() {
        guard !sourceLoading else { return }
        sourceLoading = true
        sourceError = nil
        // 在 JS 端先截斷，避免把整份 HTML 傳回來
        let js = "document.documentElement ? document.documentElement.outerHTML.slice(0, 20000) : ''"
        tab.webView.evaluateJavaScript(js) { result, error in
            DispatchQueue.main.async {
                sourceLoading = false
                sourceLoaded = true
                if let error {
                    sourceError = error.localizedDescription
                    sourceText = ""
                } else if let html = result as? String {
                    sourceText = String(html.prefix(20000))
                } else {
                    sourceText = ""
                }
            }
        }
    }
}
