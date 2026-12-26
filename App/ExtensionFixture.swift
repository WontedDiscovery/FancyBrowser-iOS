import Foundation
import Compression

/// 我們自己的 MV3 測試擴充功能（非任何第三方套件），供模擬器探針
/// 驗證匯入/載入、panel、storage、scripting、tabs、tabGroups、
/// debugger 子集。只經 launch argument 安裝，不進正式使用者流程。
enum ExtensionFixture {
    static let name = "Argon 測試擴充功能"

    static var files: [String: Data] {
        let manifest: [String: Any] = [
            "manifest_version": 3,
            "name": name,
            "version": "1.0.0",
            "description": "Argon extension host self-test fixture",
            "permissions": ["storage", "scripting", "tabs", "tabGroups",
                            "debugger", "sidePanel", "contextMenus",
                            "notifications", "alarms", "webNavigation"],
            "host_permissions": ["<all_urls>"],
            "background": ["service_worker": "background.js"],
            "action": ["default_popup": "popup.html",
                       "default_title": name],
            // 巢狀路徑比照真實擴充功能（如 Muse 的 panel/index.html），
            // 驗證相對資產解析
            "side_panel": ["default_path": "panel/index.html"],
            "options_page": "options.html",
            "content_scripts": [[
                "matches": ["<all_urls>"],
                "js": ["content.js"],
                "run_at": "document_idle"
            ]]
        ]
        let manifestData = try! JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        return [
            "manifest.json": manifestData,
            "background.js": Data(backgroundJS.utf8),
            "panel/index.html": Data(panelHTML.utf8),
            "panel/panel.js": Data(panelJS.utf8),
            "popup.html": Data(popupHTML.utf8),
            "popup.js": Data(popupJS.utf8),
            "options.html": Data(optionsHTML.utf8),
            "content.js": Data(contentJS.utf8)
        ]
    }

    /// 經完整 zip 解析路徑安裝（stored + 一個 deflate entry 驗證 inflate）
    static let moduleName = "Argon 測試擴充功能（module）"

    /// module 型 background fixture：證明 module service worker
    /// 路徑（boot+compat wrapper import、chunk import、background
    /// 呼叫 serviceWorker.register）能在 WebKit 啟動。
    private static var moduleFiles: [String: Data] {
        let manifest: [String: Any] = [
            "manifest_version": 3,
            "name": moduleName,
            "version": "1.0.0",
            "description": "Argon module background self-test fixture",
            "permissions": ["storage"],
            "background": ["service_worker": "bg/main.js",
                           "type": "module"]
        ]
        let manifestData = try! JSONSerialization.data(
            withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        return [
            "manifest.json": manifestData,
            "bg/main.js": Data(moduleBackgroundJS.utf8),
            "bg/chunk.js": Data(
                "export const chunkValue = 'chunk-ok';\n".utf8)
        ]
    }

    private static let moduleBackgroundJS = """
    import { chunkValue } from './chunk.js';
    function report(text) {
      try {
        chrome.runtime.sendNativeMessage(
          'com.wonteddiscovery.argon.bridge',
          { kind: 'diag.moduleFixture', report: text },
          function () { void chrome.runtime.lastError; });
      } catch (e) {}
    }
    try {
      navigator.serviceWorker.register('/sw.js').then(function (reg) {
        report('ok chunk=' + chunkValue + ' scope=' + reg.scope);
      }).catch(function (e) {
        report('reject chunk=' + chunkValue + ' '
          + (e && e.message || e));
      });
    } catch (e) {
      report('throw chunk=' + chunkValue + ' ' + (e && e.message || e));
    }
    try {
      chrome.storage.local.set({ bgRuntimeDiag:
        'onMessage=' + typeof chrome.runtime.onMessage
        + ' add=' + typeof (chrome.runtime.onMessage
            && chrome.runtime.onMessage.addListener)
        + ' onConnect=' + typeof chrome.runtime.onConnect
        + ' send=' + typeof chrome.runtime.sendMessage
        + ' stage=' + globalThis.__argonStage });
    } catch (e) {}
    chrome.runtime.onMessage.addListener(function (msg, sender, reply) {
      try { chrome.storage.local.set({ bgMsgReceived: String(msg && msg.ping) }); } catch (e) {}
      if (msg && msg.ping) { reply({ echo: msg.ping }); return true; }
    });
    """

    @MainActor
    static func installIfNeeded() {
        let manager = ExtensionManager.shared
        if !manager.records.contains(where: { $0.name == moduleName }) {
            do {
                let zip = makeZip(files: moduleFiles,
                                  deflateEntry: "bg/main.js")
                let prepared = try ExtensionPackage.prepare(
                    data: zip,
                    sourceDescription: "內建測試 fixture（module 探針）")
                _ = try manager.install(prepared)
                manager.log("module fixture 已安裝")
            } catch {
                manager.log("module fixture 安裝失敗："
                            + error.localizedDescription)
            }
        }
        if manager.records.contains(where: { $0.name == name }) {
            if let record = manager.records.first(where: { $0.name == name }),
               !record.enabled {
                manager.setEnabled(true, for: record)
            }
            return
        }
        do {
            let zip = makeZip(files: files, deflateEntry: "panel/index.html")
            let prepared = try ExtensionPackage.prepare(
                data: zip, sourceDescription: "內建測試 fixture（探針）")
            _ = try manager.install(prepared)
            manager.log("測試 fixture 已安裝")
        } catch {
            manager.log("測試 fixture 安裝失敗：\(error.localizedDescription)")
        }
    }

    static func record() -> InstalledExtension? {
        ExtensionManager.shared.records.first(where: { $0.name == name })
    }

    // MARK: 最小 zip 寫入（測試用）

    private static func makeZip(files: [String: Data],
                                deflateEntry: String) -> Data {
        var zip = Data()
        var central = Data()
        for (path, content) in files.sorted(by: { $0.key < $1.key }) {
            let nameBytes = Data(path.utf8)
            let useDeflate = path == deflateEntry
            let stored = useDeflate ? deflate(content) : content
            let method: UInt16 = useDeflate ? 8 : 0
            let crc = crc32(content)
            let localOffset = zip.count
            zip.appendLE(UInt32(0x04034b50))
            zip.appendLE(UInt16(20))
            zip.appendLE(UInt16(0x0800))  // UTF-8 flag
            zip.appendLE(method)
            zip.appendLE(UInt16(0))  // time
            zip.appendLE(UInt16(0x21))  // date 1980-01-01
            zip.appendLE(crc)
            zip.appendLE(UInt32(stored.count))
            zip.appendLE(UInt32(content.count))
            zip.appendLE(UInt16(nameBytes.count))
            zip.appendLE(UInt16(0))
            zip.append(nameBytes)
            zip.append(stored)

            central.appendLE(UInt32(0x02014b50))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(20))
            central.appendLE(UInt16(0x0800))
            central.appendLE(method)
            central.appendLE(UInt16(0))
            central.appendLE(UInt16(0x21))
            central.appendLE(crc)
            central.appendLE(UInt32(stored.count))
            central.appendLE(UInt32(content.count))
            central.appendLE(UInt16(nameBytes.count))
            central.appendLE(UInt16(0))  // extra
            central.appendLE(UInt16(0))  // comment
            central.appendLE(UInt16(0))  // disk
            central.appendLE(UInt16(0))  // internal attrs
            central.appendLE(UInt32(0))  // external attrs
            central.appendLE(UInt32(localOffset))
            central.append(nameBytes)
        }
        let centralOffset = zip.count
        zip.append(central)
        zip.appendLE(UInt32(0x06054b50))
        zip.appendLE(UInt16(0))
        zip.appendLE(UInt16(0))
        zip.appendLE(UInt16(files.count))
        zip.appendLE(UInt16(files.count))
        zip.appendLE(UInt32(central.count))
        zip.appendLE(UInt32(centralOffset))
        zip.appendLE(UInt16(0))
        return zip
    }

    private static func deflate(_ data: Data) -> Data {
        let capacity = data.count + 1024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { dst -> Int in
            data.withUnsafeBytes { src -> Int in
                guard let dstBase = dst.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcBase = src.baseAddress?.assumingMemoryBound(to: UInt8.self)
                else { return 0 }
                return compression_encode_buffer(dstBase, capacity,
                                                 srcBase, data.count, nil,
                                                 COMPRESSION_ZLIB)
            }
        }
        return output.prefix(written)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = []
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1
            }
            table.append(c)
        }
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }

    // MARK: fixture 內容

    private static let backgroundJS = """
    // background 啟動即存取 webNavigation 事件（比照真實擴充功能；
    // WebKit 缺 onCreatedNavigationTarget 時這行拋 TypeError
    // 中斷 background 初始化，2.0.12 實機證據）
    try {
      chrome.webNavigation.onCreatedNavigationTarget.addListener(
        function () {});
      chrome.webNavigation.onBeforeNavigate.addListener(function () {});
      chrome.storage.local.set({ bgWebNav: 'ok' });
    } catch (e) {
      try {
        chrome.storage.local.set({
          bgWebNav: 'throw ' + (e && e.message || e) });
      } catch (_) {}
    }
    // connectNative 連向不存在的桌面 host：必須回形狀正確的 port
    // 且不拋錯，稍後非同步 onDisconnect 帶 lastError
    try {
      var nativePort = chrome.runtime.connectNative(
        'com.example.unavailable-host');
      var shapeOk = !!(nativePort && nativePort.onMessage
        && nativePort.onDisconnect
        && typeof nativePort.postMessage === 'function'
        && typeof nativePort.disconnect === 'function');
      chrome.storage.local.set({
        bgNativePort: shapeOk ? 'shape-ok' : 'shape-bad' });
      nativePort.onDisconnect.addListener(function (port) {
        var err = chrome.runtime.lastError;
        chrome.storage.local.set({
          bgNativePort: 'shape-ok disconnected lastError='
            + (err && err.message || 'none')
            + ' portError='
            + ((port && port.error && port.error.message) || 'none') });
      });
    } catch (e) {
      try {
        chrome.storage.local.set({
          bgNativePort: 'throw ' + (e && e.message || e) });
      } catch (_) {}
    }
    // background 啟動即呼叫 navigator.serviceWorker.register
    // （比照真實擴充功能；stub 必須涵蓋 background context，
    // 否則這行拋 TypeError、background 啟動即死）
    try {
      navigator.serviceWorker.register('/sw.js').then(function (reg) {
        chrome.storage.local.set({
          bgSwRegister: 'ok scope=' + reg.scope });
      }).catch(function (e) {
        chrome.storage.local.set({
          bgSwRegister: 'reject ' + (e && e.message || e) });
      });
    } catch (e) {
      try {
        chrome.storage.local.set({
          bgSwRegister: 'throw ' + (e && e.message || e) });
      } catch (_) {}
    }
    // onConnect 先註冊：SW 重啟時 contextMenus.create 重複 id
    // 可能同步拋錯，排在後面會讓 port listener 永遠掛不上。
    chrome.runtime.onConnect.addListener(function (port) {
      if (port.name !== 'argon-fixture') return;
      port.onMessage.addListener(function (msg) {
        port.postMessage({ echo: msg && msg.ping });
      });
    });
    chrome.runtime.onMessage.addListener(function (msg, sender, reply) {
      if (msg && msg.ping) { reply({ echo: msg.ping }); return true; }
    });
    try { chrome.storage.local.set({ bgReadyAt: Date.now() }); } catch (e) {}
    chrome.runtime.onInstalled.addListener(function () {
      chrome.storage.local.set({ installedAt: Date.now() });
    });
    try {
      if (chrome.sidePanel && chrome.sidePanel.setPanelBehavior) {
        chrome.sidePanel.setPanelBehavior({ openPanelOnActionClick: false });
      }
    } catch (e) {}
    try {
      if (chrome.contextMenus) {
        chrome.contextMenus.create({
          id: 'argon-fixture-menu',
          title: 'Argon 測試選單',
          contexts: ['page']
        }, function () { void chrome.runtime.lastError; });
      }
    } catch (e) {}
    """

    private static let contentJS = """
    (function () {
      if (document.getElementById('argon-fixture-banner')) return;
      var banner = document.createElement('div');
      banner.id = 'argon-fixture-banner';
      banner.textContent = 'Argon 測試擴充功能 content script 已注入';
      banner.style.cssText = 'position:fixed;top:60px;left:12px;right:12px;'
        + 'z-index:2147483647;background:#0a84ff;color:#fff;padding:10px 14px;'
        + 'border-radius:12px;font:600 15px -apple-system,sans-serif;'
        + 'text-align:center;box-shadow:0 4px 16px rgba(0,0,0,.25)';
      document.documentElement.appendChild(banner);
      document.documentElement.dataset.argonFixture = 'injected';
    })();
    """

    private static let panelHTML = """
    <!DOCTYPE html>
    <html lang="zh-Hant">
    <head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>Argon 測試 Panel</title>
    <style>
      body { font: 15px -apple-system, sans-serif; margin: 16px;
             color: #111; background: #fff; }
      h1 { font-size: 19px; margin: 0 0 4px; }
      p { color: #666; margin: 0 0 14px; font-size: 13px; }
      .row { padding: 7px 10px; border-radius: 9px; margin: 5px 0;
             background: #f2f2f7; font-family: ui-monospace, monospace;
             font-size: 13px; word-break: break-all; }
      .pass { background: #e3f6e8; }
      .fail { background: #fde8e8; }
      #summary { font-weight: 700; font-size: 16px; margin-top: 14px; }
    </style></head>
    <body>
    <h1>Argon 測試 Panel</h1>
    <p>自動執行擴充功能宿主自檢，結果逐項顯示。</p>
    <div id="results"></div>
    <div id="summary">RUNNING…</div>
    <script src="panel.js"></script>
    </body></html>
    """

    private static let popupHTML = """
    <!DOCTYPE html>
    <html lang="zh-Hant"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>body{font:15px -apple-system,sans-serif;margin:18px}</style>
    </head><body>
    <h2>Argon 測試 Popup</h2>
    <p>action popup 由宿主呈現。</p>
    <button id="open">開啟 Panel</button>
    <script src="popup.js"></script>
    </body></html>
    """

    // extension page 的 CSP 禁止 inline script，必須外部檔案
    private static let panelJS = """
        (function () {
    var results = document.getElementById('results');
    var passed = 0, total = 0;
    function report(name, ok, detail) {
      total++;
      if (ok) passed++;
      var row = document.createElement('div');
      row.className = 'row ' + (ok ? 'pass' : 'fail');
      row.textContent = (ok ? 'PASS ' : 'FAIL ') + name
        + (detail ? ' — ' + detail : '');
      if (ok) results.appendChild(row);
      else results.insertBefore(row, results.firstChild);
      document.getElementById('summary').textContent =
        'RUNNING ' + passed + '/' + total + ' PASS';
      window.scrollTo(0, document.body.scrollHeight);
    }
    function check(name, fn) {
      var timed = Promise.race([
        Promise.resolve().then(fn),
        new Promise(function (_, reject) {
          setTimeout(function () { reject(new Error('timeout 6s')); }, 6000);
        })
      ]);
      return timed.then(function (detail) {
        report(name, true, detail);
      }).catch(function (e) {
        report(name, false, String(e && e.message || e));
      });
    }
    function assert(cond, message) {
      if (!cond) throw new Error(message || 'assertion failed');
    }
    var currentTab = null;
    var groupId = null;

    async function run() {
      await check('runtime.id', function () {
        assert(chrome.runtime.id && chrome.runtime.id.length === 32,
               'id=' + chrome.runtime.id);
        return chrome.runtime.id;
      });
      await check('storage.local set/get', async function () {
        await chrome.storage.local.set({ probe: 'argon-ok' });
        var got = await chrome.storage.local.get('probe');
        assert(got.probe === 'argon-ok', JSON.stringify(got));
        return got.probe;
      });
      await check('storage.session set/get', async function () {
        assert(chrome.storage.session, 'no storage.session');
        await chrome.storage.session.set({ s: 42 });
        var got = await chrome.storage.session.get('s');
        assert(got.s === 42, JSON.stringify(got));
        return '42';
      });
      await check('sidePanel.getOptions (bridge)', async function () {
        assert(chrome.sidePanel, 'no sidePanel');
        var options = await chrome.sidePanel.getOptions({});
        return JSON.stringify(options);
      });
      await check('tabs.query active', async function () {
        var tabs = await chrome.tabs.query(
          { active: true, currentWindow: true });
        assert(tabs.length >= 1, 'no active tab');
        currentTab = tabs[0];
        assert('groupId' in currentTab, 'groupId missing');
        return 'tab ' + currentTab.id + ' groupId=' + currentTab.groupId
          + ' url=' + (currentTab.url || '');
      });
      await check('tabs.create/remove', async function () {
        var tab = await chrome.tabs.create(
          { url: 'https://example.org/', active: false });
        assert(tab && typeof tab.id === 'number', 'no tab id');
        var all = await chrome.tabs.query({});
        assert(all.length >= 2, 'count=' + all.length);
        await chrome.tabs.remove(tab.id);
        return 'created+removed tab ' + tab.id;
      });
      await check('tabs.group + tabGroups.query/update', async function () {
        assert(chrome.tabs.group, 'no tabs.group');
        assert(chrome.tabGroups, 'no tabGroups');
        groupId = await chrome.tabs.group({ tabIds: [currentTab.id] });
        assert(typeof groupId === 'number' && groupId > 0,
               'groupId=' + groupId);
        var groups = await chrome.tabGroups.query({});
        assert(groups.some(function (g) { return g.id === groupId; }),
               JSON.stringify(groups));
        var updated = await chrome.tabGroups.update(groupId,
          { title: '測試群組', color: 'blue' });
        assert(updated.title === '測試群組', JSON.stringify(updated));
        return 'group ' + groupId;
      });
      await check('scripting.executeScript', async function () {
        var frames = await chrome.scripting.executeScript({
          target: { tabId: currentTab.id },
          func: function () {
            document.title = 'Argon scripting OK';
            return document.documentElement.dataset.argonFixture || 'no-banner';
          }
        });
        assert(frames && frames[0], 'no result');
        return 'content-script marker=' + frames[0].result;
      });
      await check('debugger attach + Runtime.evaluate', async function () {
        assert(chrome.debugger, 'no debugger');
        await chrome.debugger.attach({ tabId: currentTab.id }, '1.3');
        var reply = await chrome.debugger.sendCommand(
          { tabId: currentTab.id }, 'Runtime.evaluate',
          { expression: '1 + 2', returnByValue: true });
        assert(reply && reply.result && reply.result.value === 3,
               JSON.stringify(reply));
        return '1+2=3';
      });
      await check('debugger Page.captureScreenshot', async function () {
        var reply = await chrome.debugger.sendCommand(
          { tabId: currentTab.id }, 'Page.captureScreenshot', {});
        assert(reply && reply.data && reply.data.length > 1000,
               'data len=' + (reply && reply.data && reply.data.length));
        return 'png base64 ' + reply.data.length + ' chars';
      });
      await check('debugger unsupported command errors', async function () {
        try {
          await chrome.debugger.sendCommand({ tabId: currentTab.id },
            'Emulation.setDeviceMetricsOverride', { width: 400 });
        } catch (e) {
          return 'error: ' + e.message;
        }
        throw new Error('expected error, got success');
      });
      await check('debugger getTargets + detach', async function () {
        var targets = await chrome.debugger.getTargets();
        assert(targets.length >= 1, 'no targets');
        assert(targets.some(function (t) { return t.attached; }),
               JSON.stringify(targets));
        await chrome.debugger.detach({ tabId: currentTab.id });
        return targets.length + ' targets';
      });
      await check('contextMenus.create', async function () {
        assert(chrome.contextMenus, 'no contextMenus');
        chrome.contextMenus.create({
          id: 'argon-fixture-panel-menu',
          title: 'Panel 測試選單', contexts: ['page']
        });
        return 'created';
      });
      await check('notifications.create', async function () {
        assert(chrome.notifications, 'no notifications');
        var id = await chrome.notifications.create('argon-fixture', {
          type: 'basic', title: 'Argon 測試', message: '通知路徑正常'
        });
        return String(id);
      });
      await check('permissions.contains debugger', async function () {
        var granted = await chrome.permissions.contains(
          { permissions: ['debugger'] });
        assert(granted === true, 'granted=' + granted);
        return 'true';
      });
      await check('permissions.contains mixed debugger+tabs', async function () {
        var granted = await chrome.permissions.contains(
          { permissions: ['debugger', 'tabs', 'sidePanel'] });
        assert(granted === true, 'granted=' + granted);
        return 'true';
      });
      await check('navigator.serviceWorker.register stub', async function () {
        assert(navigator.serviceWorker, 'no navigator.serviceWorker');
        var reg = await navigator.serviceWorker.register('/sw.js');
        assert(reg && typeof reg.unregister === 'function',
               'bad registration');
        var ready = await navigator.serviceWorker.ready;
        assert(ready, 'no ready registration');
        return 'scope=' + reg.scope;
      });
      await check('background started (bgReadyAt)', async function () {
        for (var i = 0; i < 10; i++) {
          var items = await chrome.storage.local.get('bgReadyAt');
          if (items && items.bgReadyAt) return 'bgReadyAt=' + items.bgReadyAt;
          await new Promise(function (r) { setTimeout(r, 500); });
        }
        throw new Error('bgReadyAt missing: background did not start');
      });
      await check('runtime.sendMessage background', async function () {
        var reply = await chrome.runtime.sendMessage({ ping: 'hi' });
        var diag = await chrome.storage.local.get(
          ['bgRuntimeDiag', 'bgMsgReceived']);
        assert(reply && reply.echo === 'hi',
          'reply=' + JSON.stringify(reply)
            + ' lastError=' + (chrome.runtime.lastError
                && chrome.runtime.lastError.message)
            + ' bg=' + JSON.stringify(diag)
            + ' onMessage=' + typeof chrome.runtime.onMessage
            + ' add=' + typeof (chrome.runtime.onMessage
                && chrome.runtime.onMessage.addListener));
        return 'echo=hi';
      });
      await check('runtime.connect background port', async function () {
        var reply = await new Promise(function (resolve, reject) {
          var port = chrome.runtime.connect({ name: 'argon-fixture' });
          var timer = setTimeout(function () {
            reject(new Error('port reply timeout'));
          }, 5000);
          port.onMessage.addListener(function (msg) {
            clearTimeout(timer);
            resolve(msg);
          });
          port.onDisconnect.addListener(function () {
            clearTimeout(timer);
            reject(new Error('port disconnected'));
          });
          port.postMessage({ ping: 'hello' });
        });
        assert(reply && reply.echo === 'hello', JSON.stringify(reply));
        return 'echo=hello';
      });
      await check('background serviceWorker.register stub', async function () {
        for (var i = 0; i < 10; i++) {
          var items = await chrome.storage.local.get('bgSwRegister');
          if (items && items.bgSwRegister) {
            assert(items.bgSwRegister.indexOf('ok') === 0,
                   items.bgSwRegister);
            return items.bgSwRegister;
          }
          await new Promise(function (r) { setTimeout(r, 500); });
        }
        throw new Error('bgSwRegister missing');
      });
      await check('background webNavigation events', async function () {
        for (var i = 0; i < 10; i++) {
          var items = await chrome.storage.local.get('bgWebNav');
          if (items && items.bgWebNav) {
            assert(items.bgWebNav === 'ok', items.bgWebNav);
            var wn = chrome.webNavigation;
            var dWN = Object.getOwnPropertyDescriptor(chrome,
              'webNavigation');
            var dG = Object.getOwnPropertyDescriptor(globalThis,
              'chrome');
            assert(wn && wn.onCreatedNavigationTarget
              && typeof wn.onCreatedNavigationTarget.addListener
                   === 'function',
              'panel webNavigation missing stage=' + globalThis.__argonStage
                + ' wn=' + typeof wn
                + ' compat=' + !!chrome.__argonCompat
                + ' extC=' + Object.isExtensible(chrome)
                + ' extWN=' + (wn && Object.isExtensible(wn))
                + ' extWNP=' + (wn && Object.isExtensible(
                    Object.getPrototypeOf(wn)))
                + ' extR=' + Object.isExtensible(chrome.runtime)
                + ' dWN=' + (dWN ? ('w' + !!dWN.writable
                    + 'c' + !!dWN.configurable
                    + 'get' + !!dWN.get) : 'null')
                + ' dG=' + (dG ? ('w' + !!dG.writable
                    + 'c' + !!dG.configurable) : 'null'));
            return 'bg+panel ok';
          }
          await new Promise(function (r) { setTimeout(r, 500); });
        }
        throw new Error('bgWebNav missing');
      });
      await check('connectNative unavailable host port', async function () {
        for (var i = 0; i < 10; i++) {
          var items = await chrome.storage.local.get('bgNativePort');
          if (items && items.bgNativePort
              && items.bgNativePort.indexOf('disconnected') >= 0) {
            assert(items.bgNativePort.indexOf('shape-ok') === 0,
                   items.bgNativePort);
            assert(items.bgNativePort.indexOf('lastError=none') < 0
                   || items.bgNativePort.indexOf('portError=none') < 0,
                   items.bgNativePort);
            return items.bgNativePort;
          }
          await new Promise(function (r) { setTimeout(r, 500); });
        }
        throw new Error('bgNativePort did not disconnect: '
          + JSON.stringify(await chrome.storage.local.get('bgNativePort')));
      });
      await check('module background started', async function () {
        for (var i = 0; i < 10; i++) {
          var reply = await new Promise(function (resolve) {
            chrome.runtime.sendNativeMessage(
              'com.wonteddiscovery.argon.bridge',
              { kind: 'diag.moduleStatus' },
              function (r) {
                void chrome.runtime.lastError;
                resolve(r || {});
              });
          });
          if (reply.report) {
            assert(reply.report.indexOf('ok') === 0, reply.report);
            return reply.report;
          }
          await new Promise(function (r) { setTimeout(r, 500); });
        }
        throw new Error('module fixture background did not report');
      });
      document.getElementById('summary').textContent =
        'DONE ' + passed + '/' + total + ' PASS';
      window.scrollTo(0, 0);
    }
    run();
        })();
    """

    private static let popupJS = """
    document.getElementById('open').addEventListener('click', async function () {
      var tabs = await chrome.tabs.query({ active: true, currentWindow: true });
      if (chrome.sidePanel && tabs[0]) {
        await chrome.sidePanel.open({ tabId: tabs[0].id });
      }
    });
    """

    private static let optionsHTML = """
    <!DOCTYPE html>
    <html lang="zh-Hant"><head><meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <style>body{font:15px -apple-system,sans-serif;margin:18px}</style>
    </head><body>
    <h2>Argon 測試選項頁</h2>
    <p>options page 由宿主以 extension context 設定載入。</p>
    </body></html>
    """
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }
}
