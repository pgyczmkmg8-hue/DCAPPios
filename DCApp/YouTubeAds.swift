import WebKit

/// 유튜브 영상 광고 줄이기. '광고 차단' 설정을 따름 (끄면 다음에 여는 페이지부터 붙지 않음)
/// 1) 광고·광고 집계 요청 막기: AdBlock의 차단 규칙(urlPatterns)
/// 2) 영상 칸(iframe) 안의 보조 스크립트: 광고가 나오는 동안만 소리를 끄고, 유튜브가 건너뛰기 버튼을 보여 주면 누름. 본 영상은 건드리지 않음
@MainActor
enum YouTubeAds {
    /// 차단 규칙에 더할 유튜브 주소 (영상 자체를 주는 googlevideo.com은 넣지 않음)
    nonisolated static let urlPatterns = [
        "^https?://([^/]*\\.)?youtube(-nocookie)?\\.com/pagead/",
        "^https?://([^/]*\\.)?youtube(-nocookie)?\\.com/api/stats/ads",
        "^https?://([^/]*\\.)?youtube(-nocookie)?\\.com/ptracking",
        "^https?://([^/]*\\.)?youtube(-nocookie)?\\.com/get_midroll_",
        "^https?://([^/]*\\.)?youtube(-nocookie)?\\.com/youtubei/v1/player/ad_break",
    ]

    static func install(to controller: WKUserContentController) {
        guard AdBlock.enabled else { return }
        // 유튜브는 디시 글 안의 iframe이므로 모든 프레임에 넣고, 스크립트가 유튜브인지 먼저 확인
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    }

    nonisolated static let script = #"""
(function () {
  if (!/(^|\.)youtube(-nocookie)?\.com$/.test(location.hostname) || window.__dcappYT) return;
  window.__dcappYT = true;
  var css = '.ytp-ad-overlay-container,.ytp-ad-image-overlay,.ytp-ad-text-overlay,.ytp-paid-content-overlay,ytm-promoted-video-renderer,ytm-companion-slot,ytm-promoted-sparkles-web-renderer,ytm-promoted-sparkles-text-search-renderer,ad-slot-renderer{display:none!important}';
  var SKIP = '.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-ad-skip-button-slot button,.ytp-ad-skip-button-container button,.ytp-skip-ad-button-slot button,.ytp-ad-overlay-close-button,.ytp-ad-overlay-close-container button';
  var AD_KEYS = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams', 'adBreakParams', 'adParams'];
  function clean(v, depth) {
    if (!v || typeof v !== 'object' || depth > 8) return v;
    if (Array.isArray(v)) { for (var i = 0; i < v.length; i++) clean(v[i], depth + 1); return v; }
    for (var k = 0; k < AD_KEYS.length; k++) { try { delete v[AD_KEYS[k]]; } catch (e) {} }
    for (var key in v) { if (Object.prototype.hasOwnProperty.call(v, key)) clean(v[key], depth + 1); }
    return v;
  }
  function cleanText(t) {
    if (!t || typeof t !== 'string' || !/"(?:adPlacements|adSlots|playerAds)"\s*:/.test(t)) return t;
    try { var j = JSON.parse(t); clean(j, 0); return JSON.stringify(j); } catch (e) { return t; }
  }
  // 유튜브 플레이어 응답에서 광고 목록을 떼어 냄 (영상 자체는 그대로)
  try {
    var origOpen = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function () {
      var url = String(arguments[1] || '');
      if (/\/youtubei\/v1\/player/.test(url) || /\/youtubei\/v1\/next/.test(url)) {
        var self = this;
        var descT = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'responseText');
        var descR = Object.getOwnPropertyDescriptor(XMLHttpRequest.prototype, 'response');
        try {
          if (descT && descT.get) Object.defineProperty(self, 'responseText', { configurable: true, get: function () {
            try { return cleanText(descT.get.call(self)); } catch (e) { return ''; }
          } });
        } catch (e) {}
        try {
          if (descR && descR.get) Object.defineProperty(self, 'response', { configurable: true, get: function () {
            try {
              var v = descR.get.call(self);
              if (typeof v === 'string') return cleanText(v);
              if (v && typeof v === 'object') return clean(v, 0);
              return v;
            } catch (e) { return null; }
          } });
        } catch (e) {}
      }
      return origOpen.apply(this, arguments);
    };
  } catch (e) {}
  try {
    var origFetch = window.fetch;
    if (origFetch) window.fetch = function (input, init) {
      var url = typeof input === 'string' ? input : (input && input.url) || '';
      var p = origFetch.apply(this, arguments);
      if (/\/youtubei\/v1\/player/.test(url)) {
        return p.then(function (res) {
          return res.clone().text().then(function (t) {
            var c = cleanText(t);
            if (c === t) return res;
            var h = new Headers(res.headers);
            h.delete('content-length');
            return new Response(c, { status: res.status, statusText: res.statusText, headers: h });
          }).catch(function () { return res; });
        });
      }
      return p;
    };
  } catch (e) {}
  try {
    var descInitial = Object.getOwnPropertyDescriptor(window, 'ytInitialPlayerResponse');
    if (!descInitial || descInitial.configurable) {
      var initialValue = window.ytInitialPlayerResponse;
      Object.defineProperty(window, 'ytInitialPlayerResponse', {
        configurable: true,
        get: function () { return initialValue; },
        set: function (v) { initialValue = clean(v, 0); }
      });
      if (initialValue) initialValue = clean(initialValue, 0);
    }
  } catch (e) {}
  var saved = null, timer = null, watched = null;
  function player() { return document.querySelector('.html5-video-player'); }
  function adOn(p) { return p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting'); }
  function restore() {
    if (timer) { clearInterval(timer); timer = null; }
    if (!saved) return;
    var s = saved; saved = null;
    try { s.v.muted = s.muted; } catch (e) {}
  }
  function shown(b) {
    var r = b.getBoundingClientRect(), c = getComputedStyle(b);
    return r.width > 0 && r.height > 0 && c.visibility !== 'hidden' && c.display !== 'none' && parseFloat(c.opacity) > 0.5 && !b.disabled;
  }
  function step() {
    var p = player();
    if (!p || !adOn(p)) return restore();
    var v = p.querySelector('video');
    if (v) {
      if (saved && saved.v !== v) { var old = saved; saved = null; try { old.v.muted = old.muted; } catch (e) {} }
      if (!saved) saved = { v: v, muted: v.muted };
      if (!v.muted) v.muted = true;
    }
    var b = p.querySelector(SKIP);
    if (b && shown(b)) { try { b.click(); } catch (e) {} return; }
    // 건너뛰기 버튼이 없는 광고: 끝까지 보지 않게 광고만 빨리 넘김
    if (v && isFinite(v.duration) && v.duration > 0 && v.currentTime < v.duration - 0.2) {
      try { v.currentTime = v.duration; } catch (e) {}
    }
  }
  function check() {
    var p = watched;
    if (!p) return;
    if (adOn(p)) { step(); if (!timer && adOn(p)) timer = setInterval(step, 250); }
    else restore();
  }
  function attach() {
    var p = player();
    if (!p || p === watched) return;
    restore();
    watched = p;
    new MutationObserver(check).observe(p, { attributes: true, attributeFilter: ['class'] });
    check();
  }
  function boot() {
    var st = document.createElement('style');
    st.textContent = css;
    (document.head || document.documentElement).appendChild(st);
    attach();
    var n = 0, wait = setInterval(function () { attach(); if (++n > 40 && watched) clearInterval(wait); if (n > 240) clearInterval(wait); }, 500);
    document.addEventListener('play', attach, true);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot); else boot();
})();
"""#
}
