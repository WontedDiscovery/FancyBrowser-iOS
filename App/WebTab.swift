import SwiftUI
import UIKit
import WebKit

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

    var onNewTabRequest: ((URL, Bool) -> Void)?
    var onToast: ((String, String) -> Void)?
    var onPageFinished: ((BrowserTab) -> Void)?
    var onScroll: ((UUID, CGFloat) -> Void)?

    private var observations: [NSKeyValueObservation] = []

    static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    init(isPrivate: Bool) {
        self.isPrivate = isPrivate
        let config = WKWebViewConfiguration()
        if isPrivate {
            config.websiteDataStore = .nonPersistent()
        }
        config.allowsInlineMediaPlayback = true
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isFindInteractionEnabled = true
        webView.scrollView.contentInsetAdjustmentBehavior = .never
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
        // target=_blank 等新視窗連結：開新分頁
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" {
            decisionHandler(.cancel)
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

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.title = webView.title ?? self.title
            if let url = webView.url, url.scheme == "http" || url.scheme == "https" {
                self.urlString = url.absoluteString
                self.isStartPage = false
            }
            self.onPageFinished?(self)
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsError = error as NSError
        // 取消載入（-999）與下載轉交不是錯誤，不提示
        guard nsError.code != NSURLErrorCancelled else { return }
        onToast?("載入失敗：\(error.localizedDescription)", "wifi.exclamationmark")
    }

    func webView(_ webView: WKWebView,
                 createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url,
           url.scheme == "http" || url.scheme == "https" {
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
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        onToast?("下載完成，已存到「文件/Downloads」", "checkmark.circle.fill")
        Haptics.success()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        onToast?("下載失敗：\(error.localizedDescription)", "exclamationmark.circle")
    }
}

// MARK: - SwiftUI 包裝

struct WebTabView: UIViewRepresentable {
    let tab: BrowserTab

    func makeUIView(context: Context) -> WKWebView {
        tab.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
