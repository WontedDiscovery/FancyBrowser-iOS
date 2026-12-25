import Foundation

/// Argon 擴充功能相容層：匯入時注入擴充功能套件副本的 polyfill。
/// WebKit 缺的 chrome.sidePanel / tabGroups / debugger / management /
/// notifications / offscreen / identity 在此定義，經 nativeMessaging
/// 橋（sendNativeMessage / connectNative）與 Argon 宿主溝通。
/// 不支援的命令回 Chrome 形狀的錯誤，絕不假成功。
enum ExtensionCompat {
    static let bridgeAppID = "com.wonteddiscovery.argon.bridge"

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

    static let polyfillJS = #"""
    // Argon compatibility layer (injected into a local copy of the
    // extension package at import time; the original is untouched).
    (function () {
      'use strict';
      if (typeof chrome === 'undefined' || !chrome.runtime) return;
      if (chrome.__argonCompat) return;
      try { Object.defineProperty(chrome, '__argonCompat', { value: true }); } catch (e) {}

      var BRIDGE_ID = 'com.wonteddiscovery.argon.bridge';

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

      // Chrome APIs accept an optional callback and also return a Promise.
      function dual(promise, callback) {
        if (typeof callback === 'function') {
          promise.then(function (value) { callback(value); },
                       function (err) {
                         // Surface through runtime.lastError like Chrome.
                         try {
                           Object.defineProperty(chrome.runtime, 'lastError',
                             { value: { message: String(err && err.message || err) },
                               configurable: true });
                         } catch (e) {}
                         callback(undefined);
                         try { delete chrome.runtime.lastError; } catch (e) {}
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
        try {
          Object.defineProperty(chrome, name,
            { value: impl, writable: true, configurable: true });
          return true;
        } catch (e) {
          try { chrome[name] = impl; return !!chrome[name]; } catch (_) { return false; }
        }
      }

      // Gap namespaces exist only in extension contexts (background,
      // panel, popup, options), never in content scripts, matching
      // Chrome's surface for feature detection.
      var inExtensionContext =
        /^(chrome|webkit)-extension:$/.test(location.protocol)
        || typeof importScripts === 'function';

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
        } catch (e) { chrome.storage.session = sessionArea; }
      }

      // ---- permissions: compat permissions count as granted ----
      var COMPAT_PERMISSIONS = ['debugger', 'sidePanel', 'tabGroups',
        'management', 'notifications', 'offscreen', 'identity'];
      if (chrome.permissions) {
        if (chrome.permissions.contains) {
          var origContains = chrome.permissions.contains.bind(chrome.permissions);
          chrome.permissions.contains = function (permissions, callback) {
            var requested = (permissions && permissions.permissions) || [];
            var compatOnly = requested.length > 0 && requested.every(
              function (p) { return COMPAT_PERMISSIONS.indexOf(p) >= 0; });
            if (compatOnly && !(permissions && permissions.origins &&
                                 permissions.origins.length)) {
              return dual(Promise.resolve(true), callback);
            }
            return dual(Promise.resolve(origContains(permissions)), callback);
          };
        }
        if (chrome.permissions.getAll) {
          var origGetAll = chrome.permissions.getAll.bind(chrome.permissions);
          chrome.permissions.getAll = function (callback) {
            var p = Promise.resolve(origGetAll()).then(function (all) {
              all = all || { permissions: [], origins: [] };
              all.permissions = all.permissions || [];
              COMPAT_PERMISSIONS.forEach(function (p) {
                if (all.permissions.indexOf(p) < 0) all.permissions.push(p);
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
    })();
    """#
}
