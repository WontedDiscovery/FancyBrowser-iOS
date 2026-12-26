import SwiftUI
import UIKit
import WebKit

/// WKWebView 子類別：把底部玻璃列高度計入網頁 safe area。
/// WebKit 由 view 的 safeAreaInsets 推導 CSS env(safe-area-inset-*)，
/// 網站自己的 fixed 底部導航欄（如 m.youtube.com）因此自動坐在
/// 我們的工具列上方，像 Safari 一樣不被蓋住。
final class FancyWebView: WKWebView {
    /// 工具列額外佔用的底部高度（不含裝置 home indicator 區）
    var additionalBottomSafeInset: CGFloat = 66 {
        didSet {
            guard abs(oldValue - additionalBottomSafeInset) > 0.5 else { return }
            setNeedsLayout()
            invalidateIntrinsicContentSize()
        }
    }

    override var safeAreaInsets: UIEdgeInsets {
        var insets = super.safeAreaInsets
        insets.bottom += additionalBottomSafeInset
        return insets
    }

    /// 頂部模糊由 ContentView 的 TopBlurView 自疊 variable blur
    /// 負責；原生 topEdgeEffect 在無系統 bar 的 WKWebView 上實機
    /// 不出現（2.0.6 實機標題與時間重疊、完全沒糊），關掉它
    /// 避免與自疊模糊疊加或被系統解析成 hard 實色帶。
    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.topEdgeEffect.isHidden = true
    }
}

/// 一個分頁 = 一個獨立 WKWebView，狀態完整保留。
/// 私密分頁使用 nonPersistent data store，不留歷史與 Cookie。
final class BrowserTab: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    let isPrivate: Bool
    let webView: WKWebView

    @Published var title: String = ""
    @Published var urlString: String = ""
    @Published var isLoading = false
    @Published var progress: Double = 0
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var desktopMode = false
    @Published var snapshot: UIImage?
    /// 尚未載入任何網頁（顯示起始頁）
    @Published var isStartPage = true
    @Published var underPageColor: UIColor?
    /// 網站自帶 fixed/sticky 底部導航欄（JS 偵測）：true 時 WebView frame
    /// 內縮保留區讓網站底部欄坐在工具列上方；false 時網頁全幅延伸到
    /// 浮動玻璃列底下（Safari 樣子），靠 contentInset 保證捲到底完整露出。
    @Published var hasSiteBottomBar = false
    @Published var groupID: UUID?
    @Published var pinned = false

    weak var store: BrowserStore?
    var onNewTabRequest: ((URL, Bool) -> Void)?
    var onToast: ((String, String) -> Void)?
    var onPageFinished: ((BrowserTab) -> Void)?
    var onScroll: ((UUID, CGFloat) -> Void)?
    var onConsoleLog: ((String) -> Void)?
    var onZapElement: ((String, CGPoint) -> Void)?
    var onDownloadFinished: ((String, String, Int64) -> Void)?
    private var lastDownloadPath: String?
    private var lastDownloadName: String?

    private var observations: [NSKeyValueObservation] = []

    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    init(isPrivate: Bool) {
        self.isPrivate = isPrivate
        let config = WKWebViewConfiguration()
        if isPrivate {
            config.websiteDataStore = .nonPersistent()
        } else {
            // 一般分頁 attach 擴充功能 controller（必須在 WKWebView
            // 建立前設定，之後補掛不會有 content script）。
            // 私密分頁不執行擴充功能。
            config.webExtensionController = ExtensionManager.shared.controller
        }
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.addUserScript(WKUserScript(
            source: Self.consoleCaptureJS,
            injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController.addUserScript(WKUserScript(
            source: Self.bottomBarDetectJS,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = FancyWebView(frame: .zero, configuration: config)
        super.init()
        webView.configuration.userContentController.add(self, name: "fancyConsole")
        webView.configuration.userContentController.add(self, name: "fancyZap")
        webView.configuration.userContentController.add(self, name: "fancyBottomBar")

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        // 頂部真模糊：TopBlurView 自疊 variable blur，原生
        // topEdgeEffect 關閉（見 FancyWebView.layoutSubviews）
        webView.scrollView.topEdgeEffect.isHidden = true
        if isPrivate {
            webView.isOpaque = false
            webView.backgroundColor = .clear
            webView.scrollView.backgroundColor = .clear
        }

        observeState()
    }

    var currentURL: URL? {
        guard !isStartPage, let url = URL(string: urlString),
              url.scheme == "http" || url.scheme == "https" else { return nil }
        return url
    }

    var displayTitle: String {
        if isStartPage { return isPrivate ? "私密起始頁" : "起始頁" }
        if !title.isEmpty { return title }
        return URLTools.displayDomain(for: urlString)
    }

    var displayDomain: String {
        if isStartPage { return isPrivate ? "私密瀏覽" : "搜尋或輸入網址" }
        return URLTools.displayDomain(for: urlString)
    }

    // MARK: 操作

    func load(_ url: URL) {
        isStartPage = false
        urlString = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }
    func reload() {
        if isStartPage { return }
        webView.reload()
    }
    func stopLoading() { webView.stopLoading() }

    func toggleDesktopMode() {
        desktopMode.toggle()
        webView.customUserAgent = desktopMode ? Self.desktopUserAgent : nil
        if !isStartPage {
            webView.reload()
        }
        onToast?(desktopMode ? "已切換桌面版網站" : "已切換行動版網站", "desktopcomputer")
    }

    func presentFind() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    static let consoleCaptureJS = """
    (function(){ if (window.__fancyConsole) return; window.__fancyConsole = true;
      ['log','warn','error','info'].forEach(function(level){
        var orig = console[level];
        console[level] = function(){
          try {
            var parts = Array.prototype.map.call(arguments, function(a){
              try { return typeof a === 'object' ? JSON.stringify(a) : String(a); }
              catch(e) { return String(a); }
            });
            window.webkit.messageHandlers.fancyConsole.postMessage(level + ': ' + parts.join(' '));
          } catch(e) {}
          orig.apply(console, arguments);
        };
      });
      window.addEventListener('error', function(e){
        try { window.webkit.messageHandlers.fancyConsole.postMessage('error: ' + e.message); } catch(_){}
      });
    })();
    """

    /// 偵測網站自帶底部導航欄：在 viewport 底部取樣 5 個點，
    /// 往上找祖先元素，條件收緊避免 cookie 橫幅/浮動按鈕誤觸發：
    /// fixed/sticky、貼齊底部、全寬 ≥90%、高 36–120、
    /// ≥3 個互動元素且橫向分布 >55% 寬（導航項目是分散的，
    /// cookie 按鈕通常擠在一側）。連續 2 次命中才回報 true、
    /// 3 次未命中才回報 false，避免切換抖動。
    /// 保留區模式下 frame 內縮、innerHeight 變小，底部欄仍貼齊
    /// 新的 viewport 底，偵測結果穩定不震盪。
    static let bottomBarDetectJS = """
    (function(){ if (window.__fancyBottomBar) {
        // 已注入過：SPA 導航/載入完成時宿主重觸發一次偵測
        if (window.__fancyBottomBarDetect) window.__fancyBottomBarDetect();
        return;
      }
      window.__fancyBottomBar = true;
      var lastSent = null, hits = 0, misses = 0;
      function isBottomNav(el, W, H){
        if (el === document.body || el === document.documentElement) return false;
        var r = el.getBoundingClientRect();
        if (r.width < W * 0.9 || r.height < 36 || r.height > 120) return false;
        // contentInset.top = 狀態列高+8（WebView 延伸到狀態列底下做真模糊），
        // fixed 底緣落在 innerHeight+contentInset.top（約 +55~67），
        // 容許到 +96；同時要求頂緣貼近 innerHeight 下緣（r.top-H<16），
        // 避免把藏在畫面下方待滑入的抽屜誤判成底部導航。
        if (r.bottom - H < -6 || r.bottom - H > 96 || r.top - H > 16 || r.left > 10) return false;
        var cs = getComputedStyle(el);
        if (cs.position !== 'fixed' && cs.position !== 'sticky') return false;
        if (cs.display === 'none' || cs.visibility === 'hidden' ||
            parseFloat(cs.opacity) < 0.1) return false;
        var items = el.querySelectorAll('a,button,[role="button"],[role="tab"]');
        if (items.length < 3) return false;
        var minX = 1e9, maxX = -1e9, count = 0;
        for (var j = 0; j < items.length; j++) {
          var ir = items[j].getBoundingClientRect();
          if (ir.width < 8 || ir.height < 8) continue;
          if (ir.bottom < r.top - 4 || ir.top > r.bottom + 4) continue;
          count++;
          var cx = ir.left + ir.width / 2;
          if (cx < minX) minX = cx;
          if (cx > maxX) maxX = cx;
        }
        return count >= 3 && (maxX - minX) > W * 0.55;
      }
      function detect(){
        var W = window.innerWidth, H = window.innerHeight, found = false;
        var fractions = [0.08, 0.25, 0.5, 0.75, 0.92];
        // contentInset.top 變大後 fixed 底部欄的 rect 落在 innerHeight
        // 之下（底緣約 H+55~67、頂緣約 H-1），取樣點要涵蓋 H 以下
        // 的區間才打得到它；超出 visual viewport 的點回傳空陣列無害。
        var ys = [H - 8, H + 16, H + 40, H + 64];
        for (var i = 0; i < fractions.length && !found; i++) {
          for (var y = 0; y < ys.length && !found; y++) {
            var stack = document.elementsFromPoint(W * fractions[i], ys[y]) || [];
            for (var k = 0; k < stack.length; k++) {
              var node = stack[k];
              while (node && node.nodeType === 1) {
                if (isBottomNav(node, W, H)) { found = true; break; }
                node = node.parentElement;
              }
              if (found) break;
            }
          }
        }
        // elementsFromPoint 取樣在 contentInset.top 變大後可能打不到
        // fixed 底部欄（rect 落在 innerHeight 之下，run #26 fixedtest
        // 證實偵測失效、紅色導航沉到螢幕底），所以再掃候選元素：
        // 先常見導航容器，再全文件掃描（rect 快速淘汰，數量有上限）。
        if (!found) {
          var cand = document.querySelectorAll(
            'nav,footer,[role="navigation"],[role="tablist"],' +
            'ytm-pivot-bar-renderer,[class*="bottom"],[class*="tabbar"],' +
            '[class*="pivot"],[class*="nav"]');
          for (var c = 0; c < cand.length && !found; c++) {
            if (isBottomNav(cand[c], W, H)) found = true;
          }
        }
        if (!found && document.body) {
          var all = document.body.getElementsByTagName('*');
          if (all.length <= 3500) {
            for (var a = 0; a < all.length && !found; a++) {
              if (isBottomNav(all[a], W, H)) found = true;
            }
          }
        }
        if (found) { hits++; misses = 0; } else { misses++; hits = 0; }
        var state = hits >= 2 ? true : (misses >= 3 ? false : lastSent);
        if (state !== null && state !== lastSent) {
          lastSent = state;
          try {
            window.webkit.messageHandlers.fancyBottomBar.postMessage({present: state});
          } catch(e) {}
        }
      }
      var timer = null;
      function schedule(){
        if (timer) return;
        timer = setTimeout(function(){ timer = null; detect(); }, 600);
      }
      window.__fancyBottomBarDetect = detect;
      detect();
      var n = 0;
      var iv = setInterval(function(){ detect(); if (++n > 40) clearInterval(iv); }, 700);
      try {
        new MutationObserver(schedule).observe(document.documentElement,
          {childList: true, subtree: true});
      } catch(e) {}
      window.addEventListener('resize', schedule);
      window.addEventListener('scroll', schedule, {passive: true});
    })();
    """

    /// Zap 選取模式：注入點選攔截，高亮元素並回傳 selector 與座標
    func setZapMode(_ enabled: Bool) {
        if enabled {
            let js = """
            (function(){ if (window.__fancyZap) return; window.__fancyZap = true;
              var last = null;
              function selectorFor(el){
                if (el.id) return '#' + CSS.escape(el.id);
                var parts = [];
                var node = el;
                while (node && node.nodeType === 1 && parts.length < 5) {
                  var part = node.tagName.toLowerCase();
                  if (node.className && typeof node.className === 'string') {
                    var cls = node.className.trim().split(/\\s+/).filter(Boolean).slice(0,2);
                    if (cls.length) part += '.' + cls.map(function(c){ return CSS.escape(c); }).join('.');
                  }
                  var parent = node.parentElement;
                  if (parent) {
                    var siblings = Array.prototype.filter.call(parent.children, function(c){ return c.tagName === node.tagName; });
                    if (siblings.length > 1) part += ':nth-of-type(' + (siblings.indexOf(node) + 1) + ')';
                  }
                  parts.unshift(part);
                  node = node.parentElement;
                }
                return parts.join(' > ');
              }
              document.addEventListener('touchstart', function(e){
                var el = e.target;
                if (last) last.style.outline = '';
                last = el;
                el.style.outline = '3px solid #a855f7';
              }, true);
              document.addEventListener('click', function(e){
                if (!window.__fancyZap) return;
                e.preventDefault(); e.stopPropagation();
                var el = e.target;
                window.webkit.messageHandlers.fancyZap.postMessage({
                  selector: selectorFor(el), x: e.clientX, y: e.clientY
                });
                if (last) last.style.outline = '';
              }, true);
            })();
            """
            webView.evaluateJavaScript(js, completionHandler: nil)
        } else {
            webView.evaluateJavaScript("window.__fancyZap = false;", completionHandler: nil)
        }
    }

    /// 抓最新快照並回呼（進總覽飛行前用，確保捲動位置與活頁面一致）
    func captureSnapshot(completion: @escaping (UIImage?) -> Void) {
        guard !isStartPage, webView.bounds.width > 10 else {
            completion(snapshot)
            return
        }
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.afterScreenUpdates = false
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            DispatchQueue.main.async {
                if let image {
                    self?.snapshot = image
                    self?.lastSnapshotAt = Date()
                }
                completion(image ?? self?.snapshot)
            }
        }
    }

    private var snapshotInFlight = false
    private var lastSnapshotAt: Date = .distantPast

    /// 快照有快取（snapshot 屬性）且節流：擷取中不重複、1.2 秒內不重擷，
    /// 避免進總覽/切分頁時對每個分頁狂擷取。
    func refreshSnapshot(force: Bool = false) {
        guard !isStartPage, webView.bounds.width > 10 else { return }
        guard !snapshotInFlight else { return }
        if !force, snapshot != nil, Date().timeIntervalSince(lastSnapshotAt) < 1.2 { return }
        snapshotInFlight = true
        lastSnapshotAt = Date()
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        config.afterScreenUpdates = false
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            DispatchQueue.main.async {
                self?.snapshotInFlight = false
                if let image { self?.snapshot = image }
            }
        }
    }

    // MARK: KVO 狀態同步

    private func observeState() {
        observations.append(webView.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.underPageColor = webView.underPageBackgroundColor }
        })
        observations.append(webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.progress = webView.estimatedProgress }
        })
        observations.append(webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isLoading = webView.isLoading
                if !webView.isLoading {
                    // 完成時進度收束後歸零
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                        if self?.isLoading == false { self?.progress = 0 }
                    }
                }
            }
        })
        observations.append(webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.title = webView.title ?? "" }
        })
        observations.append(webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async {
                guard let self, let url = webView.url else { return }
                if url.scheme == "http" || url.scheme == "https" {
                    self.urlString = url.absoluteString
                    self.isStartPage = false
                }
            }
        })
        observations.append(webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.canGoBack = webView.canGoBack }
        })
        observations.append(webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
            DispatchQueue.main.async { self?.canGoForward = webView.canGoForward }
        })
        observations.append(webView.scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            guard let self else { return }
            let offset = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            self.onScroll?(self.id, offset)
        })
    }
}

// MARK: - WKNavigationDelegate / WKUIDelegate / WKDownloadDelegate

extension BrowserTab: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        // HTTPS 優先升級
        if let url = navigationAction.request.url, url.scheme == "http",
           let host = url.host(), host != "localhost",
           store?.settings.httpsUpgrade == true,
           navigationAction.targetFrame != nil {
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.scheme = "https"
            if let upgraded = components?.url {
                decisionHandler(.cancel)
                webView.load(URLRequest(url: upgraded))
                return
            }
        }
        // target=_blank 等新視窗連結：開新分頁；JS 彈窗可阻擋
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" {
            decisionHandler(.cancel)
            let isUserTap = navigationAction.navigationType == .linkActivated
            if !isUserTap, store?.settings.popupBlocking == true {
                onToast?("已阻擋彈出視窗", "hand.raised.fill")
                return
            }
            onNewTabRequest?(url, isPrivate)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView,
                 decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if !navigationResponse.canShowMIMEType {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
        onToast?("開始下載…", "arrow.down.circle")
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
        onToast?("開始下載…", "arrow.down.circle")
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        // 新文件預設全幅（Safari 樣子），偵測到網站底部欄再切保留區；
        // SPA 同文件導航不觸發此處，底部欄狀態保持。
        DispatchQueue.main.async { [weak self] in
            self?.hasSiteBottomBar = false
        }
        ExtensionManager.shared.pushWebNavigation(
            event: "onBeforeNavigate", tab: self, url: webView.url)
        ExtensionManager.shared.pushWebNavigation(
            event: "onCommitted", tab: self, url: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // 載入完成後再觸發一次底部欄偵測（SPA/延遲渲染的網站
        // 底部導航可能在 documentEnd 之後才出現）
        webView.evaluateJavaScript(Self.bottomBarDetectJS,
                                   completionHandler: nil)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.title = webView.title ?? self.title
            if let url = webView.url, url.scheme == "http" || url.scheme == "https" {
                self.urlString = url.absoluteString
                self.isStartPage = false
            }
            self.onPageFinished?(self)
        }
        ExtensionManager.shared.pushWebNavigation(
            event: "onDOMContentLoaded", tab: self, url: webView.url)
        ExtensionManager.shared.pushWebNavigation(
            event: "onCompleted", tab: self, url: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // 取消載入（-999）與下載轉交不是錯誤，不提示
        guard nsError.code != NSURLErrorCancelled else { return }
        ExtensionManager.shared.pushWebNavigation(
            event: "onErrorOccurred", tab: self, url: webView.url,
            error: error.localizedDescription)
        onToast?("載入失敗：\(error.localizedDescription)", "wifi.exclamationmark")
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" {
            ExtensionManager.shared.pushCreatedNavigationTarget(
                sourceTab: self, url: url)
            onNewTabRequest?(url, isPrivate)
        }
        return nil
    }

    // MARK: 下載存到「文件/Downloads」，可在檔案 App 看到

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        let folder = documents.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var destination = folder.appendingPathComponent(suggestedFilename)
        var counter = 1
        while FileManager.default.fileExists(atPath: destination.path) {
            let base = (suggestedFilename as NSString).deletingPathExtension
            let ext = (suggestedFilename as NSString).pathExtension
            let name = ext.isEmpty ? "\(base) (\(counter))" : "\(base) (\(counter)).\(ext)"
            destination = folder.appendingPathComponent(name)
            counter += 1
        }
        lastDownloadPath = destination.path
        lastDownloadName = suggestedFilename
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        onToast?("下載完成，已存到「文件/Downloads」", "checkmark.circle.fill")
        Haptics.success()
        if let path = lastDownloadPath, let name = lastDownloadName {
            let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)??.int64Value ?? 0
            onDownloadFinished?(name, path, size)
        }
        lastDownloadPath = nil
        lastDownloadName = nil
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        onToast?("下載失敗：\(error.localizedDescription)", "exclamationmark.circle")
    }
}

// MARK: - SwiftUI 包裝

struct WebTabView: UIViewRepresentable {
    let tab: BrowserTab
    /// 狀態列/動態島高度：網頁內容起始位置避開，捲動時由頂部遮罩處理
    var topInset: CGFloat = 0
    /// 底部玻璃列額外高度：計入網頁 safe area，網站底部欄不被蓋住
    var bottomAdditionalInset: CGFloat = 66

    func makeUIView(context: Context) -> WKWebView {
        tab.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        applyInsets(to: tab.webView)
        return tab.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        applyInsets(to: uiView)
    }

    private func applyInsets(to webView: WKWebView) {
        // 全幅模式（一般網站）：frame 延伸到工具列底下，contentInset.bottom
        // = 工具列總高，內容捲到底時最後一行完整停在工具列/迷你膠囊上方，
        // 不被永久壓住；捲動中內容從半透明玻璃底下透出（Safari 樣子）。
        // 保留區模式（網站自帶底部欄）：frame 已內縮，傳入 0。
        (webView as? FancyWebView)?.additionalBottomSafeInset = 0
        if abs(webView.scrollView.contentInset.bottom - bottomAdditionalInset) > 0.5 {
            webView.scrollView.contentInset.bottom = bottomAdditionalInset
            webView.scrollView.verticalScrollIndicatorInsets.bottom = bottomAdditionalInset
        }
        applyTopInset(to: webView)
    }

    private func applyTopInset(to webView: WKWebView) {
        let scrollView = webView.scrollView
        let oldTop = scrollView.contentInset.top
        guard abs(oldTop - topInset) > 0.5 else { return }
        let wasAtTop = scrollView.contentOffset.y <= -oldTop + 1
        scrollView.contentInset.top = topInset
        scrollView.verticalScrollIndicatorInsets.top = topInset
        if wasAtTop {
            scrollView.contentOffset.y = -topInset
        }
    }
}


// MARK: - JS 訊息（console 攔截 / Zap 選取）

extension BrowserTab: WKScriptMessageHandler {
    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage) {
        switch message.name {
        case "fancyConsole":
            if let line = message.body as? String {
                onConsoleLog?(line)
            }
        case "fancyBottomBar":
            if let dict = message.body as? [String: Any],
               let present = dict["present"] as? Bool {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.hasSiteBottomBar != present else { return }
                    self.hasSiteBottomBar = present
                }
            }
        case "fancyZap":
            if let dict = message.body as? [String: Any],
               let selector = dict["selector"] as? String {
                let x = (dict["x"] as? NSNumber)?.doubleValue ?? 200
                let y = (dict["y"] as? NSNumber)?.doubleValue ?? 400
                onZapElement?(selector, CGPoint(x: x, y: y))
            }
        default:
            break
        }
    }
}
