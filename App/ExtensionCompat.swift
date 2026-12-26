import Foundation

/// Argon 擴充功能相容層：匯入時注入擴充功能套件副本的 polyfill。
/// WebKit 缺的 chrome.sidePanel / tabGroups / debugger / management /
/// notifications / offscreen / identity 在此定義，經 nativeMessaging
/// 橋（sendNativeMessage / connectNative）與 Argon 宿主溝通。
/// 不支援的命令回 Chrome 形狀的錯誤，絕不假成功。
enum ExtensionCompat {
    /// 相容層版本。已安裝擴充功能的 patched 副本是安裝當下寫死的，
    /// Argon 升級後若此版本不同，載入前自動重 patch（2.0.10 實機
    /// 證據：2.0.9 安裝的 Muse background 仍用舊 polyfill、缺
    /// serviceWorker stub 而拋錯，panel 宿主注入的 stub 救不到它）。
    static let compatVersion = 20
    static let bridgeAppID = "com.wonteddiscovery.argon.bridge"

    /// navigator.serviceWorker stub：WebKit 的 extension page 與
    /// webkit-extension 父頁面內的 iframe 沒有 navigator.serviceWorker，
    /// 擴充功能或其內嵌網頁呼叫 register 會直接拋 TypeError 中斷啟動
    /// （2.0.9 實機診斷證據）。此 stub 只讓呼叫形狀走得下去，
    /// 不假裝真的有 service worker 在跑；呼叫會回報宿主診斷。
    /// 同一份 JS 也由宿主以 user script 注入 panel 的所有 frame，
    /// 涵蓋 panel 內嵌的遠端 iframe。
    static let serviceWorkerStubJS = #"""
    (function () {
      try {
        if (navigator.serviceWorker) return;
      } catch (e) { return; }
      var listeners = {};
      function fakeWorker() {
        return {
          state: 'activated', scriptURL: '',
          postMessage: function () {},
          addEventListener: function () {},
          removeEventListener: function () {}
        };
      }
      function fakeRegistration(scope) {
        return {
          scope: scope || location.href,
          active: fakeWorker(), installing: null, waiting: null,
          update: function () { return Promise.resolve(); },
          unregister: function () { return Promise.resolve(true); },
          addEventListener: function () {},
          removeEventListener: function () {},
          pushManager: {
            subscribe: function () {
              return Promise.reject(new Error(
                'Push messaging is not supported in Argon'));
            },
            getSubscription: function () { return Promise.resolve(null); },
            permissionState: function () { return Promise.resolve('denied'); }
          },
          navigationPreload: {
            enable: function () { return Promise.resolve(); },
            disable: function () { return Promise.resolve(); },
            setHeaderValue: function () { return Promise.resolve(); },
            getState: function () {
              return Promise.resolve({ enabled: false, headerValue: '' });
            }
          }
        };
      }
      var sw = {
        register: function (script, options) {
          try {
            if (window.webkit && webkit.messageHandlers
                && webkit.messageHandlers.argonPanelDiag) {
              webkit.messageHandlers.argonPanelDiag.postMessage({
                kind: 'sw-register',
                script: String(script || '').slice(0, 160),
                page: location.protocol + '//' + location.host
                  + location.pathname
              });
            }
          } catch (e) {}
          try {
            var rt = (typeof chrome !== 'undefined' && chrome.runtime)
              || (typeof browser !== 'undefined' && browser.runtime);
            if (rt && rt.sendNativeMessage) {
              rt.sendNativeMessage('com.wonteddiscovery.argon.bridge',
                { kind: 'diag.swStub',
                  script: String(script || '').slice(0, 160) },
                function () { void rt.lastError; });
            }
          } catch (e) {}
          var scope = options && options.scope
            ? String(options.scope) : location.href;
          return Promise.resolve(fakeRegistration(scope));
        },
        getRegistration: function () { return Promise.resolve(undefined); },
        getRegistrations: function () { return Promise.resolve([]); },
        ready: Promise.resolve(fakeRegistration()),
        controller: null,
        addEventListener: function (type, fn) {
          (listeners[type] = listeners[type] || []).push(fn);
        },
        removeEventListener: function () {},
        startMessages: function () {}
      };
      try {
        Object.defineProperty(navigator, 'serviceWorker',
          { value: sw, configurable: true });
      } catch (e) {
        try { navigator.serviceWorker = sw; } catch (_) {}
      }
    })();
    """#

    /// externally_connectable 網頁交接：WebKit 只把網頁→擴充功能訊息
    /// 裝在 browser.runtime，為 Chrome 寫的登入頁呼叫 chrome.runtime
    /// 會放棄。以 MAIN world content script（僅 externally_connectable
    /// matches 範圍）補 alias。
    static let externallyConnectableJS = """
    (function () {
      try {
        if (typeof browser !== 'undefined' && browser.runtime
            && browser.runtime.sendMessage) {
          window.chrome = window.chrome || {};
          window.chrome.runtime = window.chrome.runtime || {};
          if (!window.chrome.runtime.sendMessage) {
            window.chrome.runtime.sendMessage = function () {
              return browser.runtime.sendMessage.apply(
                browser.runtime, arguments);
            };
          }
          if (!window.chrome.runtime.connect) {
            window.chrome.runtime.connect = function () {
              return browser.runtime.connect.apply(
                browser.runtime, arguments);
            };
          }
        }
      } catch (e) {}
    })();
    """

    /// background boot shim：非 module MV3 background 改走 background
    /// scripts（document 環境）後，SW 專屬 API 缺席會讓 background
    /// 啟動即死。boot 在 compat 與 background 本體之前執行：
    /// importScripts 同步載入 shim、install/activate lifecycle
    /// 事件合成、skipWaiting/clients 形狀。module 型也先 import 它
    /// （document 不存在時只設目錄變數，不動 SW 原生行為）。
    static func backgroundBootJS(directory: String) -> String {
        let dir = directory.replacingOccurrences(of: "'", with: "")
        return """
        (function () {
          try { globalThis.__argonBackgroundDir = '\(dir)'; } catch (e) {}
          if (typeof document === 'undefined') return;
          if (typeof globalThis.importScripts !== 'function') {
            globalThis.importScripts = function () {
              for (var i = 0; i < arguments.length; i++) {
                var raw = String(arguments[i]);
                var url = /^https?:/.test(raw) ? raw
                  : location.origin + '/'
                    + (raw.charAt(0) === '/' ? raw.slice(1)
                       : (globalThis.__argonBackgroundDir
                          ? globalThis.__argonBackgroundDir + '/' : '')
                         + raw);
                var xhr = new XMLHttpRequest();
                xhr.open('GET', url, false);
                xhr.send(null);
                if (xhr.status < 200 || xhr.status >= 300) {
                  throw new Error('importScripts failed: ' + raw
                    + ' status=' + xhr.status);
                }
                (0, eval)(xhr.responseText + '\\n//# sourceURL=' + url);
              }
            };
          }
          var lifecycle = { install: 1, activate: 1, fetch: 1, push: 1,
                            notificationclick: 1, sync: 1,
                            periodicsync: 1 };
          var origAdd = globalThis.addEventListener.bind(globalThis);
          globalThis.addEventListener = function (type, fn, options) {
            if (lifecycle[type] && typeof fn === 'function') {
              if (type === 'install' || type === 'activate') {
                setTimeout(function () {
                  try {
                    fn({ type: type,
                         waitUntil: function (p) {
                           Promise.resolve(p).catch(function () {});
                         } });
                  } catch (e) {
                    try { console.error('argon lifecycle ' + type, e); }
                    catch (_) {}
                  }
                }, 0);
              }
              return;
            }
            return origAdd(type, fn, options);
          };
          if (typeof globalThis.skipWaiting !== 'function') {
            globalThis.skipWaiting = function () {
              return Promise.resolve();
            };
          }
          if (!globalThis.clients) {
            globalThis.clients = {
              claim: function () { return Promise.resolve(); },
              matchAll: function () { return Promise.resolve([]); },
              openWindow: function () { return Promise.resolve(null); }
            };
          }
        })();
        """
    }

    static let polyfillJS = serviceWorkerStubJS + "\n" + #"""
    // Argon compatibility layer (injected into a local copy of the
    // extension package at import time; the original is untouched).
    (function () {
      // 不用 strict mode：WebKit 的 chrome.* 物件可能 sealed，
      // strict 下補屬性賦值會拋 TypeError 中斷整個 polyfill
      // （fixture 實證 panel webNavigation 補完仍 missing）。
      // 非 strict 下賦值默默失效，後面的探針/取代邏輯接手。
      // WebKit background service worker 可能只有 browser、沒有
      // chrome alias（extension page 有）：先補 alias，否則 polyfill
      // 直接 return、擴充功能 background 用 chrome.* 立刻拋錯死亡
      // （fixture bgReadyAt 缺失、runtime.connect 斷開的根因）。
      try {
        if (typeof chrome === 'undefined'
            && typeof browser !== 'undefined' && browser.runtime) {
          globalThis.chrome = browser;
        }
      } catch (e) {}
      if (typeof chrome === 'undefined' || !chrome.runtime) return;
      if (chrome.__argonCompat) return;

      // WebKit 的 chrome.* 命名空間物件 sealed 且 prototype 也
      // 不可寫：instance 賦值、defineProperty、prototype 補屬性、
      // 合併副本取代 chrome[name] 全部實證無效（fixture 連三輪
      // 22/24：panel webNavigation missing、connectNative 仍走
      // 原生 port）。但 globalThis.chrome 本身 writable/
      // configurable（fixture descriptor 實證），所以把全域
      // chrome 換成 Proxy：讀取轉發原生（函數 bind 回原生
      // 物件、子物件遞迴包裝並快取），寫入存進 override 表，
      // 之後讀取優先回 override。補件與 wrapper 因此真的生效，
      // 原生 API 行為不變。安裝後探針驗證，Proxy invariant
      // 若不允許就還原原生 chrome 走舊路徑。
      (function installChromeProxy() {
        // 只在 background context 安裝 Proxy：panel/popup/options
        // 換掉全域 chrome 會讓 runtime.sendMessage/connect 路由
        // 失效（fixture 實證 reply=undefined、port disconnected）。
        // webNavigation 缺件拋錯發生在 background（2.0.12 實機），
        // panel 保持原生 chrome 不動。
        try {
          var pathname = (typeof location !== 'undefined'
            && location.pathname) || '';
          var manifest = (typeof __argonOriginalManifest !== 'undefined')
            ? __argonOriginalManifest : {};
          var pagePaths = [
            manifest.side_panel && manifest.side_panel.default_path,
            manifest.action && manifest.action.default_popup,
            manifest.browser_action
              && manifest.browser_action.default_popup,
            manifest.options_page,
            manifest.options_ui && manifest.options_ui.page
          ].filter(Boolean).map(function (path) {
            return '/' + String(path).replace(/^\//, '');
          });
          if (pagePaths.indexOf(pathname) >= 0) return;
        } catch (e) {}
        var nativeChrome = chrome;
        var namespaceProxies = {};
        // WebKit host 物件每次存取 chrome.runtime/webNavigation
        // 可能回傳新的 wrapper 物件：override 若綁在單一 wrapper
        // 身分上，下次存取就消失（fixture stage=done 但 panel
        // webNavigation 仍 missing）。命名空間 Proxy 以名稱快取
        // 保持身分穩定，原生屬性每次向 nativeChrome 重新解析
        // fresh wrapper，函數 bind 到 fresh 物件。
        function wrap(target, isChrome, provider) {
          if (!target || typeof target !== 'object'
              || Array.isArray(target)) return target;
          var overrides = {};
          var bound = {};
          var proxy = new Proxy(target, {
            get: function (t, prop) {
              if (Object.prototype.hasOwnProperty.call(overrides, prop)) {
                return overrides[prop];
              }
              var fresh = provider ? (provider() || t) : t;
              var value = Reflect.get(fresh, prop, fresh);
              // own property 若 non-configurable，Proxy invariant
              // 要求回傳原值：bind/wrap 都會拋 TypeError 中斷
              // polyfill（panel 與 background descriptor 可能不同）
              var ownDesc = Object.getOwnPropertyDescriptor(fresh, prop);
              if (ownDesc && !ownDesc.configurable
                  && (('value' in ownDesc && !ownDesc.writable)
                      || ('get' in ownDesc && !ownDesc.set))) {
                return value;
              }
              if (typeof value === 'function') {
                return value.bind(fresh);
              }
              // 只包裝 chrome 本身與 runtime/webNavigation 兩個
              // 需要 override 的命名空間；其他物件（tabs、storage、
              // event 物件等）回原生，避免 this brand check 失效
              // （fixture runtime.sendMessage/connect 因此失敗）。
              // runtime 不包裝：Proxy runtime 會讓
              // sendMessage/connect 訊息路由失效（fixture 實證
              // reply=undefined、port disconnected）。connectNative
              // 原生行為已是形狀正確的 port + 非同步斷開帶
              // port.error，不需 wrapper 攔截。
              if (isChrome && value && typeof value === 'object'
                  && prop === 'webNavigation') {
                if (!namespaceProxies[prop]) {
                  namespaceProxies[prop] = wrap(value, false,
                    function () {
                      return Reflect.get(nativeChrome, prop,
                                         nativeChrome);
                    });
                }
                return namespaceProxies[prop];
              }
              return value;
            },
            set: function (t, prop, value) {
              overrides[prop] = value;
              delete bound[prop];
              return true;
            },
            deleteProperty: function (t, prop) {
              delete overrides[prop];
              delete bound[prop];
              return true;
            },
            defineProperty: function (t, prop, descriptor) {
              if (descriptor && 'value' in descriptor) {
                overrides[prop] = descriptor.value;
                delete bound[prop];
                return true;
              }
              return Reflect.defineProperty(t, prop, descriptor);
            },
            has: function (t, prop) {
              return prop in overrides || prop in t;
            },
            ownKeys: function (t) {
              var keys = Reflect.ownKeys(t);
              Object.keys(overrides).forEach(function (k) {
                if (keys.indexOf(k) < 0) keys.push(k);
              });
              return keys;
            },
            getOwnPropertyDescriptor: function (t, prop) {
              if (Object.prototype.hasOwnProperty.call(overrides, prop)) {
                var nativeDesc =
                  Object.getOwnPropertyDescriptor(t, prop);
                if (nativeDesc && !nativeDesc.configurable
                    && !nativeDesc.writable && 'value' in nativeDesc) {
                  return nativeDesc;
                }
                return { value: overrides[prop], writable: true,
                         enumerable: true, configurable: true };
              }
              return Object.getOwnPropertyDescriptor(t, prop);
            }
          });
          return proxy;
        }
        var proxied = wrap(nativeChrome, true);
        try { globalThis.chrome = proxied; } catch (e) {}
        if (globalThis.chrome !== proxied) {
          try {
            Object.defineProperty(globalThis, 'chrome',
              { value: proxied, writable: true, configurable: true });
          } catch (e) {}
        }
        if (globalThis.chrome !== proxied) return;
        try {
          // 探針：Proxy invariant 不允許時讀取會拋 TypeError
          void chrome.runtime;
          void chrome.webNavigation;
          void chrome.runtime.connectNative;
        } catch (e) {
          try { globalThis.chrome = nativeChrome; } catch (_) {}
          return;
        }
        try {
          if (typeof browser !== 'undefined' && browser
              && browser !== proxied && browser.runtime) {
            globalThis.browser = proxied;
          }
        } catch (e) {}
      })();
      try { chrome.__argonCompat = true; } catch (e) {}
      globalThis.__argonStage = 'proxy';

      var BRIDGE_ID = 'com.wonteddiscovery.argon.bridge';

      // WebKit 的 chrome.* 命名空間物件可能 sealed：instance 賦值
      // 與 defineProperty 都默默/拋錯失效，chrome 本身也可能無法
      // 取代命名空間（fixture 22/24 實證：webNavigation 補完與
      // connectNative wrapper 都沒生效）。依序嘗試 instance 賦值、
      // instance defineProperty、prototype chain defineProperty；
      // 每步驗證讀回值，成功才算數。
      function setProp(obj, name, value) {
        if (!obj) return false;
        try { obj[name] = value; } catch (e) {}
        try { if (obj[name] === value) return true; } catch (e) {}
        try {
          Object.defineProperty(obj, name,
            { value: value, writable: true, configurable: true });
          if (obj[name] === value) return true;
        } catch (e) {}
        var proto = null;
        try { proto = Object.getPrototypeOf(obj); } catch (e) {}
        while (proto && proto !== Object.prototype) {
          try {
            Object.defineProperty(proto, name,
              { value: value, writable: true, configurable: true });
            if (obj[name] === value) return true;
          } catch (e) {}
          try { proto = Object.getPrototypeOf(proto); }
          catch (e) { break; }
        }
        return false;
      }
      function setRuntimeLastError(text) {
        if (text) {
          setProp(chrome.runtime, 'lastError', { message: text });
        } else {
          try { delete chrome.runtime.lastError; } catch (e) {}
          try {
            if (chrome.runtime.lastError) {
              setProp(chrome.runtime, 'lastError', undefined);
            }
          } catch (e) {}
        }
      }

      function lastErrorMessage() {
        try { return chrome.runtime.lastError && chrome.runtime.lastError.message; }
        catch (e) { return null; }
      }

      // One bridge round-trip. Resolves with the host reply object,
      // rejects with an Error carrying a Chrome-shaped message.
      function bridge(kind, payload) {
        return new Promise(function (resolve, reject) {
          var message = Object.assign({ kind: kind }, payload || {});
          try {
            chrome.runtime.sendNativeMessage(BRIDGE_ID, message, function (reply) {
              var err = lastErrorMessage();
              if (err) { reject(new Error(err)); return; }
              if (reply && reply.__argonError) {
                reject(new Error(reply.__argonError));
                return;
              }
              resolve(reply || {});
            });
          } catch (e) { reject(e); }
        });
      }

      // 心跳與錯誤回報：診斷要能分辨 compat 有沒有在 background
      // context 執行、background 死在哪個錯誤（2.0.11 實機診斷
      // 只有「背景內容載入失敗，因為發生錯誤」，無法定位）。
      try {
        bridge('diag.heartbeat', {
          ctx: (typeof location !== 'undefined' ? location.pathname : '?'),
          hasDocument: typeof document !== 'undefined',
          serviceWorker: typeof navigator !== 'undefined'
            ? typeof navigator.serviceWorker : 'no-navigator',
          compatVersion: 20
        }).catch(function () {});
        var reportError = function (kind, message) {
          bridge('diag.contextError', {
            ctx: (typeof location !== 'undefined'
              ? location.pathname : '?'),
            errorKind: kind,
            message: String(message || '').slice(0, 300)
          }).catch(function () {});
        };
        if (typeof addEventListener === 'function') {
          addEventListener('error', function (e) {
            reportError('error', (e && e.message)
              + (e && e.filename
                 ? ' @ ' + e.filename + ':' + e.lineno : ''));
          });
          addEventListener('unhandledrejection', function (e) {
            var r = e && e.reason;
            reportError('unhandledrejection',
              (r && r.message) ? r.message : String(r));
          });
        }
      } catch (e) {}

      // Chrome APIs accept an optional callback and also return a Promise.
      function dual(promise, callback) {
        if (typeof callback === 'function') {
          promise.then(function (value) { callback(value); },
                       function (err) {
                         // Surface through runtime.lastError like Chrome.
                         setRuntimeLastError(
                           String(err && err.message || err));
                         callback(undefined);
                         setRuntimeLastError(null);
                       });
          return undefined;
        }
        return promise;
      }

      // ---- Event push channel (connectNative port) ----
      var eventListeners = {};   // eventName -> [fn]
      var port = null;
      var portWanted = false;
      var reconnectTimer = null;

      function ensurePort() {
        portWanted = true;
        if (port) return;
        try {
          port = chrome.runtime.connectNative(BRIDGE_ID);
        } catch (e) { port = null; return; }
        if (!port || !port.onMessage || !port.onDisconnect) {
          port = null; return;
        }
        port.onMessage.addListener(function (msg) {
          if (!msg || !msg.event) return;
          var list = eventListeners[msg.event] || [];
          list.slice().forEach(function (fn) {
            try { fn.apply(null, msg.args || []); } catch (e) {}
          });
        });
        port.onDisconnect.addListener(function () {
          port = null;
          if (portWanted && !reconnectTimer) {
            reconnectTimer = setTimeout(function () {
              reconnectTimer = null;
              if (Object.keys(eventListeners).some(function (k) {
                    return eventListeners[k].length > 0; })) ensurePort();
            }, 1500);
          }
        });
        try { port.postMessage({ kind: 'port.hello' }); } catch (e) {}
      }

      function makeEvent(name) {
        return {
          addListener: function (fn) {
            (eventListeners[name] = eventListeners[name] || []).push(fn);
            ensurePort();
          },
          removeListener: function (fn) {
            var list = eventListeners[name] || [];
            var i = list.indexOf(fn);
            if (i >= 0) list.splice(i, 1);
          },
          hasListener: function (fn) {
            return (eventListeners[name] || []).indexOf(fn) >= 0;
          },
          hasListeners: function () {
            return (eventListeners[name] || []).length > 0;
          }
        };
      }

      function defineNamespace(name, impl) {
        if (chrome[name]) return false;
        return setProp(chrome, name, impl);
      }

      // Gap namespaces exist only in extension contexts (background,
      // panel, popup, options), never in content scripts, matching
      // Chrome's surface for feature detection.
      var inExtensionContext =
        (typeof location !== 'undefined'
          && /^(chrome|webkit)-extension:$/.test(location.protocol))
        || typeof importScripts === 'function'
        || (typeof ServiceWorkerGlobalScope !== 'undefined'
            && self instanceof ServiceWorkerGlobalScope);

      // navigator.serviceWorker stub（extension page 限定）：
      // WebKit extension page 沒有 navigator.serviceWorker，
      // 呼叫 register 會拋 TypeError 中斷啟動（2.0.9 實機證據）。
      // 只補形狀，不假裝真的 SW 在跑；panel 內嵌 iframe 由宿主
      // user script 注入同一份 stub（ExtensionCompat.serviceWorkerStubJS）。
      if (inExtensionContext && typeof navigator !== 'undefined'
          && !navigator.serviceWorker) {
        (function () {
          var listeners = {};
          function fakeWorker() {
            return { state: 'activated', scriptURL: '',
                     postMessage: function () {},
                     addEventListener: function () {},
                     removeEventListener: function () {} };
          }
          function fakeRegistration(scope) {
            return {
              scope: scope || location.href,
              active: fakeWorker(), installing: null, waiting: null,
              update: function () { return Promise.resolve(); },
              unregister: function () { return Promise.resolve(true); },
              addEventListener: function () {},
              removeEventListener: function () {},
              pushManager: {
                subscribe: function () {
                  return Promise.reject(new Error(
                    'Push messaging is not supported in Argon'));
                },
                getSubscription: function () {
                  return Promise.resolve(null);
                },
                permissionState: function () {
                  return Promise.resolve('denied');
                }
              }
            };
          }
          var sw = {
            register: function (script, options) {
              bridge('diag.swStub', {
                script: String(script || '').slice(0, 160)
              }).catch(function () {});
              return Promise.resolve(fakeRegistration(
                options && options.scope
                  ? String(options.scope) : location.href));
            },
            getRegistration: function () {
              return Promise.resolve(undefined);
            },
            getRegistrations: function () { return Promise.resolve([]); },
            ready: Promise.resolve(fakeRegistration()),
            controller: null,
            addEventListener: function (type, fn) {
              (listeners[type] = listeners[type] || []).push(fn);
            },
            removeEventListener: function () {},
            startMessages: function () {}
          };
          try {
            Object.defineProperty(navigator, 'serviceWorker',
              { value: sw, configurable: true });
          } catch (e) {
            try { navigator.serviceWorker = sw; } catch (_) {}
          }
          if (!navigator.serviceWorker) {
            bridge('diag.swStubFailed', {}).catch(function () {});
          }
        })();
      }

      // runtime.getManifest returns the author's original manifest,
      // not Argon's patched runtime copy.
      if (typeof __argonOriginalManifest !== 'undefined'
          && chrome.runtime.getManifest) {
        try {
          chrome.runtime.getManifest = function () {
            return JSON.parse(JSON.stringify(__argonOriginalManifest));
          };
        } catch (e) {}
      }

      globalThis.__argonStage = 'sidePanel';
      // ---- sidePanel: hosted in Argon's bottom drawer ----
      var panelOptions = { enabled: true };
      var panelBehavior = { openPanelOnActionClick: false };
      if (inExtensionContext) defineNamespace('sidePanel', {
        open: function (options, callback) {
          return dual(bridge('sidePanel.open', { options: options || {} })
            .then(function () { return undefined; }), callback);
        },
        setOptions: function (options, callback) {
          panelOptions = Object.assign({}, panelOptions, options || {});
          return dual(bridge('sidePanel.setOptions', { options: panelOptions })
            .then(function () { return undefined; }), callback);
        },
        getOptions: function (options, callback) {
          if (typeof options === 'function') { callback = options; options = {}; }
          return dual(bridge('sidePanel.getOptions', { options: options || {} })
            .then(function (r) { return r.options || panelOptions; }), callback);
        },
        setPanelBehavior: function (behavior, callback) {
          panelBehavior = Object.assign({}, panelBehavior, behavior || {});
          return dual(bridge('sidePanel.setBehavior', { behavior: panelBehavior })
            .then(function () { return undefined; }), callback);
        },
        getPanelBehavior: function (callback) {
          return dual(Promise.resolve(panelBehavior), callback);
        },
        onOpened: makeEvent('sidePanel.onOpened'),
        onClosed: makeEvent('sidePanel.onClosed')
      });

      // ---- tabGroups: mapped to Argon tab groups ----
      if (inExtensionContext) defineNamespace('tabGroups', {
        TAB_GROUP_ID_NONE: -1,
        query: function (queryInfo, callback) {
          return dual(bridge('tabGroups.query', { query: queryInfo || {} })
            .then(function (r) { return r.groups || []; }), callback);
        },
        get: function (groupId, callback) {
          return dual(bridge('tabGroups.get', { groupId: groupId })
            .then(function (r) { return r.group; }), callback);
        },
        update: function (groupId, updateProperties, callback) {
          return dual(bridge('tabGroups.update',
            { groupId: groupId, properties: updateProperties || {} })
            .then(function (r) { return r.group; }), callback);
        },
        move: function (groupId, moveProperties, callback) {
          return dual(Promise.reject(new Error(
            'tabGroups.move is not supported in Argon')), callback);
        },
        onCreated: makeEvent('tabGroups.onCreated'),
        onUpdated: makeEvent('tabGroups.onUpdated'),
        onRemoved: makeEvent('tabGroups.onRemoved'),
        onMoved: makeEvent('tabGroups.onMoved')
      });

      // The host cannot see Chrome tab ids, so tabs are identified to
      // it by descriptor {index, url, title} resolved through the
      // native tabs API.
      function tabDescriptor(tab) {
        if (!tab) return null;
        return { index: tab.index, url: tab.url || '',
                 title: tab.title || '' };
      }
      function resolveDescriptors(tabIds) {
        var ids = Array.isArray(tabIds) ? tabIds : [tabIds];
        return Promise.all(ids.map(function (id) {
          return Promise.resolve(chrome.tabs.get(id))
            .then(tabDescriptor)
            .catch(function () { return null; });
        })).then(function (list) {
          return list.filter(function (d) { return !!d; });
        });
      }

      // ---- tabs.group / ungroup + groupId merge ----
      if (chrome.tabs) {
        if (!chrome.tabs.group) {
          chrome.tabs.group = function (options, callback) {
            options = options || {};
            var p = resolveDescriptors(options.tabIds).then(function (tabs) {
              return bridge('tabs.group', {
                options: { groupId: options.groupId,
                           createProperties: options.createProperties },
                tabs: tabs
              });
            }).then(function (r) { return r.groupId; });
            return dual(p, callback);
          };
        }
        if (!chrome.tabs.ungroup) {
          chrome.tabs.ungroup = function (tabIds, callback) {
            var p = resolveDescriptors(tabIds).then(function (tabs) {
              return bridge('tabs.ungroup', { tabs: tabs });
            }).then(function () { return undefined; });
            return dual(p, callback);
          };
        }
        // WebKit tab objects have no groupId; merge it from the host
        // by tab index (single-window browser).
        function mergeGroupIds(tabs) {
          if (!tabs || !tabs.length) return Promise.resolve(tabs);
          return bridge('tabs.groupMap', {}).then(function (r) {
            var hostTabs = r.tabs || [];
            tabs.forEach(function (tab) {
              if (!tab) return;
              var match = hostTabs[tab.index];
              tab.groupId = match ? match.groupId : -1;
            });
            return tabs;
          }).catch(function () { return tabs; });
        }
        if (chrome.tabs.query) {
          var origQuery = chrome.tabs.query.bind(chrome.tabs);
          chrome.tabs.query = function (queryInfo, callback) {
            var p = Promise.resolve(origQuery(queryInfo)).then(mergeGroupIds);
            return dual(p, callback);
          };
        }
        if (chrome.tabs.get) {
          var origGet = chrome.tabs.get.bind(chrome.tabs);
          chrome.tabs.get = function (tabId, callback) {
            var p = Promise.resolve(origGet(tabId)).then(function (tab) {
              return mergeGroupIds([tab]).then(function () { return tab; });
            });
            return dual(p, callback);
          };
        }
      }

      // ---- debugger: CDP subset emulated by the host ----
      function resolveTarget(target) {
        target = target || {};
        if (target.tabId != null && chrome.tabs && chrome.tabs.get) {
          return Promise.resolve(chrome.tabs.get(target.tabId))
            .then(function (tab) {
              return { tab: tabDescriptor(tab) };
            })
            .catch(function () { return target; });
        }
        return Promise.resolve(target);
      }
      if (inExtensionContext) defineNamespace('debugger', {
        attach: function (target, requiredVersion, callback) {
          if (typeof requiredVersion === 'function') {
            callback = requiredVersion; requiredVersion = '1.3';
          }
          var p = resolveTarget(target).then(function (resolved) {
            return bridge('debugger.attach',
              { target: resolved, version: requiredVersion || '1.3' });
          }).then(function () { return undefined; });
          return dual(p, callback);
        },
        detach: function (target, callback) {
          var p = resolveTarget(target).then(function (resolved) {
            return bridge('debugger.detach', { target: resolved });
          }).then(function () { return undefined; });
          return dual(p, callback);
        },
        getTargets: function (callback) {
          var p = Promise.all([
            bridge('debugger.getTargets', {}),
            chrome.tabs && chrome.tabs.query
              ? Promise.resolve(chrome.tabs.query({})).catch(function () { return []; })
              : Promise.resolve([])
          ]).then(function (pair) {
            var targets = pair[0].targets || [];
            var tabs = pair[1] || [];
            targets.forEach(function (target) {
              var tab = tabs[target.index];
              if (tab && typeof tab.id === 'number') target.tabId = tab.id;
              delete target.index;
            });
            return targets;
          });
          return dual(p, callback);
        },
        sendCommand: function (target, method, commandParams, callback) {
          if (typeof commandParams === 'function') {
            callback = commandParams; commandParams = {};
          }
          var p = resolveTarget(target).then(function (resolved) {
            return bridge('debugger.sendCommand', {
              target: resolved, method: method, params: commandParams || {}
            });
          }).then(function (r) { return r.result; });
          return dual(p, callback);
        },
        onEvent: makeEvent('debugger.onEvent'),
        onDetach: makeEvent('debugger.onDetach')
      });

      // ---- contextMenus fallback (only if WebKit lacks it) ----
      if (inExtensionContext) defineNamespace('contextMenus', {
        create: function (createProperties, callback) {
          var id = createProperties && createProperties.id != null
            ? String(createProperties.id)
            : 'argon-menu-' + Math.random().toString(36).slice(2);
          var props = Object.assign({}, createProperties, { id: id });
          bridge('contextMenus.create', { properties: props })
            .then(function () { if (callback) callback(); },
                  function () { if (callback) callback(); });
          return id;
        },
        update: function (id, updateProperties, callback) {
          return dual(bridge('contextMenus.update',
            { id: String(id), properties: updateProperties || {} })
            .then(function () { return undefined; }), callback);
        },
        remove: function (menuItemId, callback) {
          return dual(bridge('contextMenus.remove', { id: String(menuItemId) })
            .then(function () { return undefined; }), callback);
        },
        removeAll: function (callback) {
          return dual(bridge('contextMenus.removeAll', {})
            .then(function () { return undefined; }), callback);
        },
        onClicked: makeEvent('contextMenus.onClicked')
      });

      // ---- management (minimal, own extension only) ----
      if (inExtensionContext) defineNamespace('management', {
        getSelf: function (callback) {
          return dual(bridge('management.getSelf', {})
            .then(function (r) { return r.info; }), callback);
        },
        get: function (id, callback) {
          return dual(bridge('management.get', { id: id })
            .then(function (r) { return r.info; }), callback);
        },
        getAll: function (callback) {
          return dual(bridge('management.getAll', {})
            .then(function (r) { return r.extensions || []; }), callback);
        },
        onInstalled: makeEvent('management.onInstalled'),
        onUninstalled: makeEvent('management.onUninstalled'),
        onEnabled: makeEvent('management.onEnabled'),
        onDisabled: makeEvent('management.onDisabled')
      });

      // ---- notifications: surfaced as Argon toasts ----
      if (inExtensionContext) defineNamespace('notifications', {
        create: function (notificationId, options, callback) {
          if (typeof notificationId === 'object') {
            callback = options; options = notificationId;
            notificationId = 'argon-' + Date.now();
          }
          return dual(bridge('notifications.create',
            { id: String(notificationId), options: options || {} })
            .then(function () { return String(notificationId); }), callback);
        },
        clear: function (notificationId, callback) {
          return dual(Promise.resolve(true), callback);
        },
        getAll: function (callback) {
          return dual(Promise.resolve({}), callback);
        },
        onClicked: makeEvent('notifications.onClicked'),
        onClosed: makeEvent('notifications.onClosed')
      });

      // ---- offscreen / identity: honest errors, never fake success ----
      if (inExtensionContext) defineNamespace('offscreen', {
        hasDocument: function (callback) {
          return dual(Promise.resolve(false), callback);
        },
        createDocument: function (options, callback) {
          return dual(Promise.reject(new Error(
            'offscreen documents are not supported in Argon')), callback);
        },
        closeDocument: function (callback) {
          return dual(Promise.resolve(undefined), callback);
        },
        Reason: { DOM_PARSER: 'DOM_PARSER', BLOBS: 'BLOBS',
                  IFRAME_SCRIPTING: 'IFRAME_SCRIPTING' }
      });
      if (inExtensionContext) defineNamespace('identity', {
        launchWebAuthFlow: function (details, callback) {
          return dual(Promise.reject(new Error(
            'identity.launchWebAuthFlow is not supported in Argon')), callback);
        },
        getAuthToken: function (details, callback) {
          if (typeof details === 'function') callback = details;
          return dual(Promise.reject(new Error(
            'identity.getAuthToken is not supported in Argon')), callback);
        },
        getRedirectURL: function (path) {
          return 'https://' + chrome.runtime.id + '.chromiumapp.org/' + (path || '');
        }
      });

      // ---- storage.session via host memory (shared across contexts) ----
      if (inExtensionContext && chrome.storage && !chrome.storage.session) {
        var sessionArea = {
          get: function (keys, callback) {
            if (typeof keys === 'function') { callback = keys; keys = null; }
            return dual(bridge('storage.session.get', { keys: keys })
              .then(function (r) { return r.items || {}; }), callback);
          },
          set: function (items, callback) {
            return dual(bridge('storage.session.set', { items: items || {} })
              .then(function () { return undefined; }), callback);
          },
          remove: function (keys, callback) {
            return dual(bridge('storage.session.remove', { keys: keys })
              .then(function () { return undefined; }), callback);
          },
          clear: function (callback) {
            return dual(bridge('storage.session.clear', {})
              .then(function () { return undefined; }), callback);
          },
          getBytesInUse: function (keys, callback) {
            if (typeof keys === 'function') callback = keys;
            return dual(Promise.resolve(0), callback);
          },
          setAccessLevel: function (options, callback) {
            return dual(Promise.resolve(undefined), callback);
          },
          onChanged: makeEvent('storage.session.onChanged')
        };
        try {
          Object.defineProperty(chrome.storage, 'session',
            { value: sessionArea, writable: true, configurable: true });
        } catch (e) {
          try { chrome.storage.session = sessionArea; } catch (_) {}
        }
      }

      // ---- permissions: compat permissions count as granted ----
      var COMPAT_PERMISSIONS = ['debugger', 'sidePanel', 'tabGroups',
        'management', 'notifications', 'offscreen', 'identity'];
      if (chrome.permissions) {
        if (chrome.permissions.contains) {
          var origContains = chrome.permissions.contains.bind(chrome.permissions);
          chrome.permissions.contains = function (permissions, callback) {
            // 相容層權限在 patch 時已從 manifest 移除、WebKit 不會
            // 授權；查詢時先剝掉（視為已授予），其餘才問原生。
            // 混合查詢（debugger+tabs）或帶 origins 也要正確，
            // 不能整包丟原生回 false。
            var requested = (permissions && permissions.permissions) || [];
            var rest = requested.filter(function (p) {
              return COMPAT_PERMISSIONS.indexOf(p) < 0;
            });
            var origins = (permissions && permissions.origins) || [];
            if (rest.length === 0 && origins.length === 0) {
              return dual(Promise.resolve(true), callback);
            }
            var next = {};
            if (rest.length) next.permissions = rest;
            if (origins.length) next.origins = origins;
            var p;
            try {
              p = Promise.resolve(origContains(next));
            } catch (e) {
              p = Promise.reject(e);
            }
            return dual(p, callback);
          };
        }
        if (chrome.permissions.getAll) {
          var origGetAll = chrome.permissions.getAll.bind(chrome.permissions);
          chrome.permissions.getAll = function (callback) {
            var p = Promise.resolve(origGetAll()).then(function (all) {
              all = all || { permissions: [], origins: [] };
              all.permissions = all.permissions || [];
              // 只補 manifest 真的要求過的相容層權限，不亂塞
              var wanted = [];
              try {
                var m = __argonOriginalManifest || {};
                wanted = (m.permissions || [])
                  .concat(m.optional_permissions || []);
              } catch (e) {}
              COMPAT_PERMISSIONS.forEach(function (p) {
                if (wanted.indexOf(p) >= 0
                    && all.permissions.indexOf(p) < 0) {
                  all.permissions.push(p);
                }
              });
              return all;
            });
            return dual(p, callback);
          };
        }
        if (chrome.permissions.request) {
          var origRequest = chrome.permissions.request.bind(chrome.permissions);
          chrome.permissions.request = function (permissions, callback) {
            var requested = (permissions && permissions.permissions) || [];
            var rest = requested.filter(function (p) {
              return COMPAT_PERMISSIONS.indexOf(p) < 0;
            });
            if (rest.length === 0 &&
                !(permissions && permissions.origins &&
                  permissions.origins.length)) {
              return dual(Promise.resolve(true), callback);
            }
            var next = Object.assign({}, permissions, { permissions: rest });
            return dual(Promise.resolve(origRequest(next)), callback);
          };
        }
      }

      // ---- runtime.getPlatformInfo fallback ----
      if (chrome.runtime && !chrome.runtime.getPlatformInfo) {
        chrome.runtime.getPlatformInfo = function (callback) {
          return dual(Promise.resolve(
            { os: 'mac', arch: 'arm64', nacl_arch: 'arm' }), callback);
        };
      }

      // ---- action.openPopup fallback ----
      if (chrome.action && !chrome.action.openPopup) {
        chrome.action.openPopup = function (options, callback) {
          if (typeof options === 'function') callback = options;
          return dual(bridge('action.openPopup', {})
            .then(function () { return undefined; }), callback);
        };
      }

      globalThis.__argonStage = 'connectNative';
      // ---- connectNative / sendNativeMessage（非 bridge host）----
      // iPhone 上沒有桌面 native messaging host。Chrome 行為是回傳
      // 形狀正確的 port、稍後非同步 onDisconnect 並在 callback 期間
      // 設 runtime.lastError；同步拋錯會打斷擴充功能初始化與其
      // fallback 邏輯（2.0.12 實機：Muse panel 反覆連
      // com.meta.muse.endo 並顯示「無法連結」）。不偽造已連上，
      // 不偽造登入/配對成功；斷開原因老實寫進 lastError。
      function unavailableNativePort(host) {
        var messageListeners = [];
        var disconnectListeners = [];
        var disconnected = false;
        var port = {
          name: String(host || ''),
          error: null,
          onMessage: {
            addListener: function (fn) { messageListeners.push(fn); },
            removeListener: function (fn) {
              var i = messageListeners.indexOf(fn);
              if (i >= 0) messageListeners.splice(i, 1);
            },
            hasListener: function (fn) {
              return messageListeners.indexOf(fn) >= 0;
            },
            hasListeners: function () { return messageListeners.length > 0; }
          },
          onDisconnect: {
            addListener: function (fn) { disconnectListeners.push(fn); },
            removeListener: function (fn) {
              var i = disconnectListeners.indexOf(fn);
              if (i >= 0) disconnectListeners.splice(i, 1);
            },
            hasListener: function (fn) {
              return disconnectListeners.indexOf(fn) >= 0;
            },
            hasListeners: function () {
              return disconnectListeners.length > 0;
            }
          },
          postMessage: function () {
            if (disconnected) {
              throw new Error(
                'Attempting to use a disconnected port object');
            }
          },
          disconnect: function () { disconnected = true; }
        };
        setTimeout(function () {
          if (disconnected) return;
          disconnected = true;
          var text = 'Specified native messaging host not found.';
          port.error = { message: text };
          setRuntimeLastError(text);
          disconnectListeners.slice().forEach(function (fn) {
            try { fn(port); } catch (e) {}
          });
          setRuntimeLastError(null);
        }, 300);
        return port;
      }
      if (inExtensionContext && chrome.runtime) {
        var origRuntime = chrome.runtime;
        var origConnectNative = chrome.runtime.connectNative
          ? chrome.runtime.connectNative.bind(chrome.runtime) : null;
        var connectNativeWrapper = function (host) {
          if (host === BRIDGE_ID && origConnectNative) {
            return origConnectNative(host);
          }
          bridge('diag.nativeHost', { host: String(host || '') })
            .catch(function () {});
          return unavailableNativePort(host);
        };
        var origSendNative = chrome.runtime.sendNativeMessage
          ? chrome.runtime.sendNativeMessage.bind(chrome.runtime) : null;
        var sendNativeWrapper = function (host, message, callback) {
          if (host === BRIDGE_ID && origSendNative) {
            return origSendNative(host, message, callback);
          }
          bridge('diag.nativeHost', { host: String(host || '') })
            .catch(function () {});
          return dual(Promise.reject(new Error(
            'Specified native messaging host not found.')), callback);
        };
        setProp(chrome.runtime, 'connectNative', connectNativeWrapper);
        setProp(chrome.runtime, 'sendNativeMessage', sendNativeWrapper);
        // 不做 prototype shadow 取代 chrome.runtime：shadow 物件
        // 會讓 sendMessage/connect 的 this 不是原生 runtime，
        // 訊息路由失效（fixture reply=undefined、connect 回
        // undefined）。wrapper 裝不上時用原生 connectNative
        // 行為（形狀正確的 port + 非同步斷開帶 port.error）。
      }

      globalThis.__argonStage = 'defensive';
      // ---- 防禦性補齊缺件（不拋錯打斷初始化）----
      // WebKit 的 chrome.* 表面不完整：2.0.12 實機 Muse background
      // 死在 chrome.webNavigation.onCreatedNavigationTarget
      // undefined。原則：原生有的用原生；缺的事件補 registry
      // （宿主經 bridge port 推播合成事件）；缺的方法回 Chrome
      // 形狀錯誤或無害預設值，絕不假裝功能成功。
      function ensureEvent(ns, name, eventName) {
        if (!ns) return;
        // 只補完全缺席的事件。原生事件物件存在就絕不取代：
        // Proxy override 一旦蓋掉 runtime.onMessage/onConnect，
        // background listener 會註冊進我們的 registry 而收不到
        // 原生訊息（fixture sendMessage/connect 因此失敗）。
        if (!ns[name]) {
          setProp(ns, name, makeEvent(eventName || name));
        }
      }
      function ensureEvents(ns, prefix, names) {
        names.forEach(function (name) {
          ensureEvent(ns, name, prefix + '.' + name);
        });
      }
      function unsupported(name) {
        return function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.reject(new Error(
            name + ' is not supported in Argon')),
            typeof callback === 'function' ? callback : undefined);
        };
      }
      function ensureMethod(ns, name, impl) {
        if (ns && typeof ns[name] !== 'function') {
          setProp(ns, name, impl);
        }
      }
      function ensureNamespace(name, impl) {
        if (!chrome[name]) {
          defineNamespace(name, impl);
          return chrome[name];
        }
        // 原生命名空間可能 sealed，chrome 上的命名空間屬性也
        // 可能不可取代（合併副本取代法 fixture 實證無效）。
        // 直接回傳原生物件，缺件由 ensureEvent/ensureMethod 的
        // setProp 經 prototype chain 補上並驗證讀回。
        return chrome[name];
      }
      if (inExtensionContext) {
        // webNavigation：事件全補齊；宿主合成推播分頁導航事件
        var webNav = ensureNamespace('webNavigation', {});
        ensureEvents(webNav, 'webNavigation', [
          'onBeforeNavigate', 'onCommitted', 'onDOMContentLoaded',
          'onCompleted', 'onErrorOccurred', 'onCreatedNavigationTarget',
          'onReferenceFragmentUpdated', 'onTabReplaced',
          'onHistoryStateUpdated']);
        ensureMethod(webNav, 'getAllFrames',
          unsupported('webNavigation.getAllFrames'));
        ensureMethod(webNav, 'getFrame',
          unsupported('webNavigation.getFrame'));

        // tabs / windows / runtime 事件
        if (chrome.tabs) ensureEvents(chrome.tabs, 'tabs', [
          'onCreated', 'onUpdated', 'onRemoved', 'onActivated',
          'onMoved', 'onAttached', 'onDetached', 'onReplaced',
          'onHighlighted', 'onZoomChanged']);
        var win = ensureNamespace('windows', {
          WINDOW_ID_NONE: -2, WINDOW_ID_CURRENT: -1
        });
        ensureEvents(win, 'windows', [
          'onCreated', 'onRemoved', 'onFocusChanged', 'onBoundsChanged']);
        var fakeWindow = { id: 1, focused: true, type: 'normal',
          state: 'normal', incognito: false, alwaysOnTop: false };
        ['getCurrent', 'getLastFocused', 'get'].forEach(function (name) {
          ensureMethod(win, name, function () {
            var callback = arguments[arguments.length - 1];
            return dual(Promise.resolve(
              Object.assign({}, fakeWindow)),
              typeof callback === 'function' ? callback : undefined);
          });
        });
        ensureMethod(win, 'getAll', function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.resolve([Object.assign({}, fakeWindow)]),
            typeof callback === 'function' ? callback : undefined);
        });
        ['create', 'update', 'remove'].forEach(function (name) {
          ensureMethod(win, name, unsupported('windows.' + name));
        });
        ensureEvents(chrome.runtime, 'runtime', [
          'onInstalled', 'onStartup', 'onSuspend', 'onSuspendCanceled',
          'onUpdateAvailable', 'onBrowserUpdateAvailable',
          'onRestartRequired', 'onConnect', 'onConnectExternal',
          'onMessage', 'onMessageExternal']);
        ensureMethod(chrome.runtime, 'getContexts',
          unsupported('runtime.getContexts'));
        ensureMethod(chrome.runtime, 'openOptionsPage',
          unsupported('runtime.openOptionsPage'));
        ensureMethod(chrome.runtime, 'reload', function () {});
        ensureMethod(chrome.runtime, 'requestUpdateCheck', function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.resolve({ status: 'no_update' }),
            typeof callback === 'function' ? callback : undefined);
        });
        ensureMethod(chrome.runtime, 'setUninstallURL', function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.resolve(undefined),
            typeof callback === 'function' ? callback : undefined);
        });

        // alarms / storage / scripting / declarativeNetRequest
        var alarms = ensureNamespace('alarms', {});
        ensureEvent(alarms, 'onAlarm', 'alarms.onAlarm');
        ['create', 'get', 'getAll', 'clear', 'clearAll']
          .forEach(function (name) {
            ensureMethod(alarms, name, unsupported('alarms.' + name));
          });
        if (chrome.storage) {
          ensureEvent(chrome.storage, 'onChanged', 'storage.onChanged');
          ['local', 'sync', 'managed', 'session'].forEach(function (area) {
            if (chrome.storage[area]) {
              ensureEvent(chrome.storage[area], 'onChanged',
                'storage.' + area + '.onChanged');
            }
          });
        }
        var scripting = ensureNamespace('scripting', {});
        ['executeScript', 'insertCSS', 'removeCSS',
         'registerContentScripts', 'getRegisteredContentScripts',
         'unregisterContentScripts', 'updateContentScripts']
          .forEach(function (name) {
            ensureMethod(scripting, name,
              unsupported('scripting.' + name));
          });
        var dnr = ensureNamespace('declarativeNetRequest', {});
        ensureEvent(dnr, 'onRuleMatchedDebug',
          'declarativeNetRequest.onRuleMatchedDebug');
        ['getDynamicRules', 'getSessionRules', 'getEnabledRulesets']
          .forEach(function (name) {
            ensureMethod(dnr, name, function () {
              var callback = arguments[arguments.length - 1];
              return dual(Promise.resolve([]),
                typeof callback === 'function' ? callback : undefined);
            });
          });
        ['updateDynamicRules', 'updateSessionRules',
         'updateEnabledRulesets', 'setExtensionActionOptions',
         'getAvailableStaticRuleCount', 'getMatchedRules',
         'testMatchOutcome'].forEach(function (name) {
            ensureMethod(dnr, name,
              unsupported('declarativeNetRequest.' + name));
          });

        // contextMenus / action / commands
        if (chrome.contextMenus) {
          ensureEvent(chrome.contextMenus, 'onClicked',
            'contextMenus.onClicked');
        }
        var action = ensureNamespace('action', {});
        ensureEvent(action, 'onClicked', 'action.onClicked');
        ['setIcon', 'setBadgeText', 'setBadgeBackgroundColor',
         'setBadgeTextColor', 'setTitle', 'setPopup', 'enable',
         'disable'].forEach(function (name) {
            ensureMethod(action, name, function () {
              var callback = arguments[arguments.length - 1];
              return dual(Promise.resolve(undefined),
                typeof callback === 'function' ? callback : undefined);
            });
          });
        ensureMethod(action, 'getBadgeText', function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.resolve(''),
            typeof callback === 'function' ? callback : undefined);
        });
        ensureMethod(action, 'isEnabled', function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.resolve(true),
            typeof callback === 'function' ? callback : undefined);
        });
        if (!chrome.browserAction) {
          setProp(chrome, 'browserAction', action);
        }
        var commands = ensureNamespace('commands', {});
        ensureEvent(commands, 'onCommand', 'commands.onCommand');
        ensureMethod(commands, 'getAll', function () {
          var callback = arguments[arguments.length - 1];
          return dual(Promise.resolve([]),
            typeof callback === 'function' ? callback : undefined);
        });

        // 其他常見命名空間：事件 registry＋誠實錯誤方法
        var generic = {
          cookies: { events: ['onChanged'],
            methods: ['get', 'getAll', 'set', 'remove',
                      'getAllCookieStores'] },
          downloads: { events: ['onCreated', 'onChanged',
                                 'onDeterminingFilename', 'onErased'],
            methods: ['download', 'search', 'pause', 'resume',
                      'cancel', 'erase', 'open', 'show'] },
          history: { events: ['onVisited', 'onVisitRemoved'],
            methods: ['search', 'getVisits', 'addUrl', 'deleteUrl',
                      'deleteRange', 'deleteAll'] },
          bookmarks: { events: ['onCreated', 'onRemoved', 'onChanged',
                                 'onMoved', 'onChildrenReordered',
                                 'onImportBegan', 'onImportEnded'],
            methods: ['get', 'getChildren', 'getRecent', 'getTree',
                      'getSubTree', 'search', 'create', 'move',
                      'update', 'remove', 'removeTree'] },
          sessions: { events: ['onChanged'],
            methods: ['getRecentlyClosed', 'getDevices', 'restore'] },
          idle: { events: ['onStateChanged'], methods: [] },
          webRequest: { events: ['onBeforeRequest', 'onBeforeSendHeaders',
                                 'onSendHeaders', 'onHeadersReceived',
                                 'onAuthRequired', 'onResponseStarted',
                                 'onBeforeRedirect', 'onCompleted',
                                 'onErrorOccurred'],
            methods: ['handlerBehaviorChanged'] },
          search: { events: [], methods: ['query'] },
          topSites: { events: [], methods: ['get'] }
        };
        Object.keys(generic).forEach(function (name) {
          var ns = ensureNamespace(name, {});
          ensureEvents(ns, name, generic[name].events);
          generic[name].methods.forEach(function (method) {
            ensureMethod(ns, method, unsupported(name + '.' + method));
          });
        });
        if (chrome.idle) {
          ensureMethod(chrome.idle, 'queryState', function () {
            var callback = arguments[arguments.length - 1];
            return dual(Promise.resolve('active'),
              typeof callback === 'function' ? callback : undefined);
          });
          ensureMethod(chrome.idle, 'setDetectionInterval', function () {});
        }
        if (!chrome.i18n) {
          defineNamespace('i18n', {
            getMessage: function () { return ''; },
            getUILanguage: function () {
              return (typeof navigator !== 'undefined'
                && navigator.language) || 'en';
            },
            getAcceptLanguages: function (callback) {
              return dual(Promise.resolve(
                [chrome.i18n.getUILanguage()]), callback);
            },
            detectLanguage: unsupported('i18n.detectLanguage')
          });
        }
      }
      globalThis.__argonStage = 'done';
    })();
    """#
}
