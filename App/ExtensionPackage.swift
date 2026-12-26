import Foundation
import Compression
import CryptoKit

// MARK: - 已安裝擴充功能 metadata（只存相對路徑與摘要，不存 manifest 全文）

struct InstalledExtension: Codable, Identifiable, Hashable {
    /// Chrome 擴充功能 ID（32 字元 a-p）；本機 zip 無簽章時由內容雜湊衍生
    var id: String
    /// Application Support/Extensions 下的相對資料夾名
    var folderName: String
    var name: String
    var version: String
    var manifestVersion: Int
    var enabled: Bool
    var installDate: Date
    var sourceDescription: String
    var requestedPermissions: [String]
    var hostPermissions: [String]
    var optionalPermissions: [String]
    /// WebKit 不支援、由 Argon 相容層接手的權限（debugger/sidePanel 等）
    var compatPermissions: [String]
    var panelPath: String?
    var popupPath: String?
    var optionsPath: String?
    var iconPath: String?
    /// 使用者授權此擴充功能以 debugger 子集操作的 Argon 分頁群組（UUID 字串）
    var debuggerGroupIDs: [String] = []
    /// patch 等級：0 一般、1 嚴格（載入失敗後自動降級重試）
    var patchLevel: Int = 0

    init(id: String, folderName: String, name: String, version: String,
         manifestVersion: Int, enabled: Bool, installDate: Date,
         sourceDescription: String, requestedPermissions: [String],
         hostPermissions: [String], optionalPermissions: [String],
         compatPermissions: [String], panelPath: String?, popupPath: String?,
         optionsPath: String?, iconPath: String?,
         debuggerGroupIDs: [String] = [], patchLevel: Int = 0) {
        self.id = id
        self.folderName = folderName
        self.name = name
        self.version = version
        self.manifestVersion = manifestVersion
        self.enabled = enabled
        self.installDate = installDate
        self.sourceDescription = sourceDescription
        self.requestedPermissions = requestedPermissions
        self.hostPermissions = hostPermissions
        self.optionalPermissions = optionalPermissions
        self.compatPermissions = compatPermissions
        self.panelPath = panelPath
        self.popupPath = popupPath
        self.optionsPath = optionsPath
        self.iconPath = iconPath
        self.debuggerGroupIDs = debuggerGroupIDs
        self.patchLevel = patchLevel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        folderName = try c.decode(String.self, forKey: .folderName)
        name = try c.decode(String.self, forKey: .name)
        version = try c.decodeIfPresent(String.self, forKey: .version) ?? ""
        manifestVersion = try c.decodeIfPresent(Int.self, forKey: .manifestVersion) ?? 3
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        installDate = try c.decodeIfPresent(Date.self, forKey: .installDate) ?? Date()
        sourceDescription = try c.decodeIfPresent(String.self, forKey: .sourceDescription) ?? ""
        requestedPermissions = try c.decodeIfPresent([String].self, forKey: .requestedPermissions) ?? []
        hostPermissions = try c.decodeIfPresent([String].self, forKey: .hostPermissions) ?? []
        optionalPermissions = try c.decodeIfPresent([String].self, forKey: .optionalPermissions) ?? []
        compatPermissions = try c.decodeIfPresent([String].self, forKey: .compatPermissions) ?? []
        panelPath = try c.decodeIfPresent(String.self, forKey: .panelPath)
        popupPath = try c.decodeIfPresent(String.self, forKey: .popupPath)
        optionsPath = try c.decodeIfPresent(String.self, forKey: .optionsPath)
        iconPath = try c.decodeIfPresent(String.self, forKey: .iconPath)
        debuggerGroupIDs = try c.decodeIfPresent([String].self, forKey: .debuggerGroupIDs) ?? []
        patchLevel = try c.decodeIfPresent(Int.self, forKey: .patchLevel) ?? 0
    }
}

enum ExtensionPackageError: LocalizedError {
    case tooLarge(String)
    case notAZip
    case unsupportedCompression(String)
    case unsafePath(String)
    case manifestMissing
    case manifestInvalid(String)
    case idMismatch(expected: String, actual: String)

    var errorDescription: String? {
        switch self {
        case .tooLarge(let what): return "套件過大：\(what)"
        case .notAZip: return "不是有效的 .zip / .crx 套件"
        case .unsupportedCompression(let name): return "不支援的壓縮方式：\(name)"
        case .unsafePath(let path): return "套件內有不安全的路徑：\(path)"
        case .manifestMissing: return "套件內找不到 manifest.json"
        case .manifestInvalid(let why): return "manifest.json 無法解析：\(why)"
        case .idMismatch(let expected, let actual):
            return "擴充功能 ID 不符（預期 \(expected)，實際 \(actual)），已拒絕安裝"
        }
    }
}

/// 解析完成、尚未落盤的套件（匯入確認畫面用）
struct PreparedExtensionPackage {
    var extensionID: String
    var name: String
    var version: String
    var manifestVersion: Int
    var requestedPermissions: [String]
    var hostPermissions: [String]
    var optionalPermissions: [String]
    var compatPermissions: [String]
    var panelPath: String?
    var popupPath: String?
    var optionsPath: String?
    var iconPath: String?
    var manifest: [String: Any]
    /// 相對路徑 -> 檔案內容（已剝除共同頂層資料夾）
    var files: [String: Data]
    var sourceDescription: String
}

enum ExtensionPackage {
    static let maxPackageBytes = 48 * 1024 * 1024
    static let maxUncompressedBytes = 96 * 1024 * 1024
    static let maxFileBytes = 32 * 1024 * 1024
    static let maxFileCount = 3000

    /// WebKit 原生支援、保留在 manifest 的權限
    static let webKitPermissions: Set<String> = [
        "activeTab", "alarms", "clipboardWrite", "contextMenus", "cookies",
        "declarativeNetRequest", "declarativeNetRequestFeedback",
        "declarativeNetRequestWithHostAccess", "menus", "nativeMessaging",
        "scripting", "storage", "tabs", "unlimitedStorage",
        "webRequest"
    ]

    /// Argon 相容層接手的權限（自 manifest 移除，polyfill 提供 API）
    static let compatPermissions: Set<String> = [
        "debugger", "sidePanel", "tabGroups", "management",
        "notifications", "offscreen", "identity", "webNavigation"
    ]

    static var extensionsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask).first!
        return base.appendingPathComponent("Extensions", isDirectory: true)
    }

    static func folderURL(for record: InstalledExtension) -> URL {
        extensionsRoot.appendingPathComponent(record.folderName, isDirectory: true)
    }

    static func patchedURL(for record: InstalledExtension) -> URL {
        folderURL(for: record).appendingPathComponent("patched", isDirectory: true)
    }

    // MARK: 解析

    static func prepare(data: Data, sourceDescription: String,
                        expectedID: String? = nil) throws -> PreparedExtensionPackage {
        guard data.count <= maxPackageBytes else {
            throw ExtensionPackageError.tooLarge("下載/匯入檔案 \(data.count / 1024 / 1024) MB，上限 \(maxPackageBytes / 1024 / 1024) MB")
        }
        var zipData = data
        var crxID: String?
        if data.count >= 4, data.prefix(4) == Data("Cr24".utf8) {
            let stripped = try stripCRX(data)
            zipData = stripped.zip
            crxID = stripped.id
        }
        var files = try unzip(zipData)
        // 單一頂層資料夾（常見於手動打包的 zip）：剝掉共同前綴
        if files["manifest.json"] == nil {
            let tops = Set(files.keys.map { $0.split(separator: "/").first.map(String.init) ?? "" })
            if tops.count == 1, let top = tops.first, !top.isEmpty,
               files["\(top)/manifest.json"] != nil {
                var stripped: [String: Data] = [:]
                for (path, content) in files where path.hasPrefix(top + "/") {
                    stripped[String(path.dropFirst(top.count + 1))] = content
                }
                files = stripped
            }
        }
        guard let manifestData = files["manifest.json"] else {
            throw ExtensionPackageError.manifestMissing
        }
        guard let manifest = (try? JSONSerialization.jsonObject(with: manifestData))
                as? [String: Any] else {
            throw ExtensionPackageError.manifestInvalid("不是 JSON 物件")
        }
        let manifestVersion = (manifest["manifest_version"] as? NSNumber)?.intValue ?? 2
        guard manifestVersion == 2 || manifestVersion == 3 else {
            throw ExtensionPackageError.manifestInvalid("manifest_version \(manifestVersion) 不支援")
        }

        let permissions = stringArray(manifest["permissions"])
        let optionalPermissions = stringArray(manifest["optional_permissions"])
        var hostPermissions = stringArray(manifest["host_permissions"])
        // MV2 把 host pattern 混在 permissions 裡
        let apiPermissions = permissions.filter { !isHostPattern($0) }
        hostPermissions += permissions.filter { isHostPattern($0) }

        let compat = (apiPermissions + optionalPermissions)
            .filter { compatPermissions.contains($0) }

        // ID：CRX 簽章 > manifest key > 內容雜湊衍生
        var extensionID = crxID
        if extensionID == nil, let key = manifest["key"] as? String,
           let der = Data(base64Encoded: key) {
            extensionID = idFromPublicKey(der)
        }
        if extensionID == nil {
            extensionID = idFromHash(of: manifestData)
        }
        guard let finalID = extensionID else {
            throw ExtensionPackageError.manifestInvalid("無法衍生擴充功能 ID")
        }
        if let expectedID, expectedID.lowercased() != finalID {
            throw ExtensionPackageError.idMismatch(expected: expectedID.lowercased(),
                                                   actual: finalID)
        }

        let name = localizedString(manifest["name"] as? String, manifest: manifest,
                                   files: files) ?? "未命名擴充功能"
        let version = (manifest["version"] as? String) ?? ""
        let panelPath = (manifest["side_panel"] as? [String: Any])?["default_path"] as? String
        let action = (manifest["action"] as? [String: Any])
            ?? (manifest["browser_action"] as? [String: Any])
            ?? (manifest["page_action"] as? [String: Any])
        let popupPath = action?["default_popup"] as? String
        let optionsPath = (manifest["options_page"] as? String)
            ?? ((manifest["options_ui"] as? [String: Any])?["page"] as? String)
        var iconPath: String?
        if let icons = manifest["icons"] as? [String: Any] {
            let sizes = icons.keys.compactMap { Int($0) }.sorted()
            if let best = sizes.last(where: { $0 <= 128 }) ?? sizes.first {
                iconPath = icons[String(best)] as? String
            }
        }
        if iconPath == nil, let actionIcon = action?["default_icon"] {
            if let s = actionIcon as? String { iconPath = s }
            if let dict = actionIcon as? [String: Any],
               let first = dict.values.compactMap({ $0 as? String }).sorted().first {
                iconPath = first
            }
        }

        return PreparedExtensionPackage(
            extensionID: finalID, name: name, version: version,
            manifestVersion: manifestVersion,
            requestedPermissions: apiPermissions,
            hostPermissions: hostPermissions,
            optionalPermissions: optionalPermissions.filter { !isHostPattern($0) },
            compatPermissions: Array(Set(compat)).sorted(),
            panelPath: panelPath, popupPath: popupPath,
            optionsPath: optionsPath, iconPath: iconPath,
            manifest: manifest, files: files,
            sourceDescription: sourceDescription)
    }

    // MARK: 落盤（寫出 patched 副本並注入相容層）

    @discardableResult
    static func install(_ prepared: PreparedExtensionPackage,
                        patchLevel: Int = 0) throws -> InstalledExtension {
        let fm = FileManager.default
        let folderName = prepared.extensionID
        let folder = extensionsRoot.appendingPathComponent(folderName, isDirectory: true)
        let patched = folder.appendingPathComponent("patched", isDirectory: true)
        try? fm.removeItem(at: folder)
        try fm.createDirectory(at: patched, withIntermediateDirectories: true)

        for (path, content) in prepared.files {
            let dest = patched.appendingPathComponent(path)
            try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            try content.write(to: dest, options: .atomic)
        }
        // 原始 manifest 留一份供診斷比對
        if let original = prepared.files["manifest.json"] {
            try? original.write(to: folder.appendingPathComponent("original-manifest.json"))
        }
        try applyPatch(manifest: prepared.manifest, patchedRoot: patched,
                       level: patchLevel)

        return InstalledExtension(
            id: prepared.extensionID, folderName: folderName,
            name: prepared.name, version: prepared.version,
            manifestVersion: prepared.manifestVersion, enabled: true,
            installDate: Date(), sourceDescription: prepared.sourceDescription,
            requestedPermissions: prepared.requestedPermissions,
            hostPermissions: prepared.hostPermissions,
            optionalPermissions: prepared.optionalPermissions,
            compatPermissions: prepared.compatPermissions,
            panelPath: prepared.panelPath, popupPath: prepared.popupPath,
            optionsPath: prepared.optionsPath, iconPath: prepared.iconPath,
            patchLevel: patchLevel)
    }

    /// 相容層版本戳記：patched 副本裡的 polyfill 是哪一版
    static func compatStamp(for record: InstalledExtension) -> Int? {
        let url = patchedURL(for: record)
            .appendingPathComponent("__argon_compat_version.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        return Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// 原始 manifest 的 background 宣告型態（診斷用）：
    /// module service worker / service worker / scripts / page
    static func backgroundDescription(for record: InstalledExtension) -> String {
        let url = folderURL(for: record)
            .appendingPathComponent("original-manifest.json")
        guard let data = try? Data(contentsOf: url),
              let manifest = (try? JSONSerialization
                .jsonObject(with: data)) as? [String: Any],
              let background = manifest["background"] as? [String: Any]
        else { return "無 background 宣告" }
        if let sw = background["service_worker"] as? String {
            let type = background["type"] as? String ?? "classic"
            return "service_worker=\(sw) type=\(type)"
        }
        if let scripts = background["scripts"] as? [String] {
            return "scripts=\(scripts.joined(separator: ","))"
        }
        if let page = background["page"] as? String {
            return "page=\(page)"
        }
        return "background=\(background.keys.sorted().joined(separator: ","))"
    }

    /// Argon 升級後相容層有新版時，載入前自動重 patch 已安裝的
    /// 擴充功能（不必使用者移除重裝）。回傳是否真的重 patch 了。
    @discardableResult
    static func refreshCompatIfNeeded(_ record: InstalledExtension) throws -> Bool {
        guard compatStamp(for: record) != ExtensionCompat.compatVersion
        else { return false }
        try repatch(record, level: record.patchLevel)
        return true
    }

    /// 只重做 patch（載入失敗降級時用，不需重新匯入）
    static func repatch(_ record: InstalledExtension, level: Int) throws {
        let folder = folderURL(for: record)
        let patched = patchedURL(for: record)
        guard let original = try? Data(contentsOf: folder.appendingPathComponent("original-manifest.json")),
              let manifest = (try? JSONSerialization.jsonObject(with: original)) as? [String: Any]
        else { throw ExtensionPackageError.manifestMissing }
        // 還原被 patch 動過的檔案：manifest 與 html 由原始套件重寫較安全，
        // 但原始檔案未保留；html 注入有冪等標記，manifest 直接以原始版重 patch。
        try applyPatch(manifest: manifest, patchedRoot: patched, level: level)
    }

    private static func applyPatch(manifest original: [String: Any],
                                   patchedRoot: URL, level: Int) throws {
        let fm = FileManager.default
        var manifest = original
        let compatFile = "__argon_compat.js"

        // 1. 相容層 polyfill 本體（附作者原始 manifest 供 getManifest facade）
        var polyfill = ExtensionCompat.polyfillJS
        if let manifestJSON = try? JSONSerialization.data(
                withJSONObject: original),
           let manifestString = String(data: manifestJSON, encoding: .utf8) {
            polyfill = "var __argonOriginalManifest = \(manifestString);\n"
                + polyfill
        }
        try Data(polyfill.utf8).write(
            to: patchedRoot.appendingPathComponent(compatFile), options: .atomic)
        try Data(ExtensionCompat.externallyConnectableJS.utf8).write(
            to: patchedRoot.appendingPathComponent("__argon_externally.js"),
            options: .atomic)

        // 2. 權限：移除 WebKit 不支援者（相容層接手或誠實缺席），
        //    確保 nativeMessaging 存在（相容層與宿主溝通的橋）。
        func filterPermissions(_ raw: Any?) -> [String] {
            var list = stringArray(raw).filter { value in
                if isHostPattern(value) { return true }
                if compatPermissions.contains(value) { return false }
                if level >= 1 { return webKitPermissions.contains(value) }
                return webKitPermissions.contains(value)
            }
            if !list.contains("nativeMessaging") { list.append("nativeMessaging") }
            return list
        }
        manifest["permissions"] = filterPermissions(manifest["permissions"])
        if manifest["optional_permissions"] != nil {
            manifest["optional_permissions"] = stringArray(manifest["optional_permissions"])
                .filter { isHostPattern($0) || webKitPermissions.contains($0) }
        }
        if manifest["optional_host_permissions"] != nil && level >= 1 {
            manifest.removeValue(forKey: "optional_host_permissions")
        }
        manifest.removeValue(forKey: "update_url")

        if level >= 1 {
            // 嚴格模式：只留 WebKit 應認識的頂層 key
            let whitelist: Set<String> = [
                "manifest_version", "name", "version", "description", "icons",
                "default_locale", "permissions", "optional_permissions",
                "host_permissions", "background", "content_scripts", "action",
                "browser_action", "page_action", "options_page", "options_ui",
                "commands", "declarative_net_request", "web_accessible_resources",
                "content_security_policy", "key", "homepage_url", "author",
                "short_name", "version_name", "minimum_chrome_version"
            ]
            manifest = manifest.filter { whitelist.contains($0.key) }
        }

        // 3. background：boot shim + polyfill 先於 background 本體
        if var background = manifest["background"] as? [String: Any] {
            if let sw = background["service_worker"] as? String {
                let isModule = (background["type"] as? String) == "module"
                let swPath = sw.hasPrefix("/") ? String(sw.dropFirst()) : sw
                let swDir = (swPath as NSString).deletingLastPathComponent
                let bootFile = "__argon_bg_boot.js"
                try Data(ExtensionCompat.backgroundBootJS(
                    directory: swDir).utf8).write(
                    to: patchedRoot.appendingPathComponent(bootFile),
                    options: .atomic)
                if isModule {
                    // module service worker 在 WebKit 下未啟動
                    // （fixture module background 無自報，21/22 PASS
                    // 唯一 FAIL）。改走 background page + module
                    // script：document 環境、chrome API 齊全，
                    // import 相對 chunk 照常解析，boot shim 合成
                    // SW lifecycle 事件。
                    let wrapperName = "__argon_sw.js"
                    let wrapper = "import './\(bootFile)';\n"
                        + "import './\(compatFile)';\n"
                        + "import './\(swPath)';\n"
                    try Data(wrapper.utf8).write(
                        to: patchedRoot.appendingPathComponent(wrapperName),
                        options: .atomic)
                    let pageName = "__argon_bg.html"
                    let page = "<!DOCTYPE html><html><head>"
                        + "<meta charset=\"utf-8\"></head><body>"
                        + "<script type=\"module\" "
                        + "src=\"/\(wrapperName)\"></script>"
                        + "</body></html>"
                    try Data(page.utf8).write(
                        to: patchedRoot.appendingPathComponent(pageName),
                        options: .atomic)
                    background.removeValue(forKey: "service_worker")
                    background.removeValue(forKey: "type")
                    background["page"] = pageName
                    background["persistent"] = false
                } else {
                    // 非 module 的 MV3 service worker 改走 WebKit 的
                    // background scripts（document/event page 環境）：
                    // service_worker wrapper 在 WebKit 下 background
                    // 始終未啟動（fixture bgReadyAt 缺失、connect 斷開，
                    // 絕對/相對 importScripts 都試過）。scripts 順序
                    // 保證 polyfill 先於 background 本體。
                    background.removeValue(forKey: "service_worker")
                    background["scripts"] = [bootFile, compatFile, swPath]
                    background["persistent"] = false
                }
                manifest["background"] = background
            } else if var scripts = background["scripts"] as? [String] {
                if !scripts.contains(compatFile) {
                    let bootFile = "__argon_bg_boot.js"
                    let firstDir = scripts.first.map {
                        ($0 as NSString).deletingLastPathComponent
                    } ?? ""
                    try? Data(ExtensionCompat.backgroundBootJS(
                        directory: firstDir).utf8).write(
                        to: patchedRoot.appendingPathComponent(bootFile),
                        options: .atomic)
                    scripts.insert(contentsOf: [bootFile, compatFile],
                                   at: 0)
                    background["scripts"] = scripts
                    manifest["background"] = background
                }
            }
        }

        // 4. content scripts 前置 polyfill（僅 isolated world；
        //    MAIN world 不動，避免污染頁面全域）
        var contentScripts = manifest["content_scripts"] as? [[String: Any]] ?? []
        for i in contentScripts.indices {
            if (contentScripts[i]["world"] as? String) == "MAIN" { continue }
            var js = stringArray(contentScripts[i]["js"])
            if !js.isEmpty && !js.contains(compatFile) {
                js.insert(compatFile, at: 0)
                contentScripts[i]["js"] = js
            }
        }
        // externally_connectable：MAIN world alias，讓登入頁的
        // chrome.runtime.sendMessage 交接能到達擴充功能
        if let externally = original["externally_connectable"] as? [String: Any],
           let matches = externally["matches"] as? [String], !matches.isEmpty {
            contentScripts.append([
                "matches": matches,
                "js": ["__argon_externally.js"],
                "run_at": "document_start",
                "world": "MAIN"
            ])
        }
        if !contentScripts.isEmpty {
            manifest["content_scripts"] = contentScripts
        }

        // 5. 所有 HTML 頁面（panel/popup/options/background page）注入 polyfill
        if let enumerator = fm.enumerator(at: patchedRoot,
                                          includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator {
                let ext = url.pathExtension.lowercased()
                guard ext == "html" || ext == "htm" else { continue }
                guard var html = try? String(contentsOf: url, encoding: .utf8),
                      !html.contains(compatFile) else { continue }
                let tag = "<script src=\"/\(compatFile)\"></script>"
                if let headRange = html.range(of: "<head[^>]*>",
                                              options: [.regularExpression, .caseInsensitive]) {
                    html.insert(contentsOf: tag, at: headRange.upperBound)
                } else if let scriptRange = html.range(of: "<script",
                                                       options: .caseInsensitive) {
                    html.insert(contentsOf: tag, at: scriptRange.lowerBound)
                } else {
                    html = tag + html
                }
                try? Data(html.utf8).write(to: url, options: .atomic)
            }
        }

        // 5.5 相容層版本戳記（載入時比對，舊了自動重 patch）
        try? Data(String(ExtensionCompat.compatVersion).utf8).write(
            to: patchedRoot.appendingPathComponent(
                "__argon_compat_version.txt"), options: .atomic)

        // 6. 寫回 patched manifest
        let data = try JSONSerialization.data(withJSONObject: manifest,
                                              options: [.prettyPrinted, .sortedKeys])
        try data.write(to: patchedRoot.appendingPathComponent("manifest.json"),
                       options: .atomic)
    }

    // MARK: CRX

    private static func stripCRX(_ data: Data) throws -> (zip: Data, id: String?) {
        // CRX2: "Cr24" + version(4) + pubkeyLen(4) + sigLen(4) + pubkey + sig + zip
        // CRX3: "Cr24" + version(4) + headerLen(4) + protobuf header + zip
        func u32(_ offset: Int) -> Int {
            let b = [UInt8](data[offset..<offset + 4])
            return Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
        }
        guard data.count >= 16 else { throw ExtensionPackageError.notAZip }
        let version = u32(4)
        if version == 2 {
            let pubLen = u32(8)
            let sigLen = u32(12)
            let start = 16 + pubLen + sigLen
            guard start < data.count else { throw ExtensionPackageError.notAZip }
            let pubKey = data.subdata(in: 16..<(16 + pubLen))
            return (data.subdata(in: start..<data.count), idFromPublicKey(pubKey))
        }
        guard version == 3 else { throw ExtensionPackageError.notAZip }
        let headerLen = u32(8)
        let start = 12 + headerLen
        guard start < data.count else { throw ExtensionPackageError.notAZip }
        let header = data.subdata(in: 12..<start)
        return (data.subdata(in: start..<data.count), crx3ID(fromHeader: header))
    }

    /// CRX3 header protobuf：field 10000 = signed_header_data，
    /// 其 field 1 = crx_id（16 bytes）；找不到時退回 field 2 的 public_key。
    private static func crx3ID(fromHeader header: Data) -> String? {
        var publicKey: Data?
        for field in protobufFields(header) {
            if field.number == 10000, let signed = field.bytes {
                for inner in protobufFields(signed) where inner.number == 1 {
                    if let crxID = inner.bytes, crxID.count == 16 {
                        return idString(fromBytes: [UInt8](crxID))
                    }
                }
            }
            if field.number == 2 || field.number == 3, let proof = field.bytes {
                for inner in protobufFields(proof) where inner.number == 1 {
                    publicKey = inner.bytes
                }
            }
        }
        if let publicKey { return idFromPublicKey(publicKey) }
        return nil
    }

    private struct ProtoField { var number: Int; var bytes: Data? }

    private static func protobufFields(_ data: Data) -> [ProtoField] {
        var fields: [ProtoField] = []
        var i = data.startIndex
        func varint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while i < data.endIndex {
                let byte = data[i]
                i += 1
                result |= UInt64(byte & 0x7f) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
                if shift > 63 { return nil }
            }
            return nil
        }
        while i < data.endIndex {
            guard let tag = varint() else { break }
            let number = Int(tag >> 3)
            let wire = Int(tag & 0x7)
            switch wire {
            case 0:
                _ = varint()
                fields.append(ProtoField(number: number, bytes: nil))
            case 2:
                guard let length = varint(), i + Int(length) <= data.endIndex else {
                    return fields
                }
                let slice = data.subdata(in: i..<(i + Int(length)))
                i += Int(length)
                fields.append(ProtoField(number: number, bytes: slice))
            case 1:
                i += 8
                fields.append(ProtoField(number: number, bytes: nil))
            case 5:
                i += 4
                fields.append(ProtoField(number: number, bytes: nil))
            default:
                return fields
            }
        }
        return fields
    }

    static func idFromPublicKey(_ der: Data) -> String {
        let digest = SHA256.hash(data: der)
        return idString(fromBytes: Array(digest.prefix(16)))
    }

    private static func idFromHash(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return idString(fromBytes: Array(digest.prefix(16)))
    }

    private static func idString(fromBytes bytes: [UInt8]) -> String {
        // 每個 nibble 對映 a-p
        var chars: [Character] = []
        for byte in bytes {
            chars.append(Character(UnicodeScalar(UInt8(97 + (byte >> 4)))))
            chars.append(Character(UnicodeScalar(UInt8(97 + (byte & 0x0f)))))
        }
        return String(chars)
    }

    static func isValidExtensionID(_ raw: String) -> Bool {
        let id = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return id.count == 32 && id.allSatisfy { ("a"..."p").contains($0) }
    }

    // MARK: ZIP（central directory 解析 + Compression raw deflate）

    static func unzip(_ data: Data) throws -> [String: Data] {
        // 找 End Of Central Directory（由尾端往前掃，comment 上限 64K）
        let bytes = [UInt8](data)
        guard bytes.count >= 22 else { throw ExtensionPackageError.notAZip }
        func u16(_ offset: Int) -> Int {
            Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
        }
        func u32(_ offset: Int) -> Int {
            Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
                | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
        }
        var eocd: Int?
        let scanStart = max(0, bytes.count - 22 - 65536)
        var i = bytes.count - 22
        while i >= scanStart {
            if u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard let eocdOffset = eocd else { throw ExtensionPackageError.notAZip }
        let entryCount = u16(eocdOffset + 10)
        var cursor = u32(eocdOffset + 16)
        guard entryCount <= maxFileCount else {
            throw ExtensionPackageError.tooLarge("檔案數 \(entryCount)，上限 \(maxFileCount)")
        }

        var files: [String: Data] = [:]
        var totalUncompressed = 0
        for _ in 0..<entryCount {
            guard cursor + 46 <= bytes.count, u32(cursor) == 0x02014b50 else {
                throw ExtensionPackageError.notAZip
            }
            let method = u16(cursor + 10)
            let compressedSize = u32(cursor + 20)
            let uncompressedSize = u32(cursor + 24)
            let nameLen = u16(cursor + 28)
            let extraLen = u16(cursor + 30)
            let commentLen = u16(cursor + 32)
            let localOffset = u32(cursor + 42)
            let nameStart = cursor + 46
            guard nameStart + nameLen <= bytes.count else {
                throw ExtensionPackageError.notAZip
            }
            let name = String(decoding: bytes[nameStart..<(nameStart + nameLen)],
                              as: UTF8.self)
            cursor = nameStart + nameLen + extraLen + commentLen

            if name.hasSuffix("/") { continue }  // 資料夾 entry
            // zip-slip 防護
            let normalized = name.replacingOccurrences(of: "\\", with: "/")
            let parts = normalized.split(separator: "/", omittingEmptySubsequences: true)
            guard !normalized.hasPrefix("/"), !parts.contains(".."),
                  !normalized.contains(":") else {
                throw ExtensionPackageError.unsafePath(name)
            }
            let cleanPath = parts.joined(separator: "/")
            guard uncompressedSize <= maxFileBytes else {
                throw ExtensionPackageError.tooLarge("\(cleanPath) 解壓後過大")
            }
            totalUncompressed += uncompressedSize
            guard totalUncompressed <= maxUncompressedBytes else {
                throw ExtensionPackageError.tooLarge("解壓總量超過上限")
            }
            // local header 找資料起點
            guard localOffset + 30 <= bytes.count, u32(localOffset) == 0x04034b50 else {
                throw ExtensionPackageError.notAZip
            }
            let localNameLen = u16(localOffset + 26)
            let localExtraLen = u16(localOffset + 28)
            let dataStart = localOffset + 30 + localNameLen + localExtraLen
            guard dataStart + compressedSize <= bytes.count else {
                throw ExtensionPackageError.notAZip
            }
            let compressed = Data(bytes[dataStart..<(dataStart + compressedSize)])
            switch method {
            case 0:
                files[cleanPath] = compressed
            case 8:
                files[cleanPath] = try inflate(compressed,
                                               expectedSize: uncompressedSize,
                                               name: cleanPath)
            default:
                throw ExtensionPackageError.unsupportedCompression("\(cleanPath) method \(method)")
            }
        }
        return files
    }

    private static func inflate(_ data: Data, expectedSize: Int,
                                name: String) throws -> Data {
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        let decoded = output.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return 0 }
                // COMPRESSION_ZLIB 在 Apple Compression 是 raw DEFLATE（RFC 1951）
                return compression_decode_buffer(dstBase, expectedSize,
                                                 srcBase, data.count, nil,
                                                 COMPRESSION_ZLIB)
            }
        }
        guard decoded == expectedSize else {
            throw ExtensionPackageError.unsupportedCompression("\(name) inflate 失敗")
        }
        return output
    }

    // MARK: 小工具

    static func stringArray(_ raw: Any?) -> [String] {
        (raw as? [Any])?.compactMap { $0 as? String } ?? []
    }

    static func isHostPattern(_ value: String) -> Bool {
        value == "<all_urls>" || value.contains("://")
    }

    private static func localizedString(_ raw: String?, manifest: [String: Any],
                                        files: [String: Data]) -> String? {
        guard let raw else { return nil }
        guard raw.hasPrefix("__MSG_"), raw.hasSuffix("__") else { return raw }
        let key = String(raw.dropFirst(6).dropLast(2))
        let locales = [manifest["default_locale"] as? String, "en", "zh_TW", "zh_CN"]
            .compactMap { $0 }
        for locale in locales {
            guard let data = files["_locales/\(locale)/messages.json"],
                  let messages = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any],
                  let entry = messages[key] as? [String: Any],
                  let message = entry["message"] as? String else { continue }
            return message
        }
        return raw
    }
}
