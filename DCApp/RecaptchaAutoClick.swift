import Foundation

/// Google reCAPTCHA v2 체크박스 iframe에서 체크박스를 자동으로 클릭
enum RecaptchaAutoClick {
    static let script = #"""
(function () {
  'use strict';
  var host = (location.hostname || '').toLowerCase();
  if (!/(^|\.)google\.com$/.test(host) && !/(^|\.)recaptcha\.net$/.test(host)) return;
  if (!/\/recaptcha\/(api2|enterprise)\/anchor/.test(location.pathname)) return;
  if (window.__machuplugin001Recaptcha) return;
  window.__machuplugin001Recaptcha = true;
  var tries = 0, clickedAt = 0;
  function clickBox() {
    var el = document.querySelector('#recaptcha-anchor, .recaptcha-checkbox, [role="checkbox"]');
    if (!el) return false;
    if ((el.getAttribute('aria-checked') || '') === 'true') return true;
    if (Date.now() - clickedAt < 1000) return true;
    clickedAt = Date.now();
    try { el.click(); } catch (e) {}
    try { el.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window })); } catch (e) {}
    return true;
  }
  function tick() {
    var el = document.querySelector('#recaptcha-anchor, .recaptcha-checkbox, [role="checkbox"]');
    if (el && (el.getAttribute('aria-checked') || '') === 'true') return;
    clickBox();
    if (++tries < 40) setTimeout(tick, 250);
  }
  tick();
  document.addEventListener('DOMContentLoaded', tick);
})();
"""#
}

extension machuplugin001 {
    static var recaptchaFrameScript: String { RecaptchaAutoClick.script }
}
