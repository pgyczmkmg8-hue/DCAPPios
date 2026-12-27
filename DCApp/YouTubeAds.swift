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
  var SKIP = '.ytp-skip-ad-button,.ytp-ad-skip-button,.ytp-ad-skip-button-modern,.ytp-ad-skip-button-slot button';
  // 광고를 빠르게 감거나 억지로 건너뛰면 유튜브가 본 영상을 광고 길이만큼 늦게 보내서 화면이 검게 비었음
  // → 광고 중에는 소리만 끄고, 유튜브가 '건너뛰기'를 실제로 보여 줄 때만 누름. 재생 속도는 건드리지 않음
  var saved = null, timer = null, watched = null;
  function player() { return document.querySelector('.html5-video-player'); }
  function adOn(p) { return p.classList.contains('ad-showing') || p.classList.contains('ad-interrupting'); }
  function restore() {
    if (timer) { clearInterval(timer); timer = null; }
    if (!saved) return;
    var s = saved; saved = null;
    try { s.v.muted = s.muted; } catch (e) {}      // 광고와 본 영상이 같은 video를 씀 → 원래대로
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
    if (b && shown(b)) b.click();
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
    new MutationObserver(check).observe(p, { attributes: true, attributeFilter: ['class'] });      // 광고 시작·끝은 class로 드러남
    check();
  }
  function boot() {
    var st = document.createElement('style');
    st.textContent = css;
    (document.head || document.documentElement).appendChild(st);
    attach();
    var n = 0, wait = setInterval(function () { attach(); if (++n > 40 && watched) clearInterval(wait); if (n > 240) clearInterval(wait); }, 500);
    document.addEventListener('play', attach, true);      // 플레이어가 나중에 새로 만들어진 경우
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', boot); else boot();
})();
"""#
}
