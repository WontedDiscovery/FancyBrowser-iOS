import SwiftUI
import UIKit
import WebKit

/// Chrome 擴充功能宿主：一個 WKWebExtensionController 管理全部已啟用
/// 擴充功能。一般分頁在建立時 attach controller；私密分頁不 attach、
/// 不出現在 extension 的 tab/window 模型裡。
/// 所有方法假設在 main thread 呼叫（UI 與 WebKit delegate 皆然）。
final class ExtensionManager: NSObject, ObservableObject {
    static let shared = ExtensionManager()

    let controller: WKWebExtensionController
    weak var store: BrowserStore?

    @Published var records: [InstalledExtension] = []
    @Published var loadStates: [String: String] = [:]
    @Published var diagnosticLog: [String] = []
    @Published var activityLog: [String] = []
    /// 底部抽屜目前顯示的 panel（extension ID），nil = 關閉
    @Published var panelExtensionID: String?
    @Published var popupExtensionID: String?
    @Published var optionsExtensionID: String?
    @Published var pendingPrompt: ExtensionPermissionPrompt?
    /// debugger 目前 attach 中的分頁（extension ID -> tab UUIDs）
    @Published var debuggerAttached: [String: Set<UUID>] = [:]
    /// panel 載入狀態（extension ID -> 狀態文字），抽屜顯示載入/失敗
    @Published var panelStates: [String: PanelLoadState] = [:]
    /// background 狀態（extension ID -> 狀態文字），診斷用
    @Published var backgroundStates: [String: String] = [:]
    /// compat 心跳（extension ID -> 最近一次心跳描述），診斷用：
    /// 分辨 compat 有沒有在 background context 執行
    @Published var compatHeartbeats: [String: String] = [:]
    /// module fixture background 自報結果（模擬器自檢用）
    var moduleFixtureReport: String?

    /// NSError 完整描述（domain/code/underlying），診斷不要只有
    /// 「發生錯誤」這種無法定位的文字
    static func describe(_ error: Error) -> String {
        let ns = error as NSError
        var text = "\(ns.localizedDescription) "
            + "[\(ns.domain) \(ns.code)]"
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            text += " underlying=[\(underlying.domain) "
                + "\(underlying.code)] \(underlying.localizedDescription)"
        }
        return text
    }

    enum PanelLoadState: Equatable {
        case loading
        case finished
        case failed(String)
    }

    var contexts: [String: WKWebExtensionContext] = [:]
    var panelWebViews: [String: WKWebView] = [:]
    var popupActions: [String: WKWebExtension.Action] = [:]
    var optionsWebViews: [String: WKWebView] = [:]
    var tabAdapters: [UUID: ExtensionTabAdapter] = [:]
    lazy var windowAdapter = ExtensionWindowAdapter(manager: self)
    var eventPorts: [String: [WKWebExtension.MessagePort]] = [:]
    var contextMenuItems: [String: [[String: Any]]] = [:]
    var sessionStorage: [String: [String: Any]] = [:]
    var panelOptionsByExtension: [String: [String: Any]] = [:]
    var panelBehaviorByExtension: [String: [String: Any]] = [:]
    /// 擴充功能自己建立的分頁（debugger 授權範圍的一部分）
    var createdTabIDs: [String: Set<UUID>] = [:]
    /// Argon 群組 UUID -> Chrome tabGroups 整數 ID
    var groupIntIDs: [UUID: Int] = [:]
    private var nextGroupIntID = 1
    private var promptQueue: [ExtensionPermissionPrompt] = []
    private var didStartLoading = false

    private static let recordsKey = "extensions.v1"
    private static let groupMapKey = "extensions.groupMap.v1"
    private static let controllerID =
        UUID(uuidString: "A7E5C0DE-1234-4ABC-9DEF-0123456789AB")!

    override init() {
        let configuration = WKWebExtensionController.Configuration(
            identifier: Self.controllerID)
        controller = WKWebExtensionController(configuration: configuration)
        super.init()
        controller.delegate = self
        loadRecords()
        loadGroupMap()
    }

    // MARK: 記錄持久化

    private func loadRecords() {
        guard let data = UserDefaults.standard.data(forKey: Self.recordsKey),
              let decoded = try? JSONDecoder().decode([InstalledExtension].self,
                                                      from: data) else { return }
        records = decoded
    }

    func saveRecords() {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: Self.recordsKey)
        }
    }

    private func loadGroupMap() {
        guard let raw = UserDefaults.standard.dictionary(forKey: Self.groupMapKey)
                as? [String: Int] else { return }
        for (key, value) in raw {
            if let uuid = UUID(uuidString: key) {
                groupIntIDs[uuid] = value
                nextGroupIntID = max(nextGroupIntID, value + 1)
            }
        }
    }

    func saveGroupMap() {
        let raw = Dictionary(uniqueKeysWithValues:
            groupIntIDs.map { ($0.key.uuidString, $0.value) })
        UserDefaults.standard.set(raw, forKey: Self.groupMapKey)
    }

    func groupIntID(for uuid: UUID) -> Int {
        if let existing = groupIntIDs[uuid] { return existing }
        let value = nextGroupIntID
        nextGroupIntID += 1
        groupIntIDs[uuid] = value
        saveGroupMap()
        return value
    }

    func groupUUID(forIntID intID: Int) -> UUID? {
        groupIntIDs.first(where: { $0.value == intID })?.key
    }

    func record(for id: String) -> InstalledExtension? {
        records.first(where: { $0.id == id })
    }

    func log(_ message: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        diagnosticLog.append("[\(stamp)] \(message)")
        if diagnosticLog.count > 300 {
            diagnosticLog = Array(diagnosticLog.suffix(300))
        }
    }

    func logActivity(_ message: String) {
        let stamp = Self.timeFormatter.string(from: Date())
        activityLog.append("[\(stamp)] \(message)")
        if activityLog.count > 300 {
            activityLog = Array(activityLog.suffix(300))
        }
        log(message)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    // MARK: 啟動與載入

    /// store 建立後呼叫一次：載入全部已啟用擴充功能。
    func startIfNeeded() {
        guard !didStartLoading else { return }
        didStartLoading = true
        for record in records where record.enabled {
            // crash-loop 防護：上次載入標記還在 = 載入時 crash，
            // 先停用該擴充功能，讓 app 能進去處理，不要鎖死啟動。
            if UserDefaults.standard.bool(
                forKey: Self.loadMarkerKey(record.id)) {
                UserDefaults.standard.removeObject(
                    forKey: Self.loadMarkerKey(record.id))
                var disabled = record
                disabled.enabled = false
                replaceRecord(disabled)
                loadStates[record.id] = "已自動停用（上次載入時異常結束）"
                log("「\(record.name)」上次載入時異常結束，已自動停用")
                continue
            }
            Task { await load(record) }
        }
    }

    private static func loadMarkerKey(_ id: String) -> String {
        "extensions.loadInProgress.\(id)"
    }

    @MainActor
    func load(_ record: InstalledExtension) async {
        guard contexts[record.id] == nil else { return }
        loadStates[record.id] = "載入中…"
        UserDefaults.standard.set(true,
                                  forKey: Self.loadMarkerKey(record.id))
        UserDefaults.standard.synchronize()
        defer {
            UserDefaults.standard.removeObject(
                forKey: Self.loadMarkerKey(record.id))
        }
        do {
            // Argon 升級後相容層有新版：先重 patch 已安裝副本，
            // 否則 background 仍跑安裝當下的舊 polyfill（2.0.10 實機
            // 證據：panel stub 已注入，background 仍拋 serviceWorker 錯）
            if try ExtensionPackage.refreshCompatIfNeeded(record) {
                log("「\(record.name)」相容層已更新至 v\(ExtensionCompat.compatVersion)，已自動重 patch")
            }
            try await loadOnce(record)
            loadStates[record.id] = "已載入"
            log("已載入擴充功能「\(record.name)」\(record.version)")
        } catch {
            log("載入「\(record.name)」失敗：\(error.localizedDescription)")
            // 降級重試：嚴格 patch（只留 WebKit 認識的 key/權限）
            if record.patchLevel == 0 {
                do {
                    try ExtensionPackage.repatch(record, level: 1)
                    var updated = record
                    updated.patchLevel = 1
                    replaceRecord(updated)
                    try await loadOnce(updated)
                    loadStates[record.id] = "已載入（嚴格相容模式）"
                    log("「\(record.name)」以嚴格相容模式載入成功")
                    return
                } catch {
                    log("嚴格模式重試仍失敗：\(error.localizedDescription)")
                }
            }
            loadStates[record.id] = "載入失敗：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func loadOnce(_ record: InstalledExtension) async throws {
        let patched = ExtensionPackage.patchedURL(for: record)
        let webExtension = try await WKWebExtension(resourceBaseURL: patched)
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = record.id
        // 注意：不要覆寫 context.baseURL 為 chrome-extension://。
        // 2.0.9 模擬器驗證顯示載入時 app 直接 crash 並形成啟動 crash loop；
        // 保留 WebKit 預設 webkit-extension:// origin，runtime.id 仍為 Chrome ID。
        NSLog("[ext] context ready %@", record.id)
        context.isInspectable = true
        context.hasAccessToPrivateData = false
        // 安裝確認時使用者已看過權限清單：一次授予 manifest 要求的權限
        for permission in webExtension.requestedPermissions {
            context.setPermissionStatus(.grantedExplicitly, for: permission)
        }
        for pattern in webExtension.requestedPermissionMatchPatterns {
            context.setPermissionStatus(.grantedExplicitly, for: pattern)
        }
        NSLog("[ext] controller.load %@", record.id)
        try controller.load(context)
        contexts[record.id] = context
        NSLog("[ext] controller loaded %@", record.id)
        // controller.load 成功即清除 crash 標記；background 之後
        // 就算 hang/被終止，也不該讓下次啟動誤判 crash 而停用。
        UserDefaults.standard.removeObject(
            forKey: Self.loadMarkerKey(record.id))
        // 既有分頁由 delegate openWindowsFor/windowAdapter 初始填入，
        // 不要再手動 didOpenTab/didActivateTab 重複通知。
        if !webExtension.hasBackgroundContent {
            backgroundStates[record.id] = "無 background content"
            log("「\(record.name)」hasBackgroundContent=false")
        }
        if webExtension.hasBackgroundContent {
            // background 載入不擋 load 完成（模擬器實測可能久候）；
            // 獨立 Task await，不取消 ObjC async 橋接，結果寫診斷。
            let name = record.name
            let extID = record.id
            backgroundStates[record.id] = "載入中"
            Task { @MainActor in
                do {
                    try await context.loadBackgroundContent()
                    self.backgroundStates[extID] = "已就緒"
                    self.log("「\(name)」background 已就緒")
                    NSLog("[ext] background ready %@", extID)
                } catch {
                    self.backgroundStates[extID] =
                        "載入未完成：\(Self.describe(error))"
                    self.log("「\(name)」background 載入未完成：\(Self.describe(error))")
                }
                for error in context.errors {
                    self.log("「\(name)」context 錯誤（background 後）：\(Self.describe(error))")
                }
            }
        }
        for error in context.errors {
            log("「\(record.name)」context 錯誤：\(Self.describe(error))")
        }
    }

    func unload(_ record: InstalledExtension) {
        if let context = contexts[record.id] {
            try? controller.unload(context)
            contexts[record.id] = nil
        }
        panelWebViews[record.id] = nil
        popupActions[record.id] = nil
        optionsWebViews[record.id] = nil
        eventPorts[record.id]?.forEach { $0.disconnect() }
        eventPorts[record.id] = nil
        debuggerAttached[record.id] = nil
        if panelExtensionID == record.id { panelExtensionID = nil }
        loadStates[record.id] = "已停用"
        log("已停用擴充功能「\(record.name)」")
    }

    func setEnabled(_ enabled: Bool, for record: InstalledExtension) {
        var updated = record
        updated.enabled = enabled
        replaceRecord(updated)
        if enabled {
            Task { await load(updated) }
        } else {
            unload(updated)
        }
    }

    func remove(_ record: InstalledExtension) {
        unload(record)
        records.removeAll(where: { $0.id == record.id })
        saveRecords()
        try? FileManager.default.removeItem(
            at: ExtensionPackage.folderURL(for: record))
        loadStates[record.id] = nil
        log("已移除擴充功能「\(record.name)」")
    }

    func install(_ prepared: PreparedExtensionPackage) throws -> InstalledExtension {
        if let existing = record(for: prepared.extensionID) {
            unload(existing)
            records.removeAll(where: { $0.id == existing.id })
        }
        let record = try ExtensionPackage.install(prepared)
        records.append(record)
        saveRecords()
        log("已安裝擴充功能「\(record.name)」\(record.version)（\(record.sourceDescription)）")
        Task { await load(record) }
        return record
    }

    func replaceRecord(_ updated: InstalledExtension) {
        if let index = records.firstIndex(where: { $0.id == updated.id }) {
            records[index] = updated
        } else {
            records.append(updated)
        }
        saveRecords()
    }

    // MARK: 分頁模型通知（由 BrowserStore 呼叫）

    func adapter(for tab: BrowserTab) -> ExtensionTabAdapter {
        if let existing = tabAdapters[tab.id] { return existing }
        let adapter = ExtensionTabAdapter(tab: tab, manager: self)
        tabAdapters[tab.id] = adapter
        return adapter
    }

    func tabOpened(_ tab: BrowserTab) {
        guard !tab.isPrivate, !contexts.isEmpty else { return }
        controller.didOpenTab(adapter(for: tab))
    }

    func tabClosed(_ tab: BrowserTab) {
        guard !tab.isPrivate else { return }
        if let adapter = tabAdapters[tab.id] {
            controller.didCloseTab(adapter, windowIsClosing: false)
            tabAdapters[tab.id] = nil
        }
        for id in debuggerAttached.keys {
            debuggerAttached[id]?.remove(tab.id)
        }
    }

    func tabActivated(_ tab: BrowserTab, previous: BrowserTab?) {
        guard !tab.isPrivate, !contexts.isEmpty else { return }
        let previousAdapter = previous.flatMap {
            $0.isPrivate ? nil : adapter(for: $0)
        }
        controller.didActivateTab(adapter(for: tab),
                                  previousActiveTab: previousAdapter)
    }

    func tabPropertiesChanged(_ tab: BrowserTab,
                              _ properties: WKWebExtension.TabChangedProperties) {
        guard !tab.isPrivate, !contexts.isEmpty else { return }
        controller.didChangeTabProperties(properties, for: adapter(for: tab))
    }

    /// 一般分頁（extension 可見的集合，順序即 index）
    var visibleTabs: [BrowserTab] {
        store?.tabs.filter { !$0.isPrivate } ?? []
    }

    // MARK: Panel / Popup / Options 呈現

    func openPanel(extensionID: String) {
        guard let record = record(for: extensionID) else { return }
        if record.panelPath == nil {
            // 沒有 side panel 的擴充功能退回 action popup
            performAction(extensionID: extensionID)
            return
        }
        panelExtensionID = extensionID
        if let existing = panelWebViews[extensionID], !existing.isLoading,
           existing.url != nil {
            panelStates[extensionID] = .finished
        } else {
            panelStates[extensionID] = .loading
        }
        pushEvent(extensionID: extensionID, event: "sidePanel.onOpened",
                  args: [["windowId": 1, "path": record.panelPath ?? ""]])
        log("開啟「\(record.name)」panel")
        // 先喚醒 background 再載入 panel：panel 一開就可能
        // runtime.connect 連 background，worker 未就緒時 port
        // 會因無 onConnect listener 直接斷開（fixture 自檢證實）。
        Task { @MainActor in
            if let context = contexts[extensionID],
               context.webExtension.hasBackgroundContent {
                do {
                    try await context.loadBackgroundContent()
                    backgroundStates[extensionID] = "已就緒"
                    log("「\(record.name)」background 已就緒（panel）")
                } catch {
                    backgroundStates[extensionID] =
                        "喚醒未完成：\(Self.describe(error))"
                    log("「\(record.name)」background 喚醒未完成："
                        + Self.describe(error))
                }
            }
            guard panelExtensionID == extensionID,
                  let current = self.record(for: extensionID) else { return }
            _ = panelWebView(for: current)
            // 抽屜可能已先渲染「尚未就緒」，強制刷新狀態；
            // webview 已載入完成時不要停在「載入中」
            if let webView = panelWebViews[extensionID],
               !webView.isLoading, webView.url != nil,
               panelStates[extensionID] == .loading {
                panelStates[extensionID] = .finished
            }
            objectWillChange.send()
        }
    }

    func closePanel() {
        if let id = panelExtensionID {
            pushEvent(extensionID: id, event: "sidePanel.onClosed",
                      args: [["windowId": 1]])
        }
        panelExtensionID = nil
    }

    func panelWebView(for record: InstalledExtension) -> WKWebView? {
        if let existing = panelWebViews[record.id] { return existing }
        guard let context = contexts[record.id],
              let path = record.panelPath,
              let configuration = context.webViewConfiguration else {
            log("panel 無法建立（context 或 panelPath 缺失）：\(record.name)")
            return nil
        }
        // 診斷注入（所有 frame，含 panel 內嵌的遠端 iframe）：
        // 1) navigator.serviceWorker stub——webkit-extension 父頁面
        //    內的 iframe 沒有 serviceWorker，網頁呼叫 register 會
        //    拋 TypeError 中斷啟動（2.0.9 實機黑屏證據）。
        // 2) error/console.error 摘要回報宿主診斷（只記訊息與
        //    來源 host+path，不含頁面內容/憑證）。
        let ucc = configuration.userContentController
        ucc.add(self, name: "argonPanelDiag")
        ucc.addUserScript(WKUserScript(
            source: ExtensionCompat.serviceWorkerStubJS,
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        ucc.addUserScript(WKUserScript(
            source: Self.panelDiagJS,
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.navigationDelegate = self
        panelStates[record.id] = .loading
        if let url = URL(string: path, relativeTo: context.baseURL) {
            log("panel 載入開始：\(url.absoluteString)")
            webView.load(URLRequest(url: url))
        } else {
            panelStates[record.id] = .failed("panel 路徑無法解析：\(path)")
            log("panel 路徑無法解析：\(path)（base \(context.baseURL.absoluteString)）")
        }
        panelWebViews[record.id] = webView
        return webView
    }

    /// panel 重新載入（抽屜失敗狀態與手動重試用）
    func reloadPanel(extensionID: String) {
        guard let record = record(for: extensionID),
              let context = contexts[extensionID],
              let path = record.panelPath,
              let webView = panelWebViews[extensionID],
              let url = URL(string: path, relativeTo: context.baseURL)
        else { return }
        panelStates[extensionID] = .loading
        log("panel 重新載入：\(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    /// panel 頁面與其 iframe 的錯誤摘要擷取（診斷用）
    static let panelDiagJS = """
    (function () {
      if (window.__argonPanelDiag) return;
      window.__argonPanelDiag = true;
      function report(kind, message) {
        try {
          window.webkit.messageHandlers.argonPanelDiag.postMessage({
            kind: kind,
            message: String(message || '').slice(0, 300),
            page: location.protocol + '//' + location.host
              + location.pathname
          });
        } catch (e) {}
      }
      window.__argonMsgCounts = {};
      window.addEventListener('message', function (e) {
        var origin = e.origin || '(no-origin)';
        window.__argonMsgCounts[origin] =
          (window.__argonMsgCounts[origin] || 0) + 1;
      });
      window.addEventListener('error', function (e) {
        report('js-error', e.message
          + (e.filename ? ' @ ' + e.filename + ':' + e.lineno : ''));
      });
      window.addEventListener('unhandledrejection', function (e) {
        var r = e.reason;
        report('js-rejection',
          (r && r.message) ? r.message : String(r));
      });
      var origError = console.error;
      console.error = function () {
        try {
          report('console-error', Array.prototype.map.call(
            arguments, function (a) {
              try {
                return typeof a === 'object' ? JSON.stringify(a)
                  : String(a);
              } catch (_) { return String(a); }
            }).join(' '));
        } catch (e) {}
        return origError.apply(console, arguments);
      };
    })();
    """

    func performAction(extensionID: String) {
        guard let context = contexts[extensionID],
              let store, !store.selectedTab.isPrivate else { return }
        context.userGesturePerformed(in: adapter(for: store.selectedTab))
        context.performAction(for: adapter(for: store.selectedTab))
    }

    func openOptions(extensionID: String) {
        guard let record = record(for: extensionID),
              let context = contexts[extensionID] else { return }
        if optionsWebViews[extensionID] == nil,
           let configuration = context.webViewConfiguration {
            let webView = WKWebView(frame: .zero, configuration: configuration)
            if let url = context.optionsPageURL
                ?? record.optionsPath.flatMap({ URL(string: $0, relativeTo: context.baseURL) }) {
                webView.load(URLRequest(url: url))
            }
            optionsWebViews[extensionID] = webView
        }
        optionsExtensionID = extensionID
    }

    // MARK: 事件推播（connectNative port）

    func pushEvent(extensionID: String, event: String, args: [Any]) {
        guard let ports = eventPorts[extensionID], !ports.isEmpty else { return }
        let message: [String: Any] = ["event": event, "args": args]
        for port in ports where !port.isDisconnected {
            Task { try? await port.sendMessage(message) }
        }
    }

    /// 合成 chrome.webNavigation 事件推給有該權限的已啟用擴充功能。
    /// polyfill 只在原生事件缺席時才用 registry 接這條推播，
    /// 原生事件存在時 listener 掛在原生上、不會重複觸發。
    /// 私密分頁不送（擴充功能本來就不在私密分頁執行）。
    func pushWebNavigation(event: String, tab: BrowserTab, url: URL?,
                           error: String? = nil) {
        guard !tab.isPrivate else { return }
        let details: [String: Any] = [
            "tabId": tabIndex(of: tab),
            "url": url?.absoluteString ?? "",
            "frameId": 0,
            "parentFrameId": -1,
            "processId": 0,
            "timeStamp": Date().timeIntervalSince1970 * 1000,
            "transitionType": "link",
            "transitionQualifiers": [String](),
            "error": error ?? ""
        ]
        for record in records where record.enabled
            && record.requestedPermissions.contains("webNavigation") {
            pushEvent(extensionID: record.id,
                      event: "webNavigation.\(event)", args: [details])
        }
    }

    func pushCreatedNavigationTarget(sourceTab: BrowserTab, url: URL?) {
        guard !sourceTab.isPrivate else { return }
        let details: [String: Any] = [
            "sourceTabId": tabIndex(of: sourceTab),
            "sourceProcessId": 0,
            "sourceFrameId": 0,
            "url": url?.absoluteString ?? "",
            "tabId": -1,
            "timeStamp": Date().timeIntervalSince1970 * 1000
        ]
        for record in records where record.enabled
            && record.requestedPermissions.contains("webNavigation") {
            pushEvent(extensionID: record.id,
                      event: "webNavigation.onCreatedNavigationTarget",
                      args: [details])
        }
    }

    // MARK: 權限詢問佇列

    func enqueuePrompt(_ prompt: ExtensionPermissionPrompt) {
        promptQueue.append(prompt)
        if pendingPrompt == nil {
            pendingPrompt = promptQueue.removeFirst()
        }
        // 90 秒未回應視為拒絕，避免擴充功能永久卡住
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            self?.resolvePrompt(prompt, granted: false, timedOut: true)
        }
    }

    func resolvePrompt(_ prompt: ExtensionPermissionPrompt, granted: Bool,
                       timedOut: Bool = false) {
        guard !prompt.resolved else { return }
        prompt.resolved = true
        if timedOut {
            log("權限詢問逾時，已拒絕：\(prompt.title)")
        }
        prompt.completion(granted)
        promptQueue.removeAll(where: { $0.id == prompt.id })
        if pendingPrompt?.id == prompt.id {
            pendingPrompt = promptQueue.isEmpty ? nil : promptQueue.removeFirst()
        }
    }
}

final class ExtensionPermissionPrompt: Identifiable {
    let id = UUID()
    let title: String
    let detail: String
    let completion: (Bool) -> Void
    var resolved = false

    init(title: String, detail: String, completion: @escaping (Bool) -> Void) {
        self.title = title
        self.detail = detail
        self.completion = completion
    }
}

// MARK: - Panel navigation / 診斷訊息

extension ExtensionManager: WKNavigationDelegate, WKScriptMessageHandler {
    private func panelID(for webView: WKWebView) -> String? {
        panelWebViews.first(where: { $0.value === webView })?.key
    }

    func webView(_ webView: WKWebView,
                 didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let id = panelID(for: webView) else { return }
        panelStates[id] = .loading
        log("panel 導航開始：\(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView,
                 didFinish navigation: WKNavigation!) {
        guard let id = panelID(for: webView) else { return }
        panelStates[id] = .finished
        log("panel 載入完成：\(webView.url?.absoluteString ?? "?")")
        // 探針：證明 polyfill 有跑、serviceWorker stub 在、iframe 目標
        let probe = """
        (function () {
          var frames = [];
          try {
            var list = document.querySelectorAll('iframe');
            for (var i = 0; i < list.length && i < 4; i++) {
              try {
                var u = new URL(list[i].src);
                var cs = getComputedStyle(list[i]);
                frames.push(u.protocol + '//' + u.host + u.pathname
                  + ' opacity=' + cs.opacity
                  + ' visibility=' + cs.visibility
                  + ' display=' + cs.display);
              } catch (e) { frames.push('(src 無法解析)'); }
            }
          } catch (e) {}
          var root = document.getElementById('root');
          return JSON.stringify({
            readyState: document.readyState,
            compat: !!(window.chrome && chrome.__argonCompat),
            serviceWorker: typeof navigator.serviceWorker,
            rootChildren: root ? root.childElementCount : -1,
            bodyChildren: document.body
              ? document.body.childElementCount : -1,
            iframes: frames,
            messages: window.__argonMsgCounts || {}
          });
        })()
        """
        webView.evaluateJavaScript(probe) { [weak self] result, error in
            if let text = result as? String {
                self?.log("panel 探針：\(text)")
            } else if let error {
                self?.log("panel 探針失敗：\(error.localizedDescription)")
            }
        }
        // render 看門狗：shell 載入完成卻遲遲不 render（root 空、
        // 無 iframe）時顯示可見失敗，不要無限載入提示（2.0.10
        // 實機：rootChildren=0、iframes=[]、一直停在載入提示）。
        for delay in [4.0, 9.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                [weak self, weak webView] in
                guard let self, let webView,
                      self.panelStates[id] == .finished,
                      self.panelExtensionID == id else { return }
                webView.evaluateJavaScript(probe) { result, _ in
                    guard let text = result as? String,
                          let data = text.data(using: .utf8),
                          let dict = (try? JSONSerialization
                            .jsonObject(with: data)) as? [String: Any]
                    else { return }
                    self.log("panel 探針（\(Int(delay))s）：\(text)")
                    let rootChildren = dict["rootChildren"] as? Int ?? -1
                    let bodyChildren = dict["bodyChildren"] as? Int ?? -1
                    let iframes = dict["iframes"] as? [Any] ?? []
                    let emptyShell = (rootChildren == 0)
                        || (bodyChildren <= 1 && iframes.isEmpty)
                    let messages = dict["messages"] as? [String: Any] ?? [:]
                    let messageCount = messages.values
                        .compactMap { $0 as? Int }.reduce(0, +)
                    let silentIframe = !iframes.isEmpty
                        && messageCount == 0
                    if delay >= 9.0, (emptyShell && iframes.isEmpty)
                        || silentIframe,
                       self.panelStates[id] == .finished {
                        let bg = self.backgroundStates[id] ?? "未知"
                        self.panelStates[id] = .failed(
                            "面板已載入但內容未出現（background：\(bg)；"
                            + "iframe=\(iframes.count) "
                            + "postMessage=\(messageCount)）。"
                            + "請重新載入；仍失敗請複製診斷文字回報。")
                        self.log("panel render 逾時：rootChildren="
                                 + "\(rootChildren) bodyChildren=\(bodyChildren)"
                                 + " iframes=\(iframes.count)"
                                 + " postMessage=\(messageCount)"
                                 + " background=\(bg)")
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView,
                 didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        guard let id = panelID(for: webView) else { return }
        panelStates[id] = .failed(error.localizedDescription)
        log("panel 載入失敗（provisional）：\(error.localizedDescription)"
            + " url=\(webView.url?.absoluteString ?? "?")")
    }

    func webView(_ webView: WKWebView,
                 didFail navigation: WKNavigation!,
                 withError error: Error) {
        guard let id = panelID(for: webView) else { return }
        panelStates[id] = .failed(error.localizedDescription)
        log("panel 載入失敗：\(error.localizedDescription)"
            + " url=\(webView.url?.absoluteString ?? "?")")
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage) {
        guard message.name == "argonPanelDiag",
              let dict = message.body as? [String: Any] else { return }
        let kind = dict["kind"] as? String ?? "?"
        let page = dict["page"] as? String ?? ""
        switch kind {
        case "sw-register":
            let script = dict["script"] as? String ?? ""
            log("serviceWorker.register stub 被呼叫（panel frame）："
                + "\(script.prefix(120)) page=\(page)")
        default:
            let text = dict["message"] as? String ?? ""
            log("panel \(kind)：\(text.prefix(300)) page=\(page)")
        }
    }
}

// MARK: - Tab / Window adapter

final class ExtensionTabAdapter: NSObject, WKWebExtensionTab {
    weak var tab: BrowserTab?
    weak var manager: ExtensionManager?
    private var observations: [NSKeyValueObservation] = []

    init(tab: BrowserTab, manager: ExtensionManager) {
        self.tab = tab
        self.manager = manager
        super.init()
        let webView = tab.webView
        observations = [
            webView.observe(\.title) { [weak self] _, _ in
                self?.notify([.title])
            },
            webView.observe(\.url) { [weak self] _, _ in
                self?.notify([.URL])
            },
            webView.observe(\.isLoading) { [weak self] _, _ in
                self?.notify([.loading])
            }
        ]
    }

    private func notify(_ properties: WKWebExtension.TabChangedProperties) {
        guard let tab, let manager else { return }
        DispatchQueue.main.async {
            manager.tabPropertiesChanged(tab, properties)
        }
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        manager?.windowAdapter
    }

    func indexInWindow(for context: WKWebExtensionContext) -> Int {
        guard let tab, let manager else { return 0 }
        return manager.visibleTabs.firstIndex(where: { $0.id == tab.id }) ?? 0
    }

    func parentTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        nil
    }

    func setParentTab(_ parentTab: (any WKWebExtensionTab)?,
                      for context: WKWebExtensionContext,
                      completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    func webView(for context: WKWebExtensionContext) -> WKWebView? {
        tab?.webView
    }

    func title(for context: WKWebExtensionContext) -> String? {
        tab?.title
    }

    func isPinned(for context: WKWebExtensionContext) -> Bool {
        tab?.pinned ?? false
    }

    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any Error)?) -> Void) {
        tab?.pinned = pinned
        completionHandler(nil)
    }

    func isReaderModeAvailable(for context: WKWebExtensionContext) -> Bool {
        false
    }

    func isReaderModeActive(for context: WKWebExtensionContext) -> Bool {
        false
    }

    func setReaderModeActive(_ active: Bool, for context: WKWebExtensionContext,
                             completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(NSError(
            domain: "ArgonExtension", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "Reader mode is not exposed to extensions in Argon"]))
    }

    func isPlayingAudio(for context: WKWebExtensionContext) -> Bool {
        false
    }

    func isMuted(for context: WKWebExtensionContext) -> Bool {
        false
    }

    func setMuted(_ muted: Bool, for context: WKWebExtensionContext,
                  completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(NSError(
            domain: "ArgonExtension", code: 2,
            userInfo: [NSLocalizedDescriptionKey: "Tab muting is not supported in Argon"]))
    }

    func size(for context: WKWebExtensionContext) -> CGSize {
        tab?.webView.bounds.size ?? UIScreen.main.bounds.size
    }

    func zoomFactor(for context: WKWebExtensionContext) -> Double {
        Double(tab?.webView.pageZoom ?? 1)
    }

    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext,
                       completionHandler: @escaping ((any Error)?) -> Void) {
        tab?.webView.pageZoom = CGFloat(zoomFactor)
        completionHandler(nil)
    }

    func url(for context: WKWebExtensionContext) -> URL? {
        tab?.webView.url
    }

    func pendingURL(for context: WKWebExtensionContext) -> URL? {
        nil
    }

    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool {
        !(tab?.isLoading ?? false)
    }

    func detectWebpageLocale(for context: WKWebExtensionContext,
                             completionHandler: @escaping (Locale?, (any Error)?) -> Void) {
        completionHandler(Locale.current, nil)
    }

    func loadURL(_ url: URL, for context: WKWebExtensionContext,
                 completionHandler: @escaping ((any Error)?) -> Void) {
        tab?.load(url)
        completionHandler(nil)
    }

    func reload(fromOrigin: Bool, for context: WKWebExtensionContext,
                completionHandler: @escaping ((any Error)?) -> Void) {
        tab?.reload()
        completionHandler(nil)
    }

    func goBack(for context: WKWebExtensionContext,
                completionHandler: @escaping ((any Error)?) -> Void) {
        tab?.goBack()
        completionHandler(nil)
    }

    func goForward(for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any Error)?) -> Void) {
        tab?.goForward()
        completionHandler(nil)
    }

    func activate(for context: WKWebExtensionContext,
                  completionHandler: @escaping ((any Error)?) -> Void) {
        if let tab, let store = manager?.store {
            store.selectTab(tab)
        }
        completionHandler(nil)
    }

    func isSelected(for context: WKWebExtensionContext) -> Bool {
        guard let tab, let store = manager?.store else { return false }
        return store.selectedID == tab.id
    }

    func setSelected(_ selected: Bool, for context: WKWebExtensionContext,
                     completionHandler: @escaping ((any Error)?) -> Void) {
        if selected, let tab, let store = manager?.store {
            store.selectTab(tab)
        }
        completionHandler(nil)
    }

    func duplicate(using configuration: WKWebExtension.TabConfiguration,
                   for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let tab, let store = manager?.store, let manager else {
            completionHandler(nil, NSError(
                domain: "ArgonExtension", code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Tab is no longer available"]))
            return
        }
        let copy = store.newTab(isPrivate: false, url: tab.currentURL,
                                zoom: false, select: configuration.shouldBeActive)
        copy.groupID = tab.groupID
        completionHandler(manager.adapter(for: copy), nil)
    }

    func close(for context: WKWebExtensionContext,
               completionHandler: @escaping ((any Error)?) -> Void) {
        if let tab, let store = manager?.store {
            store.closeTab(tab, recordClosed: false)
        }
        completionHandler(nil)
    }

    func takeSnapshot(using configuration: WKSnapshotConfiguration,
                      for context: WKWebExtensionContext,
                      completionHandler: @escaping (UIImage?, (any Error)?) -> Void) {
        guard let webView = tab?.webView else {
            completionHandler(nil, NSError(
                domain: "ArgonExtension", code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Tab is no longer available"]))
            return
        }
        webView.takeSnapshot(with: configuration) { image, error in
            completionHandler(image, error)
        }
    }

    func shouldGrantPermissionsOnUserGesture(
        for context: WKWebExtensionContext) -> Bool {
        true
    }

    func shouldBypassPermissions(for context: WKWebExtensionContext) -> Bool {
        false
    }
}

final class ExtensionWindowAdapter: NSObject, WKWebExtensionWindow {
    weak var manager: ExtensionManager?

    init(manager: ExtensionManager) {
        self.manager = manager
        super.init()
    }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] {
        guard let manager else { return [] }
        return manager.visibleTabs.map { manager.adapter(for: $0) }
    }

    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? {
        guard let manager, let store = manager.store,
              !store.selectedTab.isPrivate else { return nil }
        return manager.adapter(for: store.selectedTab)
    }

    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType {
        .normal
    }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        .normal
    }

    func setWindowState(_ windowState: WKWebExtension.WindowState,
                        for context: WKWebExtensionContext,
                        completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    func isPrivate(for context: WKWebExtensionContext) -> Bool {
        false
    }

    func frame(for context: WKWebExtensionContext) -> CGRect {
        UIScreen.main.bounds
    }

    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext,
                  completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    func focus(for context: WKWebExtensionContext,
               completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(nil)
    }

    func close(for context: WKWebExtensionContext,
               completionHandler: @escaping ((any Error)?) -> Void) {
        completionHandler(NSError(
            domain: "ArgonExtension", code: 5,
            userInfo: [NSLocalizedDescriptionKey: "Closing the Argon window from an extension is not supported"]))
    }
}

// MARK: - WKWebExtensionControllerDelegate

extension ExtensionManager: WKWebExtensionControllerDelegate {
    func webExtensionController(
        _ controller: WKWebExtensionController,
        openWindowsFor extensionContext: WKWebExtensionContext
    ) -> [any WKWebExtensionWindow] {
        [windowAdapter]
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        focusedWindowFor extensionContext: WKWebExtensionContext
    ) -> (any WKWebExtensionWindow)? {
        windowAdapter
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewTabUsing configuration: WKWebExtension.TabConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void
    ) {
        guard let store else {
            completionHandler(nil, NSError(
                domain: "ArgonExtension", code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Browser is not ready"]))
            return
        }
        let tab = store.newTab(isPrivate: false, url: configuration.url,
                               zoom: false, select: configuration.shouldBeActive)
        tab.pinned = configuration.shouldBePinned
        createdTabIDs[extensionContext.uniqueIdentifier, default: []].insert(tab.id)
        log("擴充功能建立分頁：\(configuration.url?.absoluteString ?? "起始頁")")
        completionHandler(adapter(for: tab), nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void
    ) {
        if configuration.shouldBePrivate {
            completionHandler(nil, NSError(
                domain: "ArgonExtension", code: 7,
                userInfo: [NSLocalizedDescriptionKey: "Private windows are not exposed to extensions in Argon"]))
            log("拒絕擴充功能開啟私密視窗")
            return
        }
        // iPhone 單視窗：新視窗要求對映為新分頁
        if let store {
            let urls = configuration.tabURLs.isEmpty ? [nil] : configuration.tabURLs.map { Optional($0) }
            for url in urls {
                let tab = store.newTab(isPrivate: false, url: url,
                                       zoom: false,
                                       select: configuration.shouldBeFocused)
                createdTabIDs[extensionContext.uniqueIdentifier, default: []]
                    .insert(tab.id)
            }
        }
        completionHandler(windowAdapter, nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        openOptionsPageFor extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        openOptions(extensionID: extensionContext.uniqueIdentifier)
        completionHandler(nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        presentActionPopup action: WKWebExtension.Action,
        for context: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        popupActions[context.uniqueIdentifier] = action
        popupExtensionID = context.uniqueIdentifier
        completionHandler(nil)
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        didUpdate action: WKWebExtension.Action,
        forExtensionContext extensionContext: WKWebExtensionContext
    ) {
        objectWillChange.send()
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissions permissions: Set<WKWebExtension.Permission>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void
    ) {
        let name = extensionName(for: extensionContext)
        let list = permissions.map { $0.rawValue }.sorted().joined(separator: ", ")
        log("「\(name)」要求權限：\(list)")
        enqueuePrompt(ExtensionPermissionPrompt(
            title: "「\(name)」要求權限",
            detail: list) { granted in
                completionHandler(granted ? permissions : [], nil)
            })
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionToAccess urls: Set<URL>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<URL>, Date?) -> Void
    ) {
        let name = extensionName(for: extensionContext)
        let list = urls.map { $0.absoluteString }.sorted().joined(separator: "\n")
        log("「\(name)」要求存取網站：\(list)")
        enqueuePrompt(ExtensionPermissionPrompt(
            title: "「\(name)」要求存取網站",
            detail: list) { granted in
                completionHandler(granted ? urls : [], nil)
            })
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
        in tab: (any WKWebExtensionTab)?,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void
    ) {
        let name = extensionName(for: extensionContext)
        let list = matchPatterns.map { $0.string }.sorted().joined(separator: "\n")
        log("「\(name)」要求網站存取範圍：\(list)")
        enqueuePrompt(ExtensionPermissionPrompt(
            title: "「\(name)」要求網站存取範圍",
            detail: list) { granted in
                completionHandler(granted ? matchPatterns : [], nil)
            })
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        sendMessage message: Any,
        toApplicationWithIdentifier applicationIdentifier: String?,
        for extensionContext: WKWebExtensionContext,
        replyHandler: @escaping (Any?, (any Error)?) -> Void
    ) {
        guard applicationIdentifier == ExtensionCompat.bridgeAppID else {
            // iPhone 上沒有桌面 native messaging host，誠實回錯誤並記錄
            log("nativeMessaging 呼叫未支援的 host：\(applicationIdentifier ?? "(nil)")")
            replyHandler(nil, NSError(
                domain: "ArgonExtension", code: 10,
                userInfo: [NSLocalizedDescriptionKey:
                    "Native messaging host '\(applicationIdentifier ?? "")' is not available in Argon"]))
            return
        }
        let id = extensionContext.uniqueIdentifier
        guard let dict = message as? [String: Any] else {
            replyHandler(nil, NSError(
                domain: "ArgonExtension", code: 11,
                userInfo: [NSLocalizedDescriptionKey: "Malformed bridge message"]))
            return
        }
        Task { @MainActor in
            do {
                let reply = try await self.handleBridge(extensionID: id, message: dict)
                replyHandler(reply, nil)
            } catch let error as BridgeError {
                replyHandler(["__argonError": error.message], nil)
            } catch {
                replyHandler(["__argonError": error.localizedDescription], nil)
            }
        }
    }

    func webExtensionController(
        _ controller: WKWebExtensionController,
        connectUsing port: WKWebExtension.MessagePort,
        for extensionContext: WKWebExtensionContext,
        completionHandler: @escaping ((any Error)?) -> Void
    ) {
        guard port.applicationIdentifier == ExtensionCompat.bridgeAppID else {
            log("nativeMessaging port 連向未支援的 host：\(port.applicationIdentifier ?? "(nil)")")
            completionHandler(NSError(
                domain: "ArgonExtension", code: 12,
                userInfo: [NSLocalizedDescriptionKey:
                    "Native messaging host is not available in Argon"]))
            return
        }
        let id = extensionContext.uniqueIdentifier
        eventPorts[id, default: []].append(port)
        port.messageHandler = { [weak self] message, _ in
            guard let self, let dict = message as? [String: Any],
                  let kind = dict["kind"] as? String, kind != "port.hello"
            else { return }
            Task { @MainActor in
                _ = try? await self.handleBridge(extensionID: id, message: dict)
            }
        }
        port.disconnectHandler = { [weak self] _ in
            self?.eventPorts[id]?.removeAll(where: { $0 === port })
        }
        completionHandler(nil)
    }

    func extensionName(for context: WKWebExtensionContext) -> String {
        if let record = record(for: context.uniqueIdentifier) {
            return record.name
        }
        return context.webExtension.displayName ?? "擴充功能"
    }
}

struct BridgeError: Error {
    var message: String
}
