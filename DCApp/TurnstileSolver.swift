import Foundation
import UIKit
import Security
import SwiftUI
import WebKit

/// Cloudflare Turnstile 확인을 2captcha로 풀기
@MainActor
enum Turnstile2Captcha {
    static let changed = Notification.Name("DCTurnstileSolverChanged")
    private static let service = "DCApp.machuplugin001" + Profile.keychainSuffix
    private static let account = "apiKey"
    private static let autoKey = "machuplugin001Turnstile"
    private static var cachedKey: String?
    private static var loaded = false

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static var apiKey: String {
        if !loaded {
            loaded = true
            switch KeychainItem.read(query) {
            case .found(let data): cachedKey = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            default:
                // 예전 2captcha 테스트 버전이 저장해 둔 키가 있으면 옮겨옴
                let legacy: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                             kSecAttrService as String: "DCApp.twocaptcha" + Profile.keychainSuffix,
                                             kSecAttrAccount as String: account]
                if case .found(let old) = KeychainItem.read(legacy),
                   let k = String(data: old, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty {
                    if KeychainItem.write(query, Data(k.utf8), accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly) {
                        SecItemDelete(legacy as CFDictionary)
                        cachedKey = k
                    }
                }
            }
        }
        return cachedKey ?? ""
    }

    static var hasKey: Bool { !apiKey.isEmpty }

    private static var autoEnabled: Bool {
        Profile.defaults.object(forKey: autoKey) as? Bool ?? true
    }

    static var isAvailable: Bool { autoEnabled && hasKey }

    @discardableResult
    static func saveKey(_ raw: String) -> Bool {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return clearKey() }
        let ok = KeychainItem.write(query, Data(key.utf8), accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        if ok {
            cachedKey = key
            loaded = true
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return ok
    }

    @discardableResult
    static func clearKey() -> Bool {
        let ok = KeychainItem.write(query, nil, accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly)
        if ok {
            cachedKey = ""
            loaded = true
            NotificationCenter.default.post(name: changed, object: nil)
        }
        return ok
    }

    static func setAuto(_ on: Bool) {
        Profile.defaults.set(on, forKey: autoKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()
    private static let endpoint = "https://2captcha.com"

    private static func formEncode(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    private static func encodeForm(_ params: [String: String]) -> Data? {
        params.map { "\(formEncode($0.key))=\(formEncode($0.value))" }.joined(separator: "&").data(using: .utf8)
    }

    private static func parseJSON(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func inRequest(_ params: [String: String]) async -> String? {
        guard let url = URL(string: "\(endpoint)/in.php"), let body = encodeForm(params) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = body
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = parseJSON(data) else { return nil }
        let status = (json["status"] as? NSNumber)?.intValue ?? Int((json["status"] as? String) ?? "") ?? 0
        guard status == 1 else { return nil }
        if let id = json["request"] as? String, !id.isEmpty { return id }
        if let id = json["request"] as? NSNumber { return id.stringValue }
        return nil
    }

    private static func getResult(id: String, key: String) async -> (ready: Bool, value: String?) {
        var comps = URLComponents(string: "\(endpoint)/res.php")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "action", value: "get"),
            URLQueryItem(name: "id", value: id),
            URLQueryItem(name: "json", value: "1")
        ]
        guard let url = comps?.url else { return (false, nil) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = parseJSON(data) else { return (false, nil) }
        let status = (json["status"] as? NSNumber)?.intValue ?? Int((json["status"] as? String) ?? "") ?? 0
        let value = json["request"] as? String ?? ""
        if status == 1 { return (true, value) }
        if value == "CAPCHA_NOT_READY" { return (false, nil) }
        return (true, nil)
    }

    static func solve(sitekey: String, pageURL: String, action: String, cdata: String, userAgent: String = "", timeout: TimeInterval = 150) async -> String? {
        let key = apiKey
        guard !key.isEmpty else { return nil }
        var params: [String: String] = [
            "key": key,
            "method": "turnstile",
            "sitekey": sitekey,
            "pageurl": pageURL,
            "json": "1"
        ]
        if !action.isEmpty { params["action"] = action }
        if !cdata.isEmpty { params["data"] = cdata }
        if !userAgent.isEmpty { params["userAgent"] = userAgent }
        guard let id = await inRequest(params) else { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        try? await Task.sleep(for: .seconds(4))
        while Date() < deadline {
            if Task.isCancelled { return nil }
            let r = await getResult(id: id, key: key)
            if r.ready {
                guard let raw = r.value, !raw.isEmpty else { return nil }
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if t.hasPrefix("{"), let d = t.data(using: .utf8), let obj = parseJSON(d),
                   let tok = obj["token"] as? String, !tok.isEmpty { return tok }
                return raw
            }
            try? await Task.sleep(for: .seconds(5))
        }
        return nil
    }

    static func balance() async -> String? {
        let key = apiKey
        guard !key.isEmpty else { return nil }
        var comps = URLComponents(string: "\(endpoint)/res.php")
        comps?.queryItems = [
            URLQueryItem(name: "key", value: key),
            URLQueryItem(name: "action", value: "getbalance"),
            URLQueryItem(name: "json", value: "1")
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        guard let (data, response) = try? await session.data(for: req),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = parseJSON(data) else { return nil }
        let status = (json["status"] as? NSNumber)?.intValue ?? Int((json["status"] as? String) ?? "") ?? 0
        guard status == 1 else { return nil }
        if let b = json["request"] as? String { return b }
        if let b = json["request"] as? NSNumber { return b.stringValue }
        return nil
    }

    static func handleMessage(type: String, body: [String: Any], message: WKScriptMessage, model: WebViewModel) {
        let origin = message.frameInfo.securityOrigin
        guard message.webView === model.webView, message.frameInfo.isMainFrame,
              origin.protocol == "https", origin.port == 0 || origin.port == 443,
              ["gall.dcinside.com", "m.dcinside.com"].contains(origin.host),
              let id = body["id"] as? String, !id.isEmpty, id.count <= 64,
              let sitekey = body["sitekey"] as? String, sitekey.count >= 10, sitekey.count <= 128,
              sitekey.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }),
              let raw = body["url"] as? String, let page = URL(string: raw),
              page.scheme == "https", page.host == origin.host else { return }
        let action = String((body["action"] as? String ?? "comment").prefix(40))
        let cdata = String((body["cdata"] as? String ?? "").prefix(500))
        let ua = String((body["ua"] as? String ?? "").prefix(300))
        model.machuplugin001ExtendWait()
        guard isAvailable else {
            Task {
                _ = try? await model.webView.callAsyncJavaScript(
                    "return window.machuplugin001TSResult ? window.machuplugin001TSResult(id, '', 'off') : false;",
                    arguments: ["id": id, "token": "", "why": "off"], contentWorld: .page)
            }
            return
        }
        model.showToast("2captcha로 Cloudflare 확인을 푸는 중이에요…", seconds: 3)
        Task { [weak model] in
            let token = await solve(sitekey: sitekey, pageURL: page.absoluteString, action: action, cdata: cdata, userAgent: ua)
            guard let model else { return }
            let result = try? await model.webView.callAsyncJavaScript(
                "return window.machuplugin001TSResult ? window.machuplugin001TSResult(id, token, why) : false;",
                arguments: ["id": id, "token": token ?? "", "why": token == nil ? "fail" : ""], contentWorld: .page)
            if (result as? Bool) == true {
                if token != nil {
                    model.machuplugin001ExtendWait()
                    model.showToast("2captcha가 Cloudflare 확인을 풀었어요")
                } else {
                    model.showToast("2captcha로 Cloudflare 확인을 풀지 못했어요. 잠시 뒤 다시 시도해 주세요", seconds: 4)
                }
            }
        }
    }
}

extension machuplugin001 {
    static var turnstileActive: Bool { Turnstile2Captcha.isAvailable }
    static var turnstileEarlyConfigJSON: String {
        "{\"machuplugin001Turnstile\":\(turnstileActive ? "true" : "false")}"
    }
    static var turnstileScript: String { TurnstileSolverScript.script }
    static var turnstileFrameScript: String { TurnstileFrameScript.script }
    static func handleTurnstileMessage(type: String, body: [String: Any], message: WKScriptMessage, model: WebViewModel) {
        Turnstile2Captcha.handleMessage(type: type, body: body, message: message, model: model)
    }
}

enum TurnstileSolverScript {
    static let script = #"""
(function () {
  'use strict';
  if (window.machuplugin001TS) return;
  var host = (location.hostname || '').toLowerCase();
  var isGall = host === 'gall.dcinside.com', isMobile = host === 'm.dcinside.com';
  if (!isGall && !isMobile) return;
  if (isGall) { if (!/\/board\/(view|write|modify)\/?$/.test(location.pathname)) return; }
  else if (!/^\/(write|writemini|writepr|board|mini|person)\b/.test(location.pathname)) return;
  var early = window.__DCAPP_EARLY__ || {};
  var solverOn = early.machuplugin001Turnstile === true;
  window.__machuplugin001SolverOn = solverOn;
  window.machuplugin001TS = true;

  var seq = 0, widgets = {}, byClient = {};

  // 댓글·글 등록을 실제로 시도했을 때만 처리: 먼저 체크박스 직접 클릭 → 실패 시 2captcha → 실패 시 사용자 직접 클릭
  var solveWantedUntil = 0, directSeq = 0, directClickMs = 3500, origResetRef = null;
  function clearDirect(rec) {
    if (rec.directTimer) { clearTimeout(rec.directTimer); rec.directTimer = null; }
    if (rec.directResend) { clearTimeout(rec.directResend); rec.directResend = null; }
    if (rec.directResend2) { clearTimeout(rec.directResend2); rec.directResend2 = null; }
  }
  function tellFramesClick(id, ms) {
    var msg = { type: '__machuplugin001DirectClick', id: id, ms: ms }, w = null;
    try {
      for (var i = 0; i < window.frames.length; i++) { w = window.frames[i]; try { w.postMessage(msg, '*'); } catch (e) {} }
    } catch (e) {}
    try {
      document.querySelectorAll('iframe').forEach(function (f) { if (f.contentWindow && f.contentWindow !== w) { try { f.contentWindow.postMessage(msg, '*'); } catch (e) {} } });
    } catch (e) {}
  }
  window.__machuplugin001MarkSubmit = function () { window.__machuplugin001TSIntent = Date.now(); };
  function submitIntent() {
    var t = Number(window.__machuplugin001TSIntent || 0);
    return t > 0 && Date.now() - t < 30000;
  }
  function startDirectAttempt(rec) {
    if (!rec || rec.directTimer || rec.solving || rec.solvedToken || rec.realResponse) return;
    clearDirect(rec);
    solveWantedUntil = 0;
    var id = ++directSeq;
    tellFramesClick(id, directClickMs);
    rec.directResend = setTimeout(function () {
      rec.directResend = null;
      if (rec.directTimer && !rec.realResponse && !rec.solving && !rec.solvedToken) tellFramesClick(id, directClickMs);
    }, 450);
    rec.directResend2 = setTimeout(function () {
      rec.directResend2 = null;
      if (rec.directTimer && !rec.realResponse && !rec.solving && !rec.solvedToken) tellFramesClick(id, directClickMs);
    }, 1000);
    rec.directTimer = setTimeout(function () {
      rec.directTimer = null;
      if (rec.solving || rec.solvedToken || rec.realResponse) return;
      scheduleFallback(rec);      // 직접 클릭이 통과하지 못하면 2captcha
    }, directClickMs);
  }
  window.__machuplugin001RequestSolve = function () {
    if (!solverOn) return false;
    window.__machuplugin001TSIntent = Date.now();
    var any = false;
    for (var id in widgets) {
      var w = widgets[id];
      if (w && w.interactive && !w.solvedToken && !w.solving && !w.realResponse) { startDirectAttempt(w); any = true; }
    }
    solveWantedUntil = any ? 0 : Date.now() + 30000;
    return any;
  };
  // 별도 WKWebView의 Cloudflare 체크에서 받은 토큰을 이 글쓰기 위젯에 적용
  var pendingExternalToken = '';
  function applyExternalToken(rec, token) {
    rec.solvedToken = token;
    rec.solvedAt = Date.now();
    try {
      var inp = (rec.container && rec.container.querySelector) ? rec.container.querySelector('input[name="cf-turnstile-response"]') : null;
      if (!inp) inp = document.querySelector('input[name="cf-turnstile-response"]');
      if (inp) { inp.value = token; rec.input = inp; }
    } catch (e) {}
    if (rec.origCallback) { try { rec.origCallback(token); } catch (e) {} }
  }
  window.__machuplugin001WriteTsState = function () {
    var c = window._TS_WR_;
    var needed = !!(c && Number(c.mode) === 2 && Number(c.wait) > 0 && document.querySelector('script[src*="turnstile_write"]'));
    var inp = document.querySelector('#write input[name="cf-turnstile-response"], #write_wrap input[name="cf-turnstile-response"]');
    var token = (inp && inp.value) || '';
    var inter = false;
    for (var id in widgets) {
      var w = widgets[id];
      if (w && w.interactive && !w.solvedToken && !w.realResponse) inter = true;
    }
    return { needed: needed, token: token, interactive: inter };
  };
  window.__machuplugin001UseExternalToken = function (token) {
    token = String(token || '').trim();
    if (!token) return false;
    for (var id in widgets) {
      var w = widgets[id];
      if (!w || w.solvedToken || w.realResponse || w.solving) continue;
      applyExternalToken(w, token);
      return true;
    }
    pendingExternalToken = token;
    return true;
  };

  function tuneWait() {
    try { var c = window._TS_CMT_; if (c && Number(c.wait) > 0 && c.wait < 180000) c.wait = 180000; } catch (e) {}
    try { var w = window._TS_WR_; if (w && Number(w.wait) > 0 && w.wait < 180000) w.wait = 180000; } catch (e) {}
  }
  document.addEventListener('DOMContentLoaded', tuneWait);
  window.addEventListener('load', tuneWait);
  setTimeout(tuneWait, 300);
  setTimeout(tuneWait, 1000);

  function isWritePage() {
    return /\/board\/(write|modify)\/?$/.test(location.pathname) || /^\/(write|writemini|writepr)\b/.test(location.pathname);
  }

  function unhide(rec) {
    try {
      if (rec.hid && rec.container && rec.container.style) {
        rec.container.style.display = rec.prevDisplay || '';
        rec.hid = false;
      }
    } catch (e) {}
  }

  function postSolve(rec) {
    if (rec.solving || rec.solvedToken || !rec.sitekey) return;
    clearDirect(rec);
    rec.solving = true;
    rec.clientId = 'mts' + (++seq);
    byClient[rec.clientId] = rec;
    try {
      window.webkit.messageHandlers.dcapp.postMessage({
        type: 'machuplugin001TS', id: rec.clientId, sitekey: rec.sitekey, action: rec.action,
        cdata: rec.cdata, url: location.href, ua: navigator.userAgent
      });
    } catch (e) {
      rec.solving = false;
      delete byClient[rec.clientId];
    }
  }

  function hideForSolve(rec) {
    try {
      if (rec.container && rec.container.style && !rec.hid) {
        rec.prevDisplay = rec.container.style.display;
        rec.container.style.display = 'none';
        rec.hid = true;
      }
    } catch (e) {}
  }
  function scheduleFallback(rec) {
    if (rec.solving || rec.solvedToken || rec.realResponse) return;
    hideForSolve(rec);
    postSolve(rec);
  }

  function hookRender(ts, origRender, container, opts) {
    opts = opts || {};
    if (typeof container === 'string') { try { container = document.querySelector(container); } catch (e) {} }
    var rec = {
      id: null, clientId: '', container: container, input: null,
      sitekey: String(opts.sitekey || ''),
      action: String(opts.action || (isWritePage() ? 'write' : 'comment')),
      cdata: String(opts.cData || opts.cdata || ''),
      solving: false, solvedToken: '', solvedAt: 0, interactive: false, realResponse: false,
      hid: false, prevDisplay: '', fallbackTimer: null, origCallback: typeof opts.callback === 'function' ? opts.callback : null, opts: opts
    };
    var ro = {};
    Object.keys(opts).forEach(function (k) { ro[k] = opts[k]; });
    ro.callback = function (token) {
      if (rec.fallbackTimer) { clearTimeout(rec.fallbackTimer); rec.fallbackTimer = null; }
      clearDirect(rec);
      solveWantedUntil = 0;
      rec.realResponse = true;
      if (rec.solvedToken) return;
      if (rec.origCallback) { try { return rec.origCallback.apply(this, arguments); } catch (e) {} }
    };
    ro['before-interactive-callback'] = function () {
      rec.interactive = true;
      // 체크박스가 떴다는 이유만으로 자동 시도/2captcha를 하지 않음.
      // 등록을 누른 직후(제출 의도가 있을 때)나 등록 시 토큰을 읽을 때(getResponse)만 처리
      if (solverOn && solveWantedUntil && Date.now() <= solveWantedUntil) startDirectAttempt(rec);
      if (typeof opts['before-interactive-callback'] === 'function') { try { opts['before-interactive-callback'].apply(this, arguments); } catch (e) {} }
    };
    ro['error-callback'] = function () {
      if (rec.directTimer) {
        clearDirect(rec);
        if (!rec.realResponse && !rec.solving && !rec.solvedToken && submitIntent()) scheduleFallback(rec);
      }
      if (typeof opts['error-callback'] === 'function') { try { opts['error-callback'].apply(this, arguments); } catch (e) {} }
    };
    ro['expired-callback'] = function () {
      rec.solvedToken = ''; rec.solvedAt = 0; rec.realResponse = false;
      if (typeof opts['expired-callback'] === 'function') { try { opts['expired-callback'].apply(this, arguments); } catch (e) {} }
    };
    var id = origRender(container, ro);
    rec.id = id;
    if (id !== undefined && id !== null) widgets[id] = rec;
    if (pendingExternalToken) {
      var pt = pendingExternalToken; pendingExternalToken = '';
      applyExternalToken(rec, pt);
    }
    setTimeout(function () {
      try {
        rec.input = (container && container.querySelector) ? container.querySelector('input[name="cf-turnstile-response"]') : null;
        if (!rec.input) rec.input = document.querySelector('input[name="cf-turnstile-response"]');
      } catch (e) {}
    }, 300);
    return id;
  }

  function getToken(ts, origGet, id) {
    var w = widgets[id];
    if (w) {
      if (w.solvedToken) {
        if (Date.now() - w.solvedAt < 230000) return w.solvedToken;
        w.solvedToken = ''; w.solvedAt = 0;
        if (w.input) w.input.value = '';
      }
      if (solverOn && w.interactive && !w.solving && !w.realResponse && submitIntent()) startDirectAttempt(w);
    }
    try { return origGet ? (origGet(id) || '') : ''; } catch (e) { return ''; }
  }

  function resetWidget(id, origReset) {
    var w = widgets[id];
    if (w) {
      if (w.fallbackTimer) { clearTimeout(w.fallbackTimer); w.fallbackTimer = null; }
      clearDirect(w);
      w.solvedToken = ''; w.solvedAt = 0; w.solving = false; w.interactive = false; w.realResponse = false;
      if (w.input) w.input.value = '';
      unhide(w);
    }
    if (origReset) { try { return origReset(id); } catch (e) {} }
  }

  window.machuplugin001TSResult = function (clientId, token, why) {
    var w = byClient[clientId];
    if (!w) return false;
    delete byClient[clientId];
    w.solving = false;
    if (w.realResponse) return true;
    if (!token) {
      // 2captcha도 실패: 확인 위젯을 새로 시작해 사용자가 직접 누를 수 있게
      clearDirect(w);
      w.solving = false;
      unhide(w);
      if (w.id !== null && origResetRef) {
        try { resetWidget(w.id, origResetRef); } catch (e) {}
      } else {
        w.interactive = true;
      }
      return true;
    }
    w.solvedToken = String(token);
    w.solvedAt = Date.now();
    if (w.input) w.input.value = w.solvedToken;
    try {
      var inp = (w.container && w.container.querySelector) ? w.container.querySelector('input[name="cf-turnstile-response"]') : null;
      if (!inp) inp = document.querySelector('input[name="cf-turnstile-response"]');
      if (inp) { inp.value = w.solvedToken; w.input = inp; }
    } catch (e) {}
    if (w.origCallback) { try { w.origCallback(w.solvedToken); } catch (e) {} }
    return true;
  };

  function patch() {
    var ts = window.turnstile;
    if (!ts || typeof ts.render !== 'function' || ts.__machuplugin001Patched) return;
    ts.__machuplugin001Patched = true;
    var origRender = ts.render.bind(ts);
    var origGet = typeof ts.getResponse === 'function' ? ts.getResponse.bind(ts) : null;
    var origReset = typeof ts.reset === 'function' ? ts.reset.bind(ts) : null;
    var origRemove = typeof ts.remove === 'function' ? ts.remove.bind(ts) : null;
    origResetRef = origReset;
    try {
      ts.render = function (container, opts) { return hookRender(ts, origRender, container, opts); };
      ts.getResponse = function (id) { return getToken(ts, origGet, id); };
      ts.reset = function (id) { return resetWidget(id, origReset); };
      ts.remove = function (id) { var w = widgets[id]; if (w) delete widgets[id]; if (origRemove) return origRemove(id); };
    } catch (e) {}
  }

  // Cloudflare 스크립트가 window.turnstile을 만든 직후, 디시 onload 콜백(0ms timeout)보다 먼저 감싸기
  var realSetTimeout = window.setTimeout;
  window.setTimeout = function (fn, delay) {
    if (typeof fn === 'function' && !fn.__machuplugin001Wrapped && (delay === 0 || delay === undefined)) {
      var wrapped = function () { try { patch(); } catch (e) {} return fn.apply(this, arguments); };
      wrapped.__machuplugin001Wrapped = true;
      var args = Array.prototype.slice.call(arguments, 2);
      return realSetTimeout.apply(window, [wrapped, delay].concat(args));
    }
    return realSetTimeout.apply(window, arguments);
  };
  setInterval(patch, 50);
})();
"""#
}
enum TurnstileFrameScript {
    /// Cloudflare 체크박스 iframe 안에서 부모의 요청을 받았을 때만 체크박스를 직접 눌러 봄
    static let script = #"""
(function () {
  'use strict';
  var host = (location.hostname || '').toLowerCase();
  if (!/(^|\.)challenges\.cloudflare\.com$/.test(host)) return;
  if (window.__machuplugin001Frame) return;
  window.__machuplugin001Frame = true;
  var lastId = 0, timer = null;
  function clickBox() {
    var el = document.querySelector('label.ctp-checkbox-label, .ctp-checkbox-label, input[type="checkbox"], [role="checkbox"]');
    if (!el) return false;
    try { el.click(); } catch (e) {}
    try { el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window })); } catch (e) {}
    return true;
  }
  function stop() { if (timer) { clearInterval(timer); timer = null; } }
  function start(id, ms) {
    if (id === lastId) return;      // 같은 시도에 대한 재전송은 한 번만
    lastId = id;
    stop();
    var until = Date.now() + ms;
    if (clickBox()) return;
    timer = setInterval(function () {
      if (Date.now() > until) { stop(); return; }
      if (clickBox()) stop();
    }, 200);
  }
  window.addEventListener('message', function (e) {
    var d = e.data;
    if (!d || d.type !== '__machuplugin001DirectClick') return;
    try {
      for (var i = 0; i < window.frames.length; i++) window.frames[i].postMessage(d, '*');
    } catch (x) {}
    if (e.source !== window.parent) return;
    start(Number(d.id) || 0, Number(d.ms) || 3500);
  });
})();
"""#
}

struct machuplugin001SettingsSection: View {
    @AppStorage("machuplugin001OCR", store: Profile.defaults) private var ocrOn = true
    @AppStorage("machuplugin001OCRModel", store: Profile.defaults) private var ocrModel = "auto"
    @AppStorage("machuplugin001OCRMinLen", store: Profile.defaults) private var minLen = 1
    @AppStorage("machuplugin001OCRMaxLen", store: Profile.defaults) private var maxLen = 8
    @AppStorage("machuplugin001OCRRetrySeconds", store: Profile.defaults) private var retrySeconds = 3
    @State private var tsLabel = "키 없음"

    var body: some View {
        Section {
            Toggle("캡챠 OCR 자동 입력", isOn: $ocrOn)
            if ocrOn {
                Picker("OCR 모델", selection: $ocrModel) {
                    Text("자동 (Vision + PaddleOCR)").tag("auto")
                    Text("Apple Vision").tag("vision")
                    Text("PaddleOCR 한국어").tag("paddle")
                }
                Stepper("자동 입력 최소 \(minLen)자", value: $minLen, in: 1...8)
                    .onChangeCompat(of: minLen) { _, v in if maxLen < v { maxLen = v } }
                Stepper("자동 입력 최대 \(maxLen)자", value: $maxLen, in: 1...8)
                    .onChangeCompat(of: maxLen) { _, v in if minLen > v { minLen = v } }
                Stepper("두 모델 재검증 \(retrySeconds)초", value: $retrySeconds, in: 1...20)
            }
        } header: {
            Text("캡챠 OCR")
        } footer: {
            Text("댓글·글쓰기 화면에 코드 그림이 나오면 기기 안 OCR로 읽어 자동으로 입력해요. 글자가 비슷해 잘못 읽을 수 있으니 등록 전에 확인해 주세요. 자동은 Apple Vision과 PaddleOCR을 동시에 돌려 결과가 같을 때까지 설정한 시간 동안 재검증해요. 글자 수 범위의 코드만 자동 입력하고, 벗어나면 직접 입력해 주세요. 코드 길이가 길수록 인식률이 저하될 수 있어요.")
        }

        Section {
            NavigationLink {
                machuplugin001TurnstileSettingsView()
            } label: {
                LabeledContent {
                    Text(tsLabel)
                } label: {
                    Label("2captcha Turnstile", systemImage: "checkmark.shield")
                }
            }
        } header: {
            Text("Cloudflare Turnstile")
        } footer: {
            Text("댓글·글쓰기에 뜨는 Cloudflare 확인 체크박스를 2captcha로 대신 풀어요. 눌러서 API 키를 넣고 켜고 끌 수 있어요.")
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: Turnstile2Captcha.changed)) { _ in refresh() }
    }

    private func refresh() {
        tsLabel = Turnstile2Captcha.isAvailable ? "켜짐" : (Turnstile2Captcha.hasKey ? "꺼짐" : "키 없음")
    }
}

struct machuplugin001TurnstileSettingsView: View {
    @ObservedObject var fonts = FontStore.shared
    @AppStorage("machuplugin001Turnstile", store: Profile.defaults) private var tsOn = true
    @State private var keyInput = ""
    @State private var hasKey = false
    @State private var message = ""
    @State private var checking = false

    var body: some View {
        Form {
            Section {
                Toggle("Cloudflare 확인을 2captcha로 풀기", isOn: $tsOn)
                    .onChangeCompat(of: tsOn) { _, on in Turnstile2Captcha.setAuto(on) }
                SecureField("2captcha API 키", text: $keyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button { saveKey() } label: {
                    Label("키 저장", systemImage: "key")
                }
                .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasKey {
                    Button(role: .destructive) { clearKey() } label: {
                        Label("저장된 키 지우기", systemImage: "trash")
                    }
                }
                Button { checkBalance() } label: {
                    Label(checking ? "확인 중…" : "연결 확인 (잔액 보기)", systemImage: "dollarsign.circle")
                }
                .disabled(!hasKey || checking)
                if !message.isEmpty {
                    Text(message)
                        .font(fonts.styleFont(.footnote))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("2captcha")
            } footer: {
                Text("댓글·글쓰기의 Cloudflare Turnstile 확인을 2captcha로 대신 풀어요. 2captcha API 키와 유료 잔액이 필요하고, 풀이마다 요금이 차감돼요. 키는 기기 키체인에 저장돼요. 설정을 바꾸면 열려 있는 페이지를 새로고침해야 적용돼요.")
            }
        }
        .navigationTitle("2captcha Turnstile")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            hasKey = Turnstile2Captcha.hasKey
            if keyInput.isEmpty { keyInput = Turnstile2Captcha.apiKey }
        }
    }

    private func saveKey() {
        let key = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if Turnstile2Captcha.saveKey(key) {
            hasKey = true
            message = "저장했어요"
        } else {
            message = "키를 저장하지 못했어요"
        }
    }

    private func clearKey() {
        if Turnstile2Captcha.clearKey() {
            hasKey = false
            keyInput = ""
            message = "키를 지웠어요"
        }
    }

    private func checkBalance() {
        checking = true
        message = ""
        Task {
            let b = await Turnstile2Captcha.balance()
            checking = false
            message = b.map { "잔액: $\($0)" } ?? "확인하지 못했어요. 키를 다시 확인해 주세요"
        }
    }
}
