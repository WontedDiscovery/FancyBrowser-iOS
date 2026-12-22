import SwiftUI
import WebKit

/// BrowserStore 進階功能：群組/釘選/最近關閉、閱讀列表/下載/Userscript/Zap、
/// 設定套用、匯出、清除網站資料。
extension BrowserStore {

    // MARK: 分頁群組 / 釘選 / 最近關閉

    @discardableResult
    func addGroup(name: String) -> TabGroup {
        let group = TabGroup(name: name, colorIndex: groups.count % 6)
        groups.append(group)
        savePersisted()
        return group
    }

    func removeGroup(_ group: TabGroup) {
        for tab in tabs where tab.groupID == group.id { tab.groupID = nil }
        groups.removeAll(where: { $0.id == group.id })
        savePersisted()
    }

    func moveTab(_ tab: BrowserTab, toGroup groupID: UUID?) {
        tab.groupID = groupID
        Haptics.select()
    }

    func togglePin(_ tab: BrowserTab) {
        tab.pinned.toggle()
        Haptics.select()
    }

    func closeOtherTabs(keeping tab: BrowserTab) {
        for other in tabs where other.id != tab.id && !other.pinned {
            closeTab(other)
        }
        selectedID = tab.id
    }

    func closeAllTabs() {
        for tab in tabs where !tab.pinned {
            closeTab(tab)
        }
    }

    func restoreLastClosed() {
        guard let closed = recentlyClosed.first else { return }
        restoreClosed(closed)
    }

    func restoreClosed(_ closed: ClosedTab) {
        recentlyClosed.removeAll(where: { $0.id == closed.id })
        savePersisted()
        withAnimation(Anim.morph) {
            _ = newTab(isPrivate: closed.isPrivate, url: URL(string: closed.url), zoom: true)
        }
    }

    var mostVisited: [(title: String, url: String, count: Int)] {
        var seen = Set<String>()
        var result: [(String, String, Int)] = []
        for entry in history {
            guard let host = URL(string: entry.url)?.host(), !seen.contains(host) else { continue }
            seen.insert(host)
            result.append((entry.title, entry.url, visitCounts[host] ?? 1))
        }
        return Array(result.sorted { $0.2 > $1.2 }.prefix(8))
    }

    // MARK: 閱讀列表 / 下載 / Userscript / Zap / 單站設定

    func addToReadingList(title: String, url: String, text: String) {
        readingList.removeAll(where: { $0.url == url })
        readingList.insert(
            ReadingItem(id: UUID(), title: title, url: url, text: text, date: Date(), isRead: false),
            at: 0)
        savePersisted()
        showToast("已加入閱讀列表", icon: "book.fill")
        Haptics.success()
    }

    func markReadingItemRead(_ item: ReadingItem) {
        if let index = readingList.firstIndex(where: { $0.id == item.id }) {
            readingList[index].isRead = true
            savePersisted()
        }
    }

    func removeReadingItem(_ item: ReadingItem) {
        readingList.removeAll(where: { $0.id == item.id })
        savePersisted()
    }

    func removeDownload(_ record: DownloadRecord) {
        try? FileManager.default.removeItem(atPath: record.path)
        downloads.removeAll(where: { $0.id == record.id })
        savePersisted()
    }

    func saveUserscripts() {
        savePersisted()
        applySettingsToAllTabs()
    }

    func removeZapRule(_ rule: ZapRule) {
        zapRules.removeAll(where: { $0.id == rule.id })
        savePersisted()
        applySettingsToAllTabs()
        selectedTab.reload()
    }

    func clearZapRules() {
        zapRules.removeAll()
        savePersisted()
        applySettingsToAllTabs()
        selectedTab.reload()
    }

    func clearConsoleLogs() {
        consoleLogs.removeAll()
    }

    func saveSiteSettings() {
        savePersisted()
    }

    func siteSettingsFor(host: String) -> SiteSettings {
        siteSettings[host] ?? SiteSettings()
    }

    func handleZap(tab: BrowserTab, selector: String, point: CGPoint) {
        zapMode = false
        guard let host = tab.currentURL?.host() else { return }
        if !zapRules.contains(where: { $0.host == host && $0.selector == selector }) {
            zapRules.append(ZapRule(id: UUID(), host: host, selector: selector, date: Date()))
            savePersisted()
        }
        triggerParticles(at: point)
        Haptics.success()
        showToast("已隱藏元素（\(host)）", icon: "eye.slash.fill")
        applySettings(to: tab)
        tab.webView.evaluateJavaScript(
            "document.querySelectorAll(\(Self.jsStringLiteral(selector))).forEach(function(el){ el.style.setProperty('display','none','important'); })",
            completionHandler: nil)
    }

    func triggerParticles(at point: CGPoint) {
        particleBurst = (point: point, serial: (particleBurst?.serial ?? 0) + 1)
    }

    // MARK: 設定套用到分頁（內容封鎖 / Userscript / Zap / 強制深色 / 縮放）

    func applySettingsToAllTabs() {
        for tab in tabs { applySettings(to: tab) }
    }

    func applySettings(to tab: BrowserTab) {
        let host = tab.currentURL?.host() ?? ""
        let site = siteSettingsFor(host: host)
        let controller = tab.webView.configuration.userContentController

        controller.removeAllContentRuleLists()
        if settings.contentBlocking, site.blockingEnabled {
            ContentBlocker.ruleList { list in
                guard let list else { return }
                DispatchQueue.main.async { controller.add(list) }
            }
        }

        controller.removeAllUserScripts()
        controller.addUserScript(WKUserScript(
            source: BrowserTab.consoleCaptureJS,
            injectionTime: .atDocumentStart, forMainFrameOnly: false))

        let hostRules = zapRules.filter { $0.host == host }
        if !hostRules.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: hostRules.map { $0.selector }),
           let json = String(data: data, encoding: .utf8) {
            let js = """
            (function(){ var sels = \(json);
              function hide(){ sels.forEach(function(s){ try {
                document.querySelectorAll(s).forEach(function(el){ el.style.setProperty('display','none','important'); });
              } catch(e){} }); }
              hide();
              new MutationObserver(hide).observe(document.documentElement, {childList:true, subtree:true});
            })();
            """
            controller.addUserScript(WKUserScript(
                source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }

        for script in userscripts where script.enabled
            && (script.matchHost.isEmpty || host == script.matchHost || host.hasSuffix("." + script.matchHost)) {
            let source = script.isCSS
                ? "(function(){ var st=document.createElement('style'); st.textContent=\(Self.jsStringLiteral(script.code)); (document.head||document.documentElement).appendChild(st); })();"
                : script.code
            controller.addUserScript(WKUserScript(
                source: source,
                injectionTime: script.runAtStart ? .atDocumentStart : .atDocumentEnd,
                forMainFrameOnly: true))
        }

        if site.forceDark {
            let css = "html { filter: invert(1) hue-rotate(180deg); background: #111; } img, video, canvas { filter: invert(1) hue-rotate(180deg); }"
            let js = "(function(){ var st=document.createElement('style'); st.textContent=\(Self.jsStringLiteral(css)); (document.head||document.documentElement).appendChild(st); })();"
            controller.addUserScript(WKUserScript(
                source: js, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }

        tab.webView.pageZoom = CGFloat(site.zoom)
        tab.webView.configuration.defaultWebpagePreferences.allowsContentJavaScript = site.jsEnabled
    }

    static func jsStringLiteral(_ string: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [string]),
              let json = String(data: data, encoding: .utf8) else { return "''" }
        return String(json.dropFirst().dropLast())
    }

    // MARK: 匯出 / 清除資料

    func exportPDF() {
        let tab = selectedTab
        tab.webView.createPDF { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let data):
                    self?.saveExport(data: data, filename: "\(tab.displayTitle).pdf")
                case .failure(let error):
                    self?.showToast("PDF 匯出失敗：\(error.localizedDescription)", icon: "exclamationmark.circle")
                }
            }
        }
    }

    func exportWebArchive() {
        let tab = selectedTab
        tab.webView.createWebArchiveData { [weak self] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let data):
                    self?.saveExport(data: data, filename: "\(tab.displayTitle).webarchive")
                case .failure(let error):
                    self?.showToast("Web Archive 匯出失敗：\(error.localizedDescription)", icon: "exclamationmark.circle")
                }
            }
        }
    }

    private func saveExport(data: Data, filename: String) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let folder = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let safeName = filename.components(separatedBy: CharacterSet(charactersIn: "/:")).joined(separator: "-")
        let destination = folder.appendingPathComponent(safeName)
        do {
            try data.write(to: destination)
            downloads.insert(
                DownloadRecord(id: UUID(), filename: safeName, path: destination.path,
                               date: Date(), size: Int64(data.count)),
                at: 0)
            savePersisted()
            showToast("已匯出到「文件/Downloads」", icon: "checkmark.circle.fill")
            Haptics.success()
        } catch {
            showToast("匯出失敗：\(error.localizedDescription)", icon: "exclamationmark.circle")
        }
    }

    func printPage() {
        let controller = UIPrintInteractionController.shared
        controller.printFormatter = selectedTab.webView.viewPrintFormatter()
        controller.present(animated: true, completionHandler: nil)
    }

    func clearAllWebsiteData() {
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast
        ) { [weak self] in
            DispatchQueue.main.async {
                self?.showToast("網站資料已清除", icon: "trash")
                self?.selectedTab.reload()
            }
        }
    }

    // MARK: 書籤匯出（JSON）

    func exportBookmarksJSON() -> URL? {
        struct ExportItem: Codable {
            var title: String
            var url: String
            var folder: String
        }
        let items = favorites.map { ExportItem(title: $0.title, url: $0.url, folder: $0.folder) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(items) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fancy-bookmarks.json")
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    // MARK: 歷史依時間範圍清除

    func clearHistory(since date: Date?) {
        if let date {
            history.removeAll(where: { $0.date >= date })
        } else {
            history.removeAll()
        }
        savePersisted()
        showToast("歷史紀錄已清除", icon: "trash")
    }
}
