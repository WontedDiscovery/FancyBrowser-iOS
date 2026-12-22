import SwiftUI
import WebKit

// MARK: - 單站設定

struct SiteSettings: Codable, Equatable {
    var jsEnabled = true
    var blockingEnabled = true
    var forceDark = false
    var zoom: Double = 1.0
}

// MARK: - 內容封鎖（WKContentRuleList）

enum ContentBlocker {
    static let identifier = "fancy-content-blocker-v2"

    /// 常見廣告/追蹤器網域（子網域一併阻擋）
    static let blockedDomains: [String] = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "googletagmanager.com", "google-analytics.com", "adservice.google.com",
        "facebook.net", "connect.facebook.net", "analytics.twitter.com",
        "ads.twitter.com", "ads.linkedin.com", "snap.licdn.com",
        "amazon-adsystem.com", "adnxs.com", "adsrvr.org", "criteo.com",
        "criteo.net", "taboola.com", "outbrain.com", "scorecardresearch.com",
        "quantserve.com", "hotjar.com", "mouseflow.com", "fullstory.com",
        "mixpanel.com", "segment.io", "segment.com", "amplitude.com",
        "branch.io", "appsflyer.com", "adjust.com", "kochava.com",
        "onesignal.com", "pushwoosh.com", "adform.net", "rubiconproject.com",
        "pubmatic.com", "openx.net", "casalemedia.com", "smartadserver.com",
        "teads.tv", "moatads.com", "adsafeprotected.com", "bidswitch.net",
        "sharethrough.com", "triplelift.com", "indexww.com", "yieldmo.com"
    ]

    static var ruleCount: Int { blockedDomains.count + 4 }

    private static var cachedList: WKContentRuleList?
    private static var compiling = false
    private static var waiters: [(WKContentRuleList?) -> Void] = []

    static func ruleList(completion: @escaping (WKContentRuleList?) -> Void) {
        if let cachedList {
            completion(cachedList)
            return
        }
        waiters.append(completion)
        guard !compiling else { return }
        compiling = true

        var rules: [[String: Any]] = blockedDomains.map { domain in
            [
                "trigger": [
                    "url-filter": ".*",
                    "if-domain": ["*\(domain)"]
                ],
                "action": ["type": "block"]
            ]
        }
        // 通用廣告路徑模式
        for pattern in ["/ads/", "/adserver/", "/banner_ads/", ".*\\.doubleclick\\..*"] {
            rules.append([
                "trigger": ["url-filter": pattern, "resource-type": ["image", "script", "style-sheet"]],
                "action": ["type": "block"]
            ])
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rules),
              let json = String(data: data, encoding: .utf8) else {
            finish(nil)
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: identifier, encodedContentRuleList: json
        ) { list, _ in
            DispatchQueue.main.async { finish(list) }
        }
    }

    private static func finish(_ list: WKContentRuleList?) {
        cachedList = list
        compiling = false
        let pending = waiters
        waiters = []
        pending.forEach { $0(list) }
    }

    /// 偵測目前頁面實際載入的追蹤器網域（真數據：Resource Timing）
    static func detectTrackers(in webView: WKWebView, completion: @escaping ([String]) -> Void) {
        let js = """
        (function(){ try {
          var urls = performance.getEntriesByType('resource').map(function(e){ return e.name; });
          return JSON.stringify(urls.slice(0, 400));
        } catch(e) { return '[]'; } })()
        """
        webView.evaluateJavaScript(js) { result, _ in
            var found: [String] = []
            if let json = result as? String,
               let data = json.data(using: .utf8),
               let urls = try? JSONDecoder().decode([String].self, from: data) {
                for urlString in urls {
                    guard let host = URL(string: urlString)?.host() else { continue }
                    for domain in blockedDomains where host == domain || host.hasSuffix("." + domain) {
                        if !found.contains(domain) { found.append(domain) }
                    }
                }
            }
            DispatchQueue.main.async { completion(found.sorted()) }
        }
    }
}

// MARK: - 隱私報告

struct PrivacyReportSheet: View {
    @ObservedObject var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var trackers: [String] = []
    @State private var detecting = true
    @State private var appeared = false

    private var topDomains: [(String, Int)] {
        Array(store.visitCounts.sorted { $0.value > $1.value }.prefix(8))
    }

    var body: some View {
        NavigationStack {
            List {
                Section("內容封鎖") {
                    HStack {
                        Label("封鎖規則", systemImage: "shield.fill")
                        Spacer()
                        Text("\(ContentBlocker.ruleCount) 條")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Label("狀態", systemImage: "hand.raised.fill")
                        Spacer()
                        Text(store.settings.contentBlocking ? "啟用中" : "已停用")
                            .foregroundStyle(store.settings.contentBlocking ? Color.green : Color.secondary)
                    }
                    Text("規則涵蓋常見廣告與追蹤器網域（含子網域），以 WKContentRuleList 在網路層阻擋。單站可在 aA 頁面控制中個別關閉。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .staggerIn(index: 0, appeared: appeared)

                Section("目前頁面偵測到的追蹤器") {
                    if detecting {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("偵測中…").foregroundStyle(.secondary)
                        }
                    } else if store.selectedTab.isStartPage {
                        Text("目前在起始頁，沒有載入網頁。")
                            .foregroundStyle(.secondary)
                    } else if trackers.isEmpty {
                        Label("未偵測到已知追蹤器網域", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(Color.green)
                    } else {
                        ForEach(trackers, id: \.self) { domain in
                            Label(domain, systemImage: "eye.trianglebadge.exclamationmark")
                                .font(.subheadline)
                        }
                        Text(store.settings.contentBlocking
                             ? "內容封鎖啟用時，這些網域的請求會被阻擋（偵測清單來自頁面資源紀錄，含被阻擋前的嘗試）。"
                             : "內容封鎖已停用，這些追蹤器目前可以載入。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .staggerIn(index: 1, appeared: appeared)

                Section("最常造訪網域") {
                    if topDomains.isEmpty {
                        Text("尚無造訪紀錄").foregroundStyle(.secondary)
                    } else {
                        ForEach(topDomains, id: \.0) { domain, count in
                            HStack {
                                Text(domain).lineLimit(1)
                                Spacer()
                                Text("\(count) 次").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .staggerIn(index: 2, appeared: appeared)

                Section {
                    Button(role: .destructive) {
                        store.clearAllWebsiteData()
                    } label: {
                        Label("清除所有網站資料", systemImage: "trash")
                    }
                }
            }
            .navigationTitle("隱私報告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                appeared = false
                DispatchQueue.main.async { withAnimation { appeared = true } }
                ContentBlocker.detectTrackers(in: store.selectedTab.webView) { found in
                    trackers = found
                    detecting = false
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// MARK: - aA 頁面控制

struct PageControlsSheet: View {
    @ObservedObject var store: BrowserStore
    @ObservedObject var tab: BrowserTab
    @Environment(\.dismiss) private var dismiss
    @State private var stats: [String: Int] = [:]
    @State private var loadingStats = true
    @State private var appeared = false

    private var host: String {
        tab.currentURL?.host() ?? ""
    }

    private var site: SiteSettings {
        store.siteSettings[host] ?? SiteSettings()
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("頁面縮放") {
                    HStack {
                        Button {
                            setZoom(max(0.5, site.zoom - 0.1))
                        } label: {
                            Image(systemName: "textformat.size.smaller")
                        }
                        .buttonStyle(PressableStyle())
                        Slider(
                            value: Binding(
                                get: { site.zoom },
                                set: { setZoom($0) }),
                            in: 0.5...3.0, step: 0.05)
                        Button {
                            setZoom(min(3.0, site.zoom + 0.1))
                        } label: {
                            Image(systemName: "textformat.size.larger")
                        }
                        .buttonStyle(PressableStyle())
                        Text("\(Int(site.zoom * 100))%")
                            .font(.subheadline.monospacedDigit())
                            .frame(width: 52, alignment: .trailing)
                    }
                    if site.zoom != 1.0 {
                        Button("回到 100%") { setZoom(1.0) }
                    }
                }
                .staggerIn(index: 0, appeared: appeared)

                Section("外觀") {
                    Toggle("強制深色網頁", isOn: Binding(
                        get: { site.forceDark },
                        set: { updateSite { $0.forceDark = $1 }($0) }))
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            store.activeSheet = .reader
                        }
                    } label: {
                        Label("閱讀模式", systemImage: "book.fill")
                    }
                    .disabled(tab.isStartPage)
                }
                .staggerIn(index: 1, appeared: appeared)

                Section("本站設定\(host.isEmpty ? "" : "（\(host)）")") {
                    Toggle("允許 JavaScript", isOn: Binding(
                        get: { site.jsEnabled },
                        set: { updateSite { $0.jsEnabled = $1 }($0) }))
                    Toggle("內容封鎖", isOn: Binding(
                        get: { site.blockingEnabled },
                        set: { updateSite { $0.blockingEnabled = $1 }($0) }))
                    Text("變更後會重新載入頁面套用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .staggerIn(index: 2, appeared: appeared)

                Section("頁面統計") {
                    if loadingStats {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("統計中…").foregroundStyle(.secondary)
                        }
                    } else if stats.isEmpty {
                        Text(tab.isStartPage ? "起始頁沒有頁面統計。" : "無法取得統計。")
                            .foregroundStyle(.secondary)
                    } else {
                        statRow("字數", stats["words"])
                        statRow("段落", stats["paragraphs"])
                        statRow("連結", stats["links"])
                        statRow("圖片", stats["images"])
                        statRow("表單", stats["forms"])
                        statRow("標題層級", stats["headings"])
                    }
                }
                .staggerIn(index: 3, appeared: appeared)

                Section("匯出") {
                    Button {
                        dismiss()
                        store.exportPDF()
                    } label: {
                        Label("匯出 PDF", systemImage: "doc.richtext")
                    }
                    .disabled(tab.isStartPage)
                    Button {
                        dismiss()
                        store.exportWebArchive()
                    } label: {
                        Label("匯出 Web Archive", systemImage: "archivebox")
                    }
                    .disabled(tab.isStartPage)
                    Button {
                        dismiss()
                        store.printPage()
                    } label: {
                        Label("列印", systemImage: "printer")
                    }
                    .disabled(tab.isStartPage)
                }
                .staggerIn(index: 4, appeared: appeared)
            }
            .navigationTitle("頁面控制")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                appeared = false
                DispatchQueue.main.async { withAnimation { appeared = true } }
                loadStats()
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func statRow(_ title: String, _ value: Int?) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text("\(value ?? 0)").foregroundStyle(.secondary).monospacedDigit()
        }
    }

    private func setZoom(_ zoom: Double) {
        var updated = site
        updated.zoom = zoom
        if !host.isEmpty { store.siteSettings[host] = updated }
        store.saveSiteSettings()
        tab.webView.pageZoom = CGFloat(zoom)
    }

    private func updateSite(_ mutate: @escaping (inout SiteSettings, Bool) -> Void) -> (Bool) -> Void {
        { value in
            guard !host.isEmpty else { return }
            var updated = site
            mutate(&updated, value)
            store.siteSettings[host] = updated
            store.saveSiteSettings()
            store.applySettings(to: tab)
            tab.reload()
        }
    }

    private func loadStats() {
        guard !tab.isStartPage else {
            loadingStats = false
            return
        }
        let js = """
        (function(){ try {
          var text = document.body ? document.body.innerText : '';
          return JSON.stringify({
            words: text.replace(/\\s+/g,' ').trim().length,
            paragraphs: document.querySelectorAll('p').length,
            links: document.querySelectorAll('a[href]').length,
            images: document.querySelectorAll('img').length,
            forms: document.querySelectorAll('form').length,
            headings: document.querySelectorAll('h1,h2,h3,h4,h5,h6').length
          });
        } catch(e) { return '{}'; } })()
        """
        tab.webView.evaluateJavaScript(js) { result, _ in
            DispatchQueue.main.async {
                loadingStats = false
                if let json = result as? String,
                   let data = json.data(using: .utf8),
                   let decoded = try? JSONDecoder().decode([String: Int].self, from: data) {
                    stats = decoded
                }
            }
        }
    }
}
