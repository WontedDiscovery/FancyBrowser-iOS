import Foundation
import UIKit
import WebKit

/// 相容層 bridge：polyfill 經 nativeMessaging 送來的請求分派。
/// 回覆一律 JSON 可序列化；不支援的操作 throw BridgeError，
/// polyfill 轉成 Chrome 形狀的錯誤（runtime.lastError / Promise rejection）。
extension ExtensionManager {

    @MainActor
    func handleBridge(extensionID: String, message: [String: Any]) async throws -> [String: Any] {
        guard let kind = message["kind"] as? String else {
            throw BridgeError(message: "Missing bridge kind")
        }
        switch kind {
        case "ping":
            return ["ok": true, "host": "Argon"]

        case "diag.swStub":
            // navigator.serviceWorker stub 被呼叫（extension page）：
            // 只記 script 路徑摘要，不含頁面內容
            let script = (message["script"] as? String) ?? ""
            log("serviceWorker.register stub 被呼叫（\(extensionID)）：\(script.prefix(120))")
            return ["ok": true]

        case "diag.heartbeat":
            let ctx = (message["ctx"] as? String) ?? "?"
            let hasDocument = (message["hasDocument"] as? Bool) ?? false
            let sw = (message["serviceWorker"] as? String) ?? "?"
            let version = (message["compatVersion"] as? Int) ?? -1
            let text = "ctx=\(ctx) document=\(hasDocument) "
                + "serviceWorker=\(sw) compatVersion=\(version)"
            compatHeartbeats[extensionID] = text
            log("compat 心跳（\(extensionID)）：\(text)")
            return ["ok": true]

        case "diag.contextError":
            let ctx = (message["ctx"] as? String) ?? "?"
            let kind = (message["errorKind"] as? String) ?? "error"
            let text = (message["message"] as? String) ?? ""
            log("context \(kind)（\(extensionID) ctx=\(ctx)）："
                + "\(text.prefix(300))")
            return ["ok": true]

        case "diag.moduleFixture":
            moduleFixtureReport = (message["report"] as? String) ?? "ok"
            log("module fixture background 自報："
                + "\(moduleFixtureReport ?? "")")
            return ["ok": true]

        case "diag.moduleStatus":
            return ["report": moduleFixtureReport ?? ""]

        case "diag.swStubFailed":
            log("serviceWorker stub 安裝失敗（\(extensionID)）："
                + "navigator 不可寫，此 context 呼叫 register 仍會拋錯")
            return ["ok": true]

        case "diag.nativeHost":
            // connectNative 連向桌面 host：iPhone 無此 host，
            // polyfill 回形狀正確的 port 並非同步斷開，這裡只記錄
            let host = (message["host"] as? String) ?? "?"
            log("nativeMessaging 連向不可用 host（\(extensionID)）：\(host)")
            return ["ok": true]

        // MARK: sidePanel
        case "sidePanel.open":
            openPanel(extensionID: extensionID)
            return [:]
        case "sidePanel.setOptions":
            let options = message["options"] as? [String: Any] ?? [:]
            panelOptionsByExtension[extensionID] = options
            if let path = options["path"] as? String, !path.isEmpty,
               var record = record(for: extensionID), record.panelPath != path {
                record.panelPath = path
                replaceRecord(record)
                panelWebViews[extensionID] = nil
            }
            return [:]
        case "sidePanel.getOptions":
            return ["options": panelOptionsByExtension[extensionID]
                        ?? ["enabled": true]]
        case "sidePanel.setBehavior":
            panelBehaviorByExtension[extensionID] =
                message["behavior"] as? [String: Any] ?? [:]
            return [:]

        // MARK: tabGroups
        case "tabGroups.query":
            let query = message["query"] as? [String: Any] ?? [:]
            return ["groups": tabGroupObjects(query: query)]
        case "tabGroups.get":
            guard let groupID = intValue(message["groupId"]),
                  let group = tabGroupObject(intID: groupID) else {
                throw BridgeError(message: "No group with id \(message["groupId"] ?? "?")")
            }
            return ["group": group]
        case "tabGroups.update":
            guard let groupID = intValue(message["groupId"]),
                  let uuid = groupUUID(forIntID: groupID),
                  let store,
                  let index = store.groups.firstIndex(where: { $0.id == uuid })
            else {
                throw BridgeError(message: "No group with id \(message["groupId"] ?? "?")")
            }
            let properties = message["properties"] as? [String: Any] ?? [:]
            if let title = properties["title"] as? String {
                store.groups[index].name = title
            }
            if let color = properties["color"] as? String,
               let colorIndex = Self.chromeGroupColors.firstIndex(of: color) {
                store.groups[index].colorIndex = colorIndex
            }
            store.savePersisted()
            let object = tabGroupObject(intID: groupID) ?? [:]
            pushEvent(extensionID: extensionID, event: "tabGroups.onUpdated",
                      args: [object])
            logActivity("擴充功能更新分頁群組「\(store.groups[index].name)」")
            return ["group": object]

        // MARK: tabs.group / ungroup / groupMap
        case "tabs.group":
            return ["groupId": try groupTabs(extensionID: extensionID,
                                              message: message)]
        case "tabs.ungroup":
            let tabs = resolveTabs(message["tabs"])
            for tab in tabs { tab.groupID = nil }
            return [:]
        case "tabs.groupMap":
            let tabs = visibleTabs.enumerated().map { index, tab -> [String: Any] in
                [
                    "index": index,
                    "url": tab.webView.url?.absoluteString ?? "",
                    "groupId": tab.groupID.map { groupIntID(for: $0) } ?? -1
                ]
            }
            return ["tabs": tabs]

        // MARK: debugger
        case "debugger.attach":
            let tab = try resolveTargetTab(message["target"])
            try authorizeDebugger(extensionID: extensionID, tab: tab)
            debuggerAttached[extensionID, default: []].insert(tab.id)
            logActivity("擴充功能 attach 分頁「\(tab.displayTitle)」")
            return [:]
        case "debugger.detach":
            let tab = try resolveTargetTab(message["target"])
            debuggerAttached[extensionID]?.remove(tab.id)
            logActivity("擴充功能 detach 分頁「\(tab.displayTitle)」")
            return [:]
        case "debugger.getTargets":
            let attached = debuggerAttached[extensionID] ?? []
            let targets = visibleTabs.enumerated().map { index, tab -> [String: Any] in
                [
                    "id": "argon-tab-\(index)",
                    "type": "page",
                    "title": tab.displayTitle,
                    "url": tab.webView.url?.absoluteString ?? "",
                    "attached": attached.contains(tab.id),
                    "index": index
                ]
            }
            return ["targets": targets]
        case "debugger.sendCommand":
            let tab = try resolveTargetTab(message["target"])
            guard debuggerAttached[extensionID]?.contains(tab.id) == true else {
                throw BridgeError(message:
                    "Debugger is not attached to the tab with id: \(tabIndex(of: tab))")
            }
            let method = message["method"] as? String ?? ""
            let params = message["params"] as? [String: Any] ?? [:]
            let result = try await runDebuggerCommand(
                extensionID: extensionID, tab: tab, method: method, params: params)
            return ["result": result]

        // MARK: contextMenus（polyfill fallback 路徑）
        case "contextMenus.create":
            let properties = message["properties"] as? [String: Any] ?? [:]
            var items = contextMenuItems[extensionID] ?? []
            items.removeAll(where: {
                ($0["id"] as? String) == (properties["id"] as? String)
            })
            items.append(properties)
            contextMenuItems[extensionID] = items
            return [:]
        case "contextMenus.update":
            let id = message["id"] as? String ?? ""
            let properties = message["properties"] as? [String: Any] ?? [:]
            var items = contextMenuItems[extensionID] ?? []
            if let index = items.firstIndex(where: { ($0["id"] as? String) == id }) {
                for (key, value) in properties { items[index][key] = value }
                contextMenuItems[extensionID] = items
            }
            return [:]
        case "contextMenus.remove":
            let id = message["id"] as? String ?? ""
            contextMenuItems[extensionID]?.removeAll(where: {
                ($0["id"] as? String) == id
            })
            return [:]
        case "contextMenus.removeAll":
            contextMenuItems[extensionID] = []
            return [:]

        // MARK: management
        case "management.getSelf", "management.get":
            guard let record = record(for: extensionID) else {
                throw BridgeError(message: "Extension not found")
            }
            return ["info": managementInfo(record)]
        case "management.getAll":
            return ["extensions": records.map { managementInfo($0) }]

        // MARK: notifications
        case "notifications.create":
            let options = message["options"] as? [String: Any] ?? [:]
            let title = options["title"] as? String ?? ""
            let body = options["message"] as? String ?? ""
            let text = [title, body].filter { !$0.isEmpty }.joined(separator: "：")
            if !text.isEmpty {
                store?.showToast(text, icon: "bell.fill")
            }
            log("擴充功能通知：\(text)")
            return [:]

        // MARK: storage.session（宿主記憶體，跨 context 共享）
        case "storage.session.get":
            let all = sessionStorage[extensionID] ?? [:]
            guard let keys = message["keys"], !(keys is NSNull) else {
                return ["items": all]
            }
            if let key = keys as? String {
                return ["items": all[key].map { [key: $0] } ?? [:]]
            }
            if let list = keys as? [String] {
                var items: [String: Any] = [:]
                for key in list { items[key] = all[key] }
                return ["items": items]
            }
            if let defaults = keys as? [String: Any] {
                var items: [String: Any] = [:]
                for (key, fallback) in defaults {
                    items[key] = all[key] ?? fallback
                }
                return ["items": items]
            }
            return ["items": all]
        case "storage.session.set":
            let items = message["items"] as? [String: Any] ?? [:]
            var all = sessionStorage[extensionID] ?? [:]
            var changes: [String: Any] = [:]
            for (key, value) in items {
                changes[key] = ["oldValue": all[key] ?? NSNull(),
                                "newValue": value]
                all[key] = value
            }
            sessionStorage[extensionID] = all
            pushEvent(extensionID: extensionID,
                      event: "storage.session.onChanged", args: [changes])
            return [:]
        case "storage.session.remove":
            var all = sessionStorage[extensionID] ?? [:]
            let keys = (message["keys"] as? [String])
                ?? (message["keys"] as? String).map { [$0] } ?? []
            for key in keys { all[key] = nil }
            sessionStorage[extensionID] = all
            return [:]
        case "storage.session.clear":
            sessionStorage[extensionID] = [:]
            return [:]

        // MARK: action
        case "action.openPopup":
            performAction(extensionID: extensionID)
            return [:]

        default:
            log("未支援的 bridge 請求：\(kind)")
            throw BridgeError(message: "Unsupported Argon bridge request: \(kind)")
        }
    }

    // MARK: 群組對映

    static let chromeGroupColors =
        ["blue", "red", "yellow", "green", "pink", "purple"]

    func tabGroupObject(intID: Int) -> [String: Any]? {
        guard let uuid = groupUUID(forIntID: intID), let store,
              let group = store.groups.first(where: { $0.id == uuid })
        else { return nil }
        return [
            "id": intID,
            "title": group.name,
            "color": Self.chromeGroupColors[
                abs(group.colorIndex) % Self.chromeGroupColors.count],
            "collapsed": false,
            "windowId": 1
        ]
    }

    func tabGroupObjects(query: [String: Any]) -> [[String: Any]] {
        guard let store else { return [] }
        return store.groups.compactMap { group in
            let intID = groupIntID(for: group.id)
            guard let object = tabGroupObject(intID: intID) else { return nil }
            if let title = query["title"] as? String,
               (object["title"] as? String) != title { return nil }
            if let color = query["color"] as? String,
               (object["color"] as? String) != color { return nil }
            return object
        }
    }

    private func groupTabs(extensionID: String,
                           message: [String: Any]) throws -> Int {
        guard let store else {
            throw BridgeError(message: "Browser is not ready")
        }
        let tabs = resolveTabs(message["tabs"])
        guard !tabs.isEmpty else {
            throw BridgeError(message: "No tabs to group")
        }
        let options = message["options"] as? [String: Any] ?? [:]
        let targetGroupUUID: UUID
        if let existingID = intValue(options["groupId"]),
           let uuid = groupUUID(forIntID: existingID),
           store.groups.contains(where: { $0.id == uuid }) {
            targetGroupUUID = uuid
        } else {
            let create = options["createProperties"] as? [String: Any] ?? [:]
            _ = create
            let name = record(for: extensionID)?.name ?? "擴充功能"
            targetGroupUUID = store.addGroup(name: name).id
        }
        for tab in tabs { tab.groupID = targetGroupUUID }
        // 擴充功能建立/使用的群組即其授權工作區（安裝時已揭露 debugger 權限；
        // 使用者可在擴充功能頁隨時停止/撤銷）
        if var record = record(for: extensionID),
           !record.debuggerGroupIDs.contains(targetGroupUUID.uuidString) {
            record.debuggerGroupIDs.append(targetGroupUUID.uuidString)
            replaceRecord(record)
        }
        let intID = groupIntID(for: targetGroupUUID)
        if let object = tabGroupObject(intID: intID) {
            pushEvent(extensionID: extensionID, event: "tabGroups.onCreated",
                      args: [object])
        }
        logActivity("擴充功能把 \(tabs.count) 個分頁分組（群組 \(intID)）")
        return intID
    }

    // MARK: 分頁解析（polyfill 傳 descriptor：index/url/title）

    func tabIndex(of tab: BrowserTab) -> Int {
        visibleTabs.firstIndex(where: { $0.id == tab.id }) ?? -1
    }

    func resolveTabs(_ raw: Any?) -> [BrowserTab] {
        guard let list = raw as? [[String: Any]] else { return [] }
        return list.compactMap { resolveTab(descriptor: $0) }
    }

    func resolveTab(descriptor: [String: Any]) -> BrowserTab? {
        let tabs = visibleTabs
        guard !tabs.isEmpty else { return nil }
        if let index = intValue(descriptor["index"]),
           tabs.indices.contains(index) {
            let candidate = tabs[index]
            // index 對得上且 URL 不矛盾就用它
            if let url = descriptor["url"] as? String, !url.isEmpty,
               let candidateURL = candidate.webView.url?.absoluteString,
               candidateURL != url,
               let byURL = tabs.first(where: {
                   $0.webView.url?.absoluteString == url
               }) {
                return byURL
            }
            return candidate
        }
        if let url = descriptor["url"] as? String, !url.isEmpty {
            return tabs.first(where: { $0.webView.url?.absoluteString == url })
        }
        return nil
    }

    func resolveTargetTab(_ raw: Any?) throws -> BrowserTab {
        guard let target = raw as? [String: Any] else {
            throw BridgeError(message: "Invalid debugger target")
        }
        if let descriptor = target["tab"] as? [String: Any],
           let tab = resolveTab(descriptor: descriptor) {
            return tab
        }
        if let targetID = target["targetId"] as? String,
           targetID.hasPrefix("argon-tab-"),
           let index = Int(targetID.dropFirst("argon-tab-".count)),
           visibleTabs.indices.contains(index) {
            return visibleTabs[index]
        }
        throw BridgeError(message: "No tab with given id")
    }

    func intValue(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber { return number.intValue }
        if let int = raw as? Int { return int }
        if let string = raw as? String { return Int(string) }
        return nil
    }

    func managementInfo(_ record: InstalledExtension) -> [String: Any] {
        [
            "id": record.id,
            "name": record.name,
            "version": record.version,
            "enabled": record.enabled,
            "type": "extension",
            "installType": "development",
            "mayDisable": true,
            "offlineEnabled": true,
            "optionsUrl": record.optionsPath.map {
                "chrome-extension://\(record.id)/\($0)"
            } ?? "",
            "homepageUrl": "",
            "updateUrl": "",
            "permissions": record.requestedPermissions,
            "hostPermissions": record.hostPermissions
        ]
    }

    // MARK: debugger 授權與停止

    func authorizeDebugger(extensionID: String, tab: BrowserTab) throws {
        guard let record = record(for: extensionID) else {
            throw BridgeError(message: "Extension not found")
        }
        if let groupID = tab.groupID,
           record.debuggerGroupIDs.contains(groupID.uuidString) {
            return
        }
        if createdTabIDs[extensionID]?.contains(tab.id) == true {
            return
        }
        log("拒絕 debugger attach 未授權分頁「\(tab.displayTitle)」")
        throw BridgeError(message:
            "Debugger access to this tab is not authorized in Argon. "
            + "Group the tab with tabs.group or authorize its group in Argon extension settings.")
    }

    /// 可見的停止入口：撤銷授權、detach 全部、通知擴充功能
    func stopDebugger(extensionID: String) {
        let attached = debuggerAttached[extensionID] ?? []
        debuggerAttached[extensionID] = nil
        if var record = record(for: extensionID) {
            record.debuggerGroupIDs = []
            replaceRecord(record)
        }
        for tabID in attached {
            if let tab = visibleTabs.first(where: { $0.id == tabID }) {
                pushEvent(extensionID: extensionID, event: "debugger.onDetach",
                          args: [["tabId": tabIndex(of: tab)],
                                 "target_closed"])
            }
        }
        logActivity("使用者停止擴充功能分頁操作並撤銷授權")
    }

    // MARK: CDP 子集

    @MainActor
    func runDebuggerCommand(extensionID: String, tab: BrowserTab,
                            method: String, params: [String: Any]) async throws -> [String: Any] {
        logActivity("debugger \(method) →「\(tab.displayTitle)」")
        let webView = tab.webView
        switch method {
        // 啟用類命令：接受並記錄（不假造資料）
        case "Page.enable", "Runtime.enable", "DOM.enable", "Network.enable",
             "Log.enable", "Console.enable", "Accessibility.enable",
             "Page.setLifecycleEventsEnabled", "Network.setCacheDisabled",
             "Emulation.setFocusEmulationEnabled", "Target.setAutoAttach",
             "Page.bringToFront":
            if method == "Page.bringToFront" {
                store?.selectTab(tab)
            }
            return [:]

        case "Runtime.evaluate":
            let expression = params["expression"] as? String ?? ""
            let returnByValue = params["returnByValue"] as? Bool ?? false
            return try await evaluate(webView: webView, expression: expression,
                                      returnByValue: returnByValue)
        case "Runtime.callFunctionOn":
            let functionDeclaration = params["functionDeclaration"] as? String ?? ""
            let args = (params["arguments"] as? [[String: Any]] ?? [])
                .map { jsonLiteral($0["value"] ?? NSNull()) }
                .joined(separator: ",")
            let expression = "(\(functionDeclaration))(\(args))"
            let returnByValue = params["returnByValue"] as? Bool ?? false
            return try await evaluate(webView: webView, expression: expression,
                                      returnByValue: returnByValue)
        case "Runtime.getProperties":
            throw BridgeError(message:
                "Runtime.getProperties is not supported in Argon debugger subset")

        case "Page.navigate":
            guard let urlString = params["url"] as? String,
                  let url = URL(string: urlString) else {
                throw BridgeError(message: "Invalid URL")
            }
            tab.load(url)
            return ["frameId": "argon-frame-\(tabIndex(of: tab))"]
        case "Page.reload":
            tab.reload()
            return [:]
        case "Page.captureScreenshot":
            let image = try await snapshot(webView: webView)
            guard let png = image.pngData() else {
                throw BridgeError(message: "Screenshot encoding failed")
            }
            return ["data": png.base64EncodedString()]
        case "Page.getLayoutMetrics":
            let js = """
            (function(){return {
              layoutViewport:{pageX:window.scrollX,pageY:window.scrollY,
                clientWidth:window.innerWidth,clientHeight:window.innerHeight},
              visualViewport:{offsetX:0,offsetY:0,pageX:window.scrollX,
                pageY:window.scrollY,clientWidth:window.innerWidth,
                clientHeight:window.innerHeight,scale:1,zoom:1},
              contentSize:{x:0,y:0,width:document.documentElement.scrollWidth,
                height:document.documentElement.scrollHeight}};})()
            """
            let value = try await evaluateValue(webView: webView, js: js)
            return value as? [String: Any] ?? [:]
        case "Page.getFrameTree":
            return ["frameTree": ["frame": [
                "id": "argon-frame-\(tabIndex(of: tab))",
                "loaderId": "argon-loader",
                "url": webView.url?.absoluteString ?? "",
                "domainAndRegistry": webView.url?.host ?? "",
                "securityOrigin": webView.url.map {
                    "\($0.scheme ?? "https")://\($0.host ?? "")"
                } ?? "",
                "mimeType": "text/html",
                "secureContextType": "Secure",
                "crossOriginIsolatedContextType": "NotIsolated",
                "gatedAPIFeatures": [String]()
            ]]]

        case "DOM.getDocument":
            let depth = intValue(params["depth"]) ?? 1
            let js = Self.domSerializeJS(depth: min(max(depth, 0), 6))
            let value = try await evaluateValue(webView: webView, js: js)
            return ["root": value ?? [:]]
        case "DOM.querySelector", "DOM.querySelectorAll":
            let selector = params["selector"] as? String ?? ""
            let all = method == "DOM.querySelectorAll"
            let js = """
            (function(){
              var els = document.querySelectorAll(\(jsonLiteral(selector)));
              var ids = [];
              for (var i = 0; i < els.length; i++) {
                ids.push(window.__argonNodeId ? window.__argonNodeId(els[i]) : 0);
                if (!\(all ? "true" : "false")) break;
              }
              return ids;
            })()
            """
            _ = try await evaluateValue(webView: webView, js: Self.nodeRegistryJS)
            let value = try await evaluateValue(webView: webView, js: js)
            let ids = (value as? [Any])?.compactMap { intValue($0) } ?? []
            if all {
                return ["nodeIds": ids]
            }
            return ["nodeId": ids.first ?? 0]
        case "DOM.describeNode":
            let backendNodeID = intValue(params["backendNodeId"])
                ?? intValue(params["nodeId"]) ?? 0
            let js = """
            (function(){
              var el = window.__argonNodeById && window.__argonNodeById(\(backendNodeID));
              if (!el) return null;
              var attrs = [];
              for (var i = 0; i < el.attributes.length; i++) {
                attrs.push(el.attributes[i].name, el.attributes[i].value);
              }
              return {nodeId: \(backendNodeID), backendNodeId: \(backendNodeID),
                nodeType: 1, nodeName: el.tagName, localName: el.localName,
                nodeValue: '', childNodeCount: el.childElementCount,
                attributes: attrs};
            })()
            """
            let value = try await evaluateValue(webView: webView, js: js)
            guard let node = value as? [String: Any] else {
                throw BridgeError(message: "Could not find node with given id")
            }
            return ["node": node]
        case "DOM.getBoxModel":
            let backendNodeID = intValue(params["backendNodeId"])
                ?? intValue(params["nodeId"]) ?? 0
            let js = """
            (function(){
              var el = window.__argonNodeById && window.__argonNodeById(\(backendNodeID));
              if (!el) return null;
              var r = el.getBoundingClientRect();
              function quad(x,y,w,h){return [x,y,x+w,y,x+w,y+h,x,y+h];}
              return {content: quad(r.x,r.y,r.width,r.height),
                padding: quad(r.x,r.y,r.width,r.height),
                border: quad(r.x,r.y,r.width,r.height),
                margin: quad(r.x,r.y,r.width,r.height),
                width: Math.round(r.width), height: Math.round(r.height)};
            })()
            """
            let value = try await evaluateValue(webView: webView, js: js)
            guard let model = value as? [String: Any] else {
                throw BridgeError(message: "Could not find node with given id")
            }
            return ["model": model]
        case "DOM.focus":
            let backendNodeID = intValue(params["backendNodeId"])
                ?? intValue(params["nodeId"]) ?? 0
            let js = """
            (function(){
              var el = window.__argonNodeById && window.__argonNodeById(\(backendNodeID));
              if (el && el.focus) { el.focus(); el.scrollIntoView({block:'center'}); return true; }
              return false;
            })()
            """
            _ = try await evaluateValue(webView: webView, js: js)
            return [:]
        case "DOM.scrollIntoViewIfNeeded":
            let backendNodeID = intValue(params["backendNodeId"])
                ?? intValue(params["nodeId"]) ?? 0
            let js = """
            (function(){
              var el = window.__argonNodeById && window.__argonNodeById(\(backendNodeID));
              if (el) el.scrollIntoView({block:'center'});
              return !!el;
            })()
            """
            _ = try await evaluateValue(webView: webView, js: js)
            return [:]

        case "Accessibility.getFullAXTree":
            let value = try await evaluateValue(webView: webView,
                                                js: Self.axTreeJS)
            return ["nodes": value ?? []]

        case "Input.dispatchMouseEvent":
            let type = params["type"] as? String ?? ""
            let x = doubleValue(params["x"]) ?? 0
            let y = doubleValue(params["y"]) ?? 0
            let js = Self.mouseEventJS(type: type, x: x, y: y,
                                       button: params["button"] as? String ?? "left",
                                       clickCount: intValue(params["clickCount"]) ?? 1)
            _ = try await evaluateValue(webView: webView, js: js)
            return [:]
        case "Input.dispatchKeyEvent":
            let type = params["type"] as? String ?? ""
            let key = params["key"] as? String ?? ""
            let text = params["text"] as? String ?? ""
            let js = Self.keyEventJS(type: type, key: key, text: text)
            _ = try await evaluateValue(webView: webView, js: js)
            return [:]
        case "Input.insertText":
            let text = params["text"] as? String ?? ""
            let js = """
            (function(){
              var el = document.activeElement;
              if (!el) return false;
              if (document.execCommand && document.execCommand('insertText', false, \(jsonLiteral(text)))) return true;
              if ('value' in el) {
                el.value = (el.value || '') + \(jsonLiteral(text));
                el.dispatchEvent(new Event('input', {bubbles:true}));
                el.dispatchEvent(new Event('change', {bubbles:true}));
                return true;
              }
              return false;
            })()
            """
            _ = try await evaluateValue(webView: webView, js: js)
            return [:]
        case "Input.dispatchTouchEvent":
            throw BridgeError(message:
                "Input.dispatchTouchEvent is not supported in Argon debugger subset")

        case "Emulation.setDeviceMetricsOverride",
             "Emulation.clearDeviceMetricsOverride",
             "Emulation.setUserAgentOverride",
             "Emulation.setTouchEmulationEnabled":
            // 誠實拒絕：Argon 無法改變 webView 的裝置指標
            throw BridgeError(message:
                "\(method) is not supported in Argon debugger subset")

        default:
            log("debugger 未支援命令：\(method)")
            throw BridgeError(message:
                "'\(method)' wasn't found (Argon debugger subset)")
        }
    }

    @MainActor
    private func evaluate(webView: WKWebView, expression: String,
                          returnByValue: Bool) async throws -> [String: Any] {
        // 包一層取得型別與可序列化值；awaitPromise 由 async IIFE 處理
        // callAsyncJavaScript 吃的是 function body，必須 return
        let wrapped = """
        return await (async function(){
          try {
            var v = await (async function(){ return (\(expression)); })();
            var t = v === null ? 'null' : typeof v;
            var out = {type: t === 'null' ? 'object' : t};
            if (v === null) out.subtype = 'null';
            if (t === 'undefined') { out.type = 'undefined'; }
            else if (t === 'string' || t === 'number' || t === 'boolean') { out.value = v; }
            else if (\(returnByValue ? "true" : "false")) {
              try { out.value = JSON.parse(JSON.stringify(v)); }
              catch (e) { out.description = String(v); }
            } else {
              out.description = Object.prototype.toString.call(v);
              if (Array.isArray(v)) out.subtype = 'array';
            }
            return {result: out};
          } catch (e) {
            return {result: {type: 'object', subtype: 'error',
                     description: String(e && e.stack || e)},
                    exceptionDetails: {text: 'Uncaught',
                      exception: {type: 'object', subtype: 'error',
                        description: String(e && e.stack || e)}}};
          }
        })();
        """
        do {
            let value = try await webView.callAsyncJavaScript(
                wrapped, arguments: [:], in: nil, contentWorld: .page)
            if let dict = value as? [String: Any] { return dict }
            return ["result": ["type": "undefined"]]
        } catch {
            return [
                "result": ["type": "object", "subtype": "error",
                           "description": error.localizedDescription],
                "exceptionDetails": ["text": "Uncaught",
                    "exception": ["type": "object", "subtype": "error",
                                  "description": error.localizedDescription]]
            ]
        }
    }

    @MainActor
    func evaluateValue(webView: WKWebView, js: String) async throws -> Any? {
        try await webView.evaluateJavaScript(js)
    }

    @MainActor
    private func snapshot(webView: WKWebView) async throws -> UIImage {
        let configuration = WKSnapshotConfiguration()
        return try await withCheckedThrowingContinuation { continuation in
            webView.takeSnapshot(with: configuration) { image, error in
                if let image {
                    continuation.resume(returning: image)
                } else {
                    continuation.resume(throwing: error ?? BridgeError(
                        message: "Screenshot failed"))
                }
            }
        }
    }

    func jsonLiteral(_ value: Any) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let string = String(data: data, encoding: .utf8) {
            return String(string.dropFirst().dropLast())
        }
        return "null"
    }

    func doubleValue(_ raw: Any?) -> Double? {
        if let number = raw as? NSNumber { return number.doubleValue }
        if let double = raw as? Double { return double }
        return nil
    }

    // MARK: 頁面側輔助 JS

    static let nodeRegistryJS = """
    (function(){
      if (!window.__argonNodeRegistry) {
        window.__argonNodeRegistry = new Map();
        window.__argonNodeCounter = 1;
        window.__argonNodeId = function(el){
          if (!el.__argonId) {
            el.__argonId = window.__argonNodeCounter++;
            window.__argonNodeRegistry.set(el.__argonId, el);
          }
          return el.__argonId;
        };
        window.__argonNodeById = function(id){
          return window.__argonNodeRegistry.get(id) || null;
        };
      }
      return true;
    })()
    """

    static func domSerializeJS(depth: Int) -> String {
        """
        (function(){
          \(nodeRegistryJS);
          function serialize(node, d){
            if (!node) return null;
            var out = {nodeId: window.__argonNodeId(node),
              backendNodeId: window.__argonNodeId(node),
              nodeType: node.nodeType,
              nodeName: node.nodeName,
              localName: node.localName || '',
              nodeValue: node.nodeValue || ''};
            if (node.attributes) {
              out.attributes = [];
              for (var i = 0; i < node.attributes.length; i++) {
                out.attributes.push(node.attributes[i].name,
                                    node.attributes[i].value);
              }
            }
            out.childNodeCount = node.childNodes ? node.childNodes.length : 0;
            if (d > 0 && node.childNodes) {
              out.children = [];
              for (var j = 0; j < node.childNodes.length; j++) {
                var child = serialize(node.childNodes[j], d - 1);
                if (child) out.children.push(child);
              }
            }
            return out;
          }
          return serialize(document, \(depth));
        })()
        """
    }

    static let axTreeJS = """
    (function(){
      \(nodeRegistryJS);
      var nodes = [];
      var counter = 1;
      function roleOf(el){
        var explicit = el.getAttribute && el.getAttribute('role');
        if (explicit) return explicit;
        var tag = (el.tagName || '').toLowerCase();
        var map = {a:'link', button:'button', input:'textbox', textarea:'textbox',
          select:'combobox', img:'img', h1:'heading', h2:'heading', h3:'heading',
          h4:'heading', h5:'heading', h6:'heading', nav:'navigation',
          main:'main', header:'banner', footer:'contentinfo', form:'form',
          ul:'list', ol:'list', li:'listitem', table:'table', p:'paragraph'};
        if (tag === 'input') {
          var type = (el.getAttribute('type') || 'text').toLowerCase();
          if (type === 'checkbox') return 'checkbox';
          if (type === 'radio') return 'radio';
          if (type === 'submit' || type === 'button') return 'button';
          if (type === 'search') return 'searchbox';
        }
        return map[tag] || 'generic';
      }
      function nameOf(el){
        if (!el.getAttribute) return '';
        return el.getAttribute('aria-label')
          || el.getAttribute('alt')
          || el.getAttribute('placeholder')
          || el.getAttribute('title')
          || (el.innerText ? el.innerText.trim().slice(0, 120) : '')
          || '';
      }
      function walk(el, parentId){
        if (!el || nodes.length > 1500) return;
        var id = String(counter++);
        var node = {nodeId: id, ignored: false,
          role: {type: 'role', value: roleOf(el)},
          name: {type: 'computedString', value: nameOf(el)},
          backendDOMNodeId: window.__argonNodeId(el),
          childIds: []};
        if (parentId) node.parentId = parentId;
        nodes.push(node);
        var children = el.children || [];
        for (var i = 0; i < children.length; i++) {
          var before = counter;
          walk(children[i], id);
          if (counter > before) node.childIds.push(String(before));
        }
      }
      walk(document.documentElement, null);
      return nodes;
    })()
    """

    static func mouseEventJS(type: String, x: Double, y: Double,
                             button: String, clickCount: Int) -> String {
        let eventType: String
        switch type {
        case "mousePressed": eventType = "mousedown"
        case "mouseReleased": eventType = "mouseup"
        case "mouseMoved": eventType = "mousemove"
        case "mouseWheel": eventType = "wheel"
        default: eventType = type
        }
        return """
        (function(){
          var el = document.elementFromPoint(\(x), \(y));
          if (!el) return false;
          var opts = {bubbles: true, cancelable: true, view: window,
            clientX: \(x), clientY: \(y), button: 0, detail: \(clickCount)};
          el.dispatchEvent(new MouseEvent('\(eventType)', opts));
          if ('\(eventType)' === 'mouseup') {
            el.dispatchEvent(new MouseEvent('click', opts));
            if (el.focus) el.focus();
          }
          if ('\(eventType)' === 'mousedown' && el.focus) el.focus();
          return true;
        })()
        """
    }

    static func keyEventJS(type: String, key: String, text: String) -> String {
        let eventType: String
        switch type {
        case "keyDown", "rawKeyDown": eventType = "keydown"
        case "keyUp": eventType = "keyup"
        case "char": eventType = "keypress"
        default: eventType = type
        }
        return """
        (function(){
          var el = document.activeElement || document.body;
          var opts = {bubbles: true, cancelable: true,
            key: \(jsonLiteralStatic(key)), code: \(jsonLiteralStatic(key))};
          el.dispatchEvent(new KeyboardEvent('\(eventType)', opts));
          if ('\(eventType)' === 'keydown' && \(jsonLiteralStatic(text)).length > 0
              && document.execCommand) {
            document.execCommand('insertText', false, \(jsonLiteralStatic(text)));
          }
          return true;
        })()
        """
    }

    static func jsonLiteralStatic(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value]),
           let string = String(data: data, encoding: .utf8) {
            return String(string.dropFirst().dropLast())
        }
        return "\"\""
    }
}
