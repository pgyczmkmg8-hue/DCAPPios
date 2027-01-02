// 이 파일은 디시 페이지에 주입되는 자바스크립트입니다.
// 차단(유저/디시콘/키워드), 요소 숨기기, 실베 알림·사이트 머리글 숨기기, 로그인 자동 입력, 자짤 첨부, 임시저장, 댓글창 고정, 캡처 준비를 담당해요.
// 버전 표시: 페이지 구조 진단 첫 줄의 "script:" 값으로 최신 파일인지 확인할 수 있어요.

enum ContentScript {
    /// 주 웹뷰 공통. PC 미러·모바일 모두 각 패널의 너비를 사용하고, 듀오의 옆 안전 영역도 유지한다.
    static let viewport = #"""
(function () {
  var root = document.documentElement, head = document.head;
  if (!root) return;
  var selector = 'meta[name="viewport" i]';
  var fixed = 'width=device-width,initial-scale=1,minimum-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover';
  function apply() {
    var tags = document.querySelectorAll(selector);
    if (!tags.length) {
      var tag = document.createElement('meta');
      tag.name = 'viewport';
      tag.content = fixed;
      (document.head || root).appendChild(tag);
    }
    tags.forEach(function (tag) {
      if (tag.content !== fixed) tag.content = fixed;
    });
  }
  // 더블탭 확대만 막고 스크롤·가로 넘김·텍스트 선택은 유지한다. 핀치는 웹뷰에서 차단.
  root.style.setProperty('touch-action', 'manipulation', 'important');
  apply();
  window.addEventListener('pageshow', apply);
  // 사이트가 로드 뒤 viewport를 교체할 때만 다시 적용한다. 본문과 댓글 변경은 관찰하지 않는다.
  if (head) new MutationObserver(function (records) {
    if (records.some(function (r) {
      if (r.type === 'attributes') return r.target.matches(selector) && r.target.content !== fixed;
      return [r.addedNodes, r.removedNodes].some(function (nodes) {
        return Array.prototype.some.call(nodes, function (n) { return n.nodeType === 1 && n.matches(selector); });
      });
    })) apply();
  }).observe(head, {childList:true, subtree:true, attributes:true, attributeFilter:['name','content']});
})();
"""#

    static let source = #"""
// DCApp content script — 디시 모바일 페이지에 주입되어 차단/숨김/로그인 자동입력/캡처 준비를 담당
(function () {
  'use strict';
  // 저장해 둔 유동 닉·비밀번호는 이 스크립트 안에만 두고, 페이지의 다른 스크립트가 볼 수 있는 전역 설정에서는 뺌
  function hideAnon(full) {
    var open = Object.assign({}, full);
    delete open.anon; delete open.anonG;
    window.__DCAPP_CONFIG__ = open;
    return full;
  }
  if (window.__dcapp) {
    if (window.__DCAPP_CONFIG__) window.__dcapp.setConfig(hideAnon(window.__DCAPP_CONFIG__));
    return;
  }

  // ---------- 느린 연결에서 댓글 등록이 끊기지 않게 ----------
  // 디시 댓글 등록(jQuery ajax)은 timeout 5초로 걸려 있는데, 이 제한은 XHR의 timeout 속성이 아니라 jQuery 자체 타이머가 건다
  // → 등록 요청(/ajax/comment-write)만 제한 시간을 20초로 늘림 (디시가 Cloudflare 확인을 기다리는 최대 시간 20초와 맞춤)
  (function () {
    var jq = window.jQuery;
    if (!jq || !jq.ajaxPrefilter || jq.__dcappPre) return;
    jq.__dcappPre = true;
    jq.ajaxPrefilter(function (o) {
      if (o && o.timeout > 0 && o.timeout < 20000 && /\/ajax\/(comment-write|access)/.test(String(o.url || ''))) o.timeout = 20000;
    });
  })();

  var cfg = hideAnon(window.__DCAPP_CONFIG__ || {});
  // 분할 화면 오른쪽(글) 화면: 디시 페이지가 20초마다 보내는 알림 확인(/alarm/notification)을 막음 (왼쪽 화면이 이미 보내므로 요청이 두 배가 되지 않게). 빈 성공 응답을 돌려줌
  (function () {
    if (cfg.splitDetail !== true) return;
    var RE = /\/alarm\/notification/;
    var EMPTY = '{"result":true,"data":[]}';
    try {
      var origFetch = window.fetch;
      if (typeof origFetch === 'function') {
        window.fetch = function (input) {
          var u = typeof input === 'string' ? input : (input && input.url) || '';
          if (RE.test(u)) return Promise.resolve(new Response(EMPTY, { status: 200, headers: { 'Content-Type': 'application/json' } }));
          return origFetch.apply(this, arguments);
        };
      }
    } catch (e) {}
    var hooked = false;
    function hookJq() {
      var jq = window.jQuery;
      if (hooked || !jq || !jq.ajaxTransport) return;
      hooked = true;
      jq.ajaxTransport('+*', function (opts) {
        if (!RE.test(String(opts.url || ''))) return undefined;
        return {
          send: function (headers, complete) { complete(200, 'success', { text: EMPTY }); },
          abort: function () {}
        };
      });
    }
    hookJq();
    if (!hooked) { var n = 0, t = setInterval(function () { hookJq(); if (hooked || ++n > 40) clearInterval(t); }, 250); }
  })();
  var voteLast = 'up';   // 마지막으로 누른 추천(up)·비추천(down) — 코드 확인 버튼·Enter가 이것을 다시 누름
  var voteWait = null;   // 누른 뒤 숫자가 바뀌는지 기다리는 추천·비추천 (성공하면 코드 상자를 접음)
  var runtimeImg = {};   // 사진 생김새(해시)가 차단한 사진과 같다고 알아낸 키 (페이지마다 새로, setConfig에서 비움)
  var imgPending = {};   // 앱에서 생김새·유사도 검사 중인 키 (검사 완료 전 원본 깜빡임 방지)
  var imgChecked = {};   // 생김새 확인을 이미 앱에 요청한 키
  var IP_RE = /\((\d{1,3}\.\d{1,3})\)/;
  var NOTICE_CLASS_RE = /(^|[-_\s])(toast|noti|notice|alarm|alert|push|popup|pop|layer|banner|float)([-_\s]|$)/i;

  // 앱에서 '순서 번호 보기'를 다시 켰을 때: 디시 자체 설정(전체 서비스 설정의 이미지 순서)이 꺼져 있으면 한 번만 켜 줌
  // (켠 시각을 기억해 두므로, 그 뒤에 디시 쪽에서 끈 것은 그대로 둠)
  function syncImgNum() {
    if (cfg.imgNum === false || !cfg.imgNumOnAt) return;
    try {
      var at = String(cfg.imgNumOnAt);
      if (localStorage.getItem('dcapp_imgnum_on') === at) return;
      if (localStorage.getItem('show_img_num') === 'hide') localStorage.setItem('show_img_num', '5');   // 5 = 번호 보임, 안내 말풍선 없음
      localStorage.setItem('dcapp_imgnum_on', at);
    } catch (e) {}
  }
  syncImgNum();

  function post(type, data) {
    try {
      window.webkit.messageHandlers.dcapp.postMessage(Object.assign({ type: type }, data || {}));
    } catch (e) {}
  }
  function txt(el) { return el ? (el.textContent || '').replace(/\s+/g, ' ').trim() : ''; }
  function clsOf(el) { return (el && el.getAttribute && el.getAttribute('class')) || ''; }

  // ---------- 스타일 ----------
  var STYLE_ID = 'dcapp-style';
  function validSel(s) { try { document.querySelector(s); return true; } catch (e) { return false; } }
  function buildCSS() {
    var rules = [
      '.dcapp-hide{display:none!important}',
      // 사이트 자체의 우측 하단 버튼 묶음(댓글 바로가기 등) — 앱의 새로고침 버튼으로 대신함
      '.fab-wrap{display:none!important}',
      // 디시가 조회 수에 따라 붙이는 '디시앱 설치' 배너(목록 맨 아래·댓글 쪽 li)와 30회째 하단 팝업 — 광고 차단과 무관하게 항상 숨김
      '.app-info-ban{display:none!important}',
      '#app_down_pop{display:none!important}',
      // 글 아래 목록보기·글쓰기·수정·삭제 버튼 줄 — 앱 컨트롤바/수정·삭제 버튼으로 대신함 (수정·삭제는 숨긴 채로 앱이 대신 누름)
      '#view_btn_area{display:none!important}',
      // 펌글(다른 글 퍼 온 카드): PC 전용 상자라 PC 시트를 끄면 민글자로 풀림 → 둥근 카드 [갤러리·글쓴이·숫자 / 제목·본문]
      // 디시 reset.css가 순간적으로 못 받아졌을 때 링크 기본 밑줄이 남지 않게
      'a,a:active,a:hover,a:visited{text-decoration:none}',
      '.thum-txtin .cloned_card{border:1px solid #e1e3ea!important;border-radius:14px!important;overflow:hidden!important;background:#fff!important;margin:4px 0 12px!important;text-align:left!important}',
      '.cloned_card .gallview_head{display:block!important;height:auto!important;margin:0!important;padding:11px 14px!important;background:#f7f8fb!important;border:0!important;border-bottom:1px solid #eef0f6!important}',
      '.cloned_card .gallview_head>a{display:block;text-decoration:none!important}',
      '.cloned_card .gallview_head h3.title{margin:0 0 7px!important;padding:0!important;font-size:13px!important;font-weight:700!important;line-height:1.3!important;color:#3b4890!important}',
      '.cloned_card .blind,.cloned_card .icon_write_app{display:none!important}',
      '.cloned_card .gall_writer{display:flex!important;align-items:center!important;flex-wrap:wrap;gap:0;margin:0!important;padding:0!important;font-size:12px!important;line-height:16px!important;color:#8a8a90!important}',
      '.cloned_card .gall_writer .nickname{display:inline-flex!important;align-items:center}',
      '.cloned_card .gall_writer .nickname em{font-style:normal;font-weight:600;color:#333}',
      '.thum-txtin .cloned_card .gall_writer img{display:inline-block!important;width:12px!important;height:11px!important;margin:0 0 0 3px!important;padding:0!important;vertical-align:middle!important;align-self:center}',
      '.cloned_card .gall_count,.cloned_card .gall_reply_num,.cloned_card .gall_comment{display:inline-block!important;margin:0!important;padding:0!important;float:none!important}',
      '.cloned_card .gall_count::before,.cloned_card .gall_reply_num::before,.cloned_card .gall_comment::before{content:"·";margin:0 6px;color:#c4c6cd}',
      '.cloned_card .gall_comment a{color:inherit!important;text-decoration:none!important}',
      '.cloned_card .cloned_card_body{padding:12px 14px!important;margin:0!important;background:none!important}',
      '.cloned_card .cloned_card_body>a{display:block;color:inherit!important;text-decoration:none!important}',
      '.cloned_card .cloned_subject h4{margin:0 0 6px!important;padding:0!important;font-size:15px!important;font-weight:700!important;line-height:1.45!important;color:#222!important}',
      '.cloned_card .cloned_card_body p{margin:0!important;font-size:14px!important;line-height:1.55!important;color:#555!important;word-break:break-word}',
      // 사진이 없으면 디시가 빈 주소의 그림을 남겨 큰 빈칸이 됨
      '.cloned_card .cloned_media img[src=""],.cloned_card .cloned_media img:not([src]){display:none!important}',
      '.thum-txtin .cloned_card .cloned_media img{max-width:100%!important;height:auto!important;border-radius:8px!important;margin:8px 0 0!important}',
      // 디시 모바일 다크 시트가 본문(.thum-txtin)을 통째로 색 반전함 → 카드는 한 번 더 반전해 상쇄하고 어두운 색을 직접 지정. 카드 안 그림은 반전 없이
      'html.darkmode .thum-txtin .cloned_card{filter:invert(1)!important}',
      'html.darkmode .thum-txtin .cloned_card img,html.darkmode .thum-txtin .cloned_card video{filter:none!important}',
      'html.darkmode .thum-txtin .cloned_card{background:#1c1c1e!important;border-color:#38383b!important}',
      'html.darkmode .cloned_card .gallview_head{background:#242427!important;border-bottom-color:#38383b!important}',
      'html.darkmode .cloned_card .gallview_head h3.title{color:#9db0ff!important}',
      'html.darkmode .cloned_card .gall_writer .nickname em,html.darkmode .cloned_card .cloned_subject h4{color:#e8e8ec!important}',
      'html.darkmode .cloned_card .cloned_card_body p{color:#b4b4ba!important}',
      'html.darkmode .thum-txtin .cloned_card .gall_comment a,html.darkmode .thum-txtin .cloned_card .gall_comment a:visited{color:#a5a5ab!important}',
      // 글 화면 맨 아래: 사진(실베·개념·디시미디어·디시이슈 탭) · 다음 검색 · 푸터
      'section.grid:has(.view-btm-con),section.grid:has(.outside-search-box),body:has(.view-btm-con) .footer,body:has(.view-btm-con) .adv-group{display:none!important}',
      '.dcapp-pinned-off{display:none!important}',
      // 다크모드 배경 살짝 밝게 (디시 야간 모드는 거의 검정이라 너무 어두움)
      'html.darkmode,.darkmode body,.darkmode .header,.darkmode .grid,.darkmode .sec-wrap .grid,.darkmode .sec-wrap-sub .grid,.darkmode .all-comment-lst .comment,.darkmode .all-comment-lst .comment-full,.darkmode .all-comment,.darkmode .gall-lst,.darkmode .main-gall-lst,.darkmode .lg-tit-box,.darkmode .sel-box,.darkmode .paging.alg-full .prev,.darkmode .paging.alg-full .next,.darkmode .comment-write .ipt,.darkmode .comment-write .btm-wrt-btns,.darkmode .con-search-box .con-search-inner,.darkmode .wrt-tit-box,.darkmode .wrt-form-box,.darkmode .wrt-form-box .ipt,.darkmode .dccon-lywrap,.darkmode .power-lst,.darkmode .pp-box,.darkmode .con-tit-box,.darkmode .sub-tit-box,.darkmode .onemore,.darkmode .update-re{background-color:#272729!important}',
      '.darkmode .comment-write .comment-caption,.darkmode .comment-write .who-txt,.darkmode .comment-write-btm,.darkmode .gall-detail-lst li .rt,.darkmode .btm-btns-both,.darkmode .con-search-box,.darkmode .pwd-box .ipt,.darkmode .search-wrap.bg,.darkmode .dccon-lywrap .btm-area{background-color:#2d2d30!important}',
      '.darkmode .lg-tit-box.paging,.darkmode .tab-basic .tab-lst,.darkmode .tab-basic .tab-lst .sel,.darkmode .md-tit-box,.darkmode .power-tit,.darkmode .tab-lst .sel-box,.darkmode .con-child-tit,.darkmode .gall-lst-group .livebest-tab{background-color:#333336!important}',
      '.darkmode .search-wrap2 .search-box .fld-sch,.darkmode .adv-group,.darkmode .view-btm-more .lnk,.darkmode .btn-line-gray{background-color:#3d3d41!important}',
      '.ginfo-ly{display:none!important}',
      // 디시 웹 알림 배너(새글·실베 등) — 앱 알림이 대신함
      '.alarm-popup{display:none!important}',
      // 앱 말머리 탭
      '#dcapp-headbar{display:flex;gap:0;overflow:visible;padding:0 6px;margin:0;width:auto;background:#fff;border-bottom:1px solid rgba(0,0,0,.06)}',
      '#dcapp-headbar::-webkit-scrollbar{display:none}',
      '#dcapp-headbar .dcapp-hfix{display:flex;align-items:center;flex:0 0 auto}',
      '#dcapp-headbar .dcapp-hscroll{display:flex;align-items:center;flex:1 1 auto;min-width:0;overflow-x:auto;-webkit-overflow-scrolling:touch;scrollbar-width:none}',
      '#dcapp-headbar .dcapp-hscroll::-webkit-scrollbar{display:none}',
      'html.darkmode #dcapp-headbar{background:#272729;border-bottom-color:rgba(255,255,255,.08)}',
      'html.darkmode #dcapp-headbar button{color:#ddd}',
      'html.darkmode #dcapp-headbar button.on{color:#a9b4f0;background:rgba(169,180,240,.16)}',
      // 말머리 탭: 고른 탭은 둥근 알약 배경으로 표시 (밑줄 없음)
      '#dcapp-headbar button{flex:0 0 auto;border:0;margin:6px 2px;padding:6px 13px;border-radius:999px;font-size:14px;line-height:1.2;font-weight:400;color:#222;background:transparent;-webkit-appearance:none}',
      '#dcapp-headbar button.on{color:#3b4890;font-weight:600;background:rgba(59,72,144,.10)}',
      // 글 목록 한 줄: 글자 글 아이콘은 빼고(사진 글만 아이콘), 정보 줄은 닉네임·조회·추천 → 오른쪽 끝에 말머리·시간
      'ul.gall-detail-lst > li.dcapp-filtered{display:none!important}',
      // 글자 글은 아이콘 자리(왼쪽 여백)도 없애고, 맨 끝으로 옮긴 시간 뒤의 구분선은 숨김
      'ul.gall-detail-lst > li ul.ginfo > li.dcapp-time::after, ul.gall-detail-lst > li ul.ginfo > li.dcapp-time::before{display:none!important}',
      'ul.gall-detail-lst > li ul.ginfo{display:flex!important;flex-wrap:nowrap!important;align-items:center}',
      'ul.gall-detail-lst > li ul.ginfo > li.dcapp-head{order:-1;margin-left:0}',
      'ul.gall-detail-lst > li ul.ginfo > li.dcapp-time{order:10}',
      'ul.gall-detail-lst > li ul.ginfo > li.dcapp-time:not(.dcapp-after-head){margin-left:auto}',
      'ul.gall-detail-lst > li ul.ginfo > li.dcapp-head-default{display:none!important}',
      // 페이지 구분선(더보기·당기기로 이어 붙인 페이지 앞): "N페이지 ───" 한 줄, 글자 12px 회색, 다크모드·듀오 안전 영역 대응
      'ul.gall-detail-lst > li.dcapp-pg-sep{display:flex!important;align-items:center;gap:8px;list-style:none!important;margin:0!important;padding:8px 12px!important;border:0!important;background-color:transparent!important;color:#8a8f99!important;font-size:12px!important;line-height:1.2!important;box-sizing:border-box!important;min-height:0!important;height:auto!important}',
      'ul.gall-detail-lst > li.dcapp-pg-sep > span{flex:0 0 auto;font-weight:600}',
      'ul.gall-detail-lst > li.dcapp-pg-sep::after{content:"";flex:1 1 auto;height:1px;background:var(--dcapp-hl)}',
      'html.darkmode ul.gall-detail-lst > li.dcapp-pg-sep{color:#9aa0ab!important}',
      // 듀오: 글자(N페이지)는 왼쪽 안전 영역 안쪽, 선은 안전 영역을 지나 오른쪽 16px 여백까지
      'html.dcapp-duocol ul.gall-detail-lst > li.dcapp-pg-sep,html.dcapp-duoflip ul.gall-detail-lst > li.dcapp-pg-sep{padding-left:calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important;padding-right:16px!important}',
      // 목록 톤 변수 (다크모드·듀오 안전 영역은 값만 바꿈). 행 구분선은 양끝 16px을 비운 헤어라인
      'html{--dcapp-hl:rgba(0,0,0,.06);--dcapp-hl-l:16px;--dcapp-hl-r:16px}',
      'html.darkmode{--dcapp-hl:rgba(255,255,255,.08)}',
      'ul.gall-detail-lst > li{border-top-color:transparent!important;background-image:linear-gradient(to right,transparent var(--dcapp-hl-l),var(--dcapp-hl) var(--dcapp-hl-l),var(--dcapp-hl) calc(100% - var(--dcapp-hl-r)),transparent calc(100% - var(--dcapp-hl-r)))!important;background-size:100% 1px!important;background-repeat:no-repeat!important;background-position:0 0!important}',
      'ul.gall-detail-lst + ul.gall-detail-lst,.detail-sel-box + .gall-detail-lst{border-top-color:transparent!important}',
      'ul.gall-detail-lst{border-bottom:0!important}',
      // 글 종류 아이콘: 이미지 없는 글은 문서, 사진·영상 글은 단색 사진·영상 (디시 초록 스프라이트 대신). 색은 글자색을 따라감
      'ul.gall-detail-lst > li .sp-lst-txt{--dcapp-ico:url(data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxNiAxNiI+PHBhdGggZD0iTTQgMS43NWg1LjFMMTIuNzUgNS40VjEzLjVhLjc1Ljc1IDAgMCAxLS43NS43NUg0YS43NS43NSAwIDAgMS0uNzUtLjc1VjIuNUEuNzUuNzUgMCAwIDEgNCAxLjc1WiIgZmlsbD0ibm9uZSIgc3Ryb2tlPSIjMDAwIiBzdHJva2Utd2lkdGg9IjEuNCIgc3Ryb2tlLWxpbmVqb2luPSJyb3VuZCIvPjxwYXRoIGQ9Ik02IDguMjVoNE02IDEwLjc1aDQiIHN0cm9rZT0iIzAwMCIgc3Ryb2tlLXdpZHRoPSIxLjIiIHN0cm9rZS1saW5lY2FwPSJyb3VuZCIvPjwvc3ZnPg==)}',
      'ul.gall-detail-lst > li .sp-lst-img{--dcapp-ico:url(data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxNiAxNiI+PHJlY3QgeD0iMS43NSIgeT0iMi43NSIgd2lkdGg9IjEyLjUiIGhlaWdodD0iMTAuNSIgcng9IjIiIGZpbGw9Im5vbmUiIHN0cm9rZT0iIzAwMCIgc3Ryb2tlLXdpZHRoPSIxLjQiLz48Y2lyY2xlIGN4PSI1LjYiIGN5PSI2LjIiIHI9IjEuMjUiIGZpbGw9IiMwMDAiLz48cGF0aCBkPSJNMi42IDEyLjJsMy40LTMuMyAyLjIgMi4xIDEuNi0xLjUgMy42IDIuNyIgZmlsbD0ibm9uZSIgc3Ryb2tlPSIjMDAwIiBzdHJva2Utd2lkdGg9IjEuMyIgc3Ryb2tlLWxpbmVqb2luPSJyb3VuZCIvPjwvc3ZnPg==)}',
      'ul.gall-detail-lst > li .sp-lst-play,ul.gall-detail-lst > li .sp-lst-mov{--dcapp-ico:url(data:image/svg+xml;base64,PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHZpZXdCb3g9IjAgMCAxNiAxNiI+PHJlY3QgeD0iMS43NSIgeT0iMi43NSIgd2lkdGg9IjEyLjUiIGhlaWdodD0iMTAuNSIgcng9IjIiIGZpbGw9Im5vbmUiIHN0cm9rZT0iIzAwMCIgc3Ryb2tlLXdpZHRoPSIxLjQiLz48cGF0aCBkPSJNNi42IDUuNnY0LjhsMy45LTIuNHoiIGZpbGw9IiMwMDAiLz48L3N2Zz4=)}',
      'ul.gall-detail-lst > li .sp-lst-txt,ul.gall-detail-lst > li .sp-lst-img,ul.gall-detail-lst > li .sp-lst-play,ul.gall-detail-lst > li .sp-lst-mov{background:none!important;display:block!important;width:14px!important;height:14px!important;font-size:0!important;line-height:0!important;overflow:hidden!important;color:#7a808c!important;top:50%!important;transform:translateY(-50%)!important}',
      'ul.gall-detail-lst > li .sp-lst-txt::before,ul.gall-detail-lst > li .sp-lst-img::before,ul.gall-detail-lst > li .sp-lst-play::before,ul.gall-detail-lst > li .sp-lst-mov::before{content:"";display:block;width:100%;height:100%;background:currentColor;-webkit-mask:var(--dcapp-ico) center/contain no-repeat;mask:var(--dcapp-ico) center/contain no-repeat}',
      'html.darkmode ul.gall-detail-lst > li .sp-lst-txt,html.darkmode ul.gall-detail-lst > li .sp-lst-img,html.darkmode ul.gall-detail-lst > li .sp-lst-play,html.darkmode ul.gall-detail-lst > li .sp-lst-mov{color:#a3a9b6!important}',
      '#dcapp-headbar #dcapp-filterbtn{flex:0 0 auto;border:0;margin:6px 4px 6px 0;padding:0 7px;height:30px;border-radius:999px;background:transparent;color:#5b6170;display:flex;align-items:center;justify-content:center;-webkit-appearance:none}',
      '#dcapp-headbar #dcapp-filterbtn svg{width:19px;height:19px;display:block}',
      '#dcapp-headbar #dcapp-filterbtn.dcapp-on{background:rgba(59,72,144,.12);color:#3b4890}',
      'html.darkmode #dcapp-headbar #dcapp-filterbtn{color:#c9ccd4}',
      'html.darkmode #dcapp-headbar #dcapp-filterbtn.dcapp-on{background:rgba(169,180,240,.16);color:#a9b4f0}',
      // 댓글 수: 행 오른쪽 위 캡슐(말풍선 아이콘 + 숫자), 작성시간: 행 오른쪽 아래. 두 개가 같은 오른쪽 끝선에 맞음. 제목은 캡슐을 피해 줄어듦
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li{position:relative}',
      // 댓글 배지·작성시간은 같은 기준(행 li)에 맞춤: 1페이지 .gall-detail-lnktb도 static (2페이지+ 배지는 li 바로 아래라 기준이 li와 같아야 함)
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li .gall-detail-lnktb{position:static!important}',
      // 제목 줄은 행 전체 폭을 씀 (오른쪽 댓글 배지·작성시간과는 .subject-add 오른쪽 여백 72px로만 떨어뜨림). 디시 기본 .lt 폭 제한을 풂
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt{display:block!important;width:100%!important;max-width:none!important;padding-right:0!important;margin-right:0!important;box-sizing:border-box!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li .gall-detail-lnktb,ul.gall-detail-lst:not(.thum):not(.sch-comment) > li .gall-detail-lnk{width:100%!important;max-width:none!important;box-sizing:border-box!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li .subject-add{max-width:100%!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li .subjectin{max-width:100%!important;box-sizing:border-box!important;flex:0 1 auto!important;min-width:0!important}',
      'svg.dcapp-cmt-ico{width:12px!important;height:12px!important;flex:none!important;display:block!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt .subject-add{padding-right:72px!important;box-sizing:border-box!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge{position:absolute!important;top:6px!important;right:12px!important;display:block!important;width:auto!important;min-width:0!important;margin:0!important;padding:0!important;background:transparent!important;border:0!important;text-align:right!important;white-space:nowrap!important;line-height:1!important;vertical-align:middle!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li.dcapp-time{position:absolute!important;right:12px!important;bottom:5px!important;margin:0!important;line-height:1.2!important;white-space:nowrap!important}',
      // 둘째 줄: 날짜는 줄 오른쪽에 떠 있으므로 그 자리(12px + 날짜 폭 + 사이)를 비움. 좁으면 닉네임·식별코드가 먼저 '…'로 줄고 조회·추천·날짜는 그대로
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo{box-sizing:border-box!important;max-width:100%!important;padding-right:68px!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li{flex:0 0 auto;white-space:nowrap}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li.list-nick{display:flex!important;align-items:center;flex:0 20 auto!important;min-width:0!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li.list-nick > span:first-child{min-width:0!important;overflow:hidden!important;text-overflow:ellipsis!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > .dcapp-memo{flex:0 20 auto!important;min-width:0!important;overflow:hidden!important;text-overflow:ellipsis!important;white-space:nowrap!important;line-height:18px!important}',
      // 듀오 외부 화면: 안전 영역(시계·독 쪽) 안쪽으로 같은 오른쪽 끝선 (dcapp-duoflip은 안전 영역이 왼쪽에 있어 left 기준)
      'html.dcapp-duocol ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge{right:calc(12px + max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)))!important}',
      'html.dcapp-duocol ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li.dcapp-time{right:calc(12px + max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)))!important}',
      // 뒤집힌 옆 줄의 오른쪽 여백은 화면 오른쪽 끝에 닿을 때만 (분할 화면의 왼쪽 목록은 닿지 않으니 붙이지 않음 → 오른쪽 요소가 밀리지 않음)
      'html.dcapp-duoflip-r ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge{right:calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important}',
      'html.dcapp-duoflip-r ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li.dcapp-time{right:calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge .ct{display:inline-flex!important;align-items:center;justify-content:center;gap:3px;height:20px;box-sizing:border-box;padding:0 7px 0 6px!important;margin:0!important;border-radius:999px;background:rgba(59,72,144,.09)!important;color:#3b4890!important;font-size:12px!important;font-weight:600!important;line-height:1!important;vertical-align:middle}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge .ct svg{width:12px;height:12px;flex:none;display:block}',
      // 보이스 댓글(.vo = 마이크 + 개수): 디시는 댓글 수 아래 줄(display:block)에 둬서 알약 밖으로 떨어져 작성 시간과 겹침
      // → 댓글 링크 전체를 알약 하나로 만들고 그 안에 [말풍선 댓글 수  마이크 보이스 수]를 나란히 (안쪽 두 칸은 배경·여백 없앰)
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge:has(> .vo){display:inline-flex!important;align-items:center!important;gap:6px!important;height:20px!important;box-sizing:border-box!important;padding:0 8px 0 6px!important;border-radius:999px!important;background:rgba(59,72,144,.09)!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge:has(> .vo) > .ct{background:transparent!important;padding:0!important;height:auto!important;color:#3b4890!important;font-weight:600!important}',
      // 보이스 칸: 앞에 옅은 세로 구분선, 디시 스프라이트 마이크는 숨기고 말풍선과 같은 선 모양 마이크(currentColor)로 → 알약 글자색(라이트·다크)을 그대로 따름
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo{display:inline-flex!important;align-items:center;gap:3px;height:auto;padding:0!important;margin:0!important;background:transparent!important;color:#3b4890!important;font-size:0;line-height:1!important;vertical-align:middle}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo::before{content:"";display:block;flex:none;width:1px;height:10px;margin-right:4px;background:currentColor;opacity:.28}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo .sp-voc{display:none!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo svg.dcapp-voc-ico{width:12px;height:12px;flex:none;display:block}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo .vo-txt{margin:0!important;color:#3b4890!important;font-size:12px!important;font-weight:600!important;line-height:1!important}',
      'html.darkmode ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge:has(> .vo){background:rgba(169,180,240,.14)!important}',
      'html.darkmode ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge:has(> .vo) > .ct,html.darkmode ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo,html.darkmode ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge > .vo .vo-txt{color:#a9b4f0!important}',
      // 알약이 넓어진 만큼 제목 오른쪽 여백도 넓힘 (제목이 알약 밑으로 들어가지 않게)
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li:has(a.rt > .vo) a.lt .subject-add{padding-right:112px!important}',
      'ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge.dcapp-cmt-zero .ct{background:rgba(0,0,0,.04)!important;color:#9aa0ab!important;font-weight:400!important}',
      'html.darkmode ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge .ct{background:rgba(169,180,240,.14)!important;color:#a9b4f0!important}',
      'html.darkmode ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge.dcapp-cmt-zero .ct{background:rgba(255,255,255,.06)!important;color:#7d8290!important}',
      // 목록 상단 고정: 말머리 목록(sticky) + 페이지 표시줄. PC 미러는 말머리 줄이 자기 구역에 갇히면 같이 올라가 버려 표시줄만 붕 뜸 → 구역 상자를 없앰
      '#dcapp-headbar{position:sticky!important;top:0;z-index:21}',
      'html:has(ul.gall-detail-lst),body:has(ul.gall-detail-lst),.sec-wrap:has(ul.gall-detail-lst),.sec-wrap-sub:has(ul.gall-detail-lst){overflow-x:clip!important;overflow-y:visible!important}',
      '#dcapp-m section.gall-lst-group:has(#dcapp-headbar){display:contents!important}',
      '#dcapp-pgwrap{position:sticky;top:0;height:0;z-index:20}',
      '#dcapp-pgbar{display:none;position:absolute;left:0;right:0;top:0;height:30px;box-sizing:border-box;align-items:center;gap:8px;padding:0 12px;background:#fff;color:#3b4890;font-size:12px;font-weight:600;line-height:1;box-shadow:0 1px 0 var(--dcapp-hl)}',
      '#dcapp-pgbar.dcapp-on{display:flex}',
      '#dcapp-pgbar::after{content:"";flex:1 1 auto;height:1px;background:var(--dcapp-hl)}',
      'html.darkmode #dcapp-pgbar{background:#272729;color:#a9b4f0}',
      'html.dcapp-duocol #dcapp-pgbar{padding-left:calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important;padding-right:16px!important}',
      'html.dcapp-duoflip #dcapp-pgbar{padding-left:calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important;padding-right:16px!important}',
      // 말머리 줄: 투명 테두리로 잘리던 것을 없애고 여백으로. 맨 왼쪽 버튼은 왼쪽 안전 영역 안에서 시작, 끝 스페이서로 마지막 버튼까지 스크롤
      'html.dcapp-duocol #dcapp-headbar,html.dcapp-duoflip #dcapp-headbar{padding-left:calc(6px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important}',
      '#dcapp-headbar .dcapp-hscroll::after{content:"";flex:0 0 6px}',
      'html.dcapp-duocol #dcapp-headbar .dcapp-hscroll::after{flex:0 0 calc(6px + max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)))}',
      'html.dcapp-duoflip-r #dcapp-headbar .dcapp-hscroll::after{flex:0 0 calc(6px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))}',
      '.dcapp-cmt{margin-left:.3em;color:rgb(41,121,255)!important;font-weight:600;white-space:nowrap}',
      // 오른쪽 댓글 칸을 없앤 자리까지 제목이 쓰도록
      '.gall-detail-lnk:has(> .rt.dcapp-hide) > .lt{width:100%!important;max-width:none!important;padding-right:0!important;margin-right:0!important}',
      'li.dcapp-read a.lt .subjectin, li.dcapp-read a.lt .subject-add, li.dcapp-read a.lt .detail-txt{color:#6d459e!important}',
      '.dcapp-collapsed{position:relative!important;height:30px!important;min-height:0!important;max-height:30px!important;overflow:hidden!important;padding-top:0!important;padding-bottom:0!important}',
      '.dcapp-collapsed>*{visibility:hidden!important}',
      // 안내 문구는 회색 칸 한가운데 (가로·세로 가운데 정렬)
      '.dcapp-collapsed::after{content:attr(data-dcapp-label);visibility:visible;position:absolute;left:0;right:0;top:0;bottom:0;display:flex;align-items:center;justify-content:center;text-align:center;line-height:1.2;padding:0 12px;font-size:12px;color:#8e8e93;background:rgba(142,142,147,.12);white-space:nowrap;overflow:hidden;text-overflow:ellipsis}',
      '.dcapp-dccon-label{display:inline-flex;align-items:center;justify-content:center;min-width:90px;height:30px;padding:0 10px;font-size:12px;color:#8e8e93;background:rgba(142,142,147,.12);border-radius:6px;vertical-align:middle}',
      '.dcapp-dccon-off{display:none!important}',
      '.dcapp-home-off{display:none!important}',
      'html.dcapp-home-wait body{opacity:0!important}',
      'html.dcapp-cmtretry .loading-box{display:none!important}',
      'html.dcapp-tscheck .loading-box{display:none!important}',
      '.dcapp-write-tsx{display:none!important}',
      'html.dcapp-write-tscheck,html.dcapp-write-tscheck body{background:#f2f2f7!important;min-height:100vh!important;margin:0!important;padding:0!important;display:flex!important;align-items:center!important;justify-content:center!important}',
      'html.darkmode.dcapp-write-tscheck,html.darkmode.dcapp-write-tscheck body{background:#000!important}',
      'html.dcapp-write-tscheck .dc-ts-slot,html.dcapp-write-tscheck #dc-turnstile,html.dcapp-write-tscheck .cf-turnstile{display:flex!important;align-items:center!important;justify-content:center!important;margin:0 auto!important;padding:20px!important;border-radius:18px!important;background:#fff!important;box-shadow:0 8px 28px rgba(0,0,0,.12)!important}',
      'html.darkmode.dcapp-write-tscheck .dc-ts-slot,html.darkmode.dcapp-write-tscheck #dc-turnstile,html.darkmode.dcapp-write-tscheck .cf-turnstile{background:#1c1c1e!important;box-shadow:none!important}',
      '.dcapp-blockmode [data-dcapp-unit]{outline:1px dashed rgba(255,59,48,.6)!important;outline-offset:-1px!important}',
      '.dcapp-pick{outline:3px solid #ff3b30!important;outline-offset:-3px!important;background-color:rgba(255,59,48,.15)!important}',
      // 닉네임·디시콘만 길게 누르기 메뉴를 쓰므로 iOS 기본 메뉴(복사 등)를 막고, 나머지 글자는 평소처럼 선택·복사 가능
      '.dcapp-lp-nick,.dcapp-memo,img[src*="dccon"],img[data-original*="dccon"]{-webkit-touch-callout:none;-webkit-user-select:none;user-select:none}',
      '[data-dcapp-unit="post"],[data-dcapp-unit="post"] a{-webkit-user-select:none;user-select:none;-webkit-touch-callout:none}',
      '.dcapp-dory{display:none!important}',
      // 메모: 상자 없이 글자만 (닉네임 뒤에 주황 글씨)
      // 글목록: 닉네임 칸의 오른쪽 여백을 빼서 메모와의 간격을 글·댓글과 같게
      // 글목록: 고닉 아이콘 뒤 구분선 | (li.list-nick::after, 오른쪽 6px) 자리를 비워 아이콘과 겹치지 않게 하고, 메모는 구분선 바로 뒤에 붙임
      'ul.ginfo > li.list-nick:has(+ .dcapp-memo){padding-right:10px!important}',
      'ul.gall-detail-lst > li ul.ginfo > .dcapp-memo{margin-left:4px!important}',
      '.dcapp-memo{display:inline;margin:0 8px 0 8px;padding:0;background:none;border-radius:0;font-size:12px;color:#c56a00;font-weight:normal;white-space:nowrap}',
      'html.darkmode .dcapp-memo{color:#ffaa45}',
      // 글 제목 블록: 폴더(스크랩)·갤로그 가기 숨김, 닉네임 아래 한 줄에 조회수|추천|작성일, 오른쪽에 댓글 수 칸
      '.gallview-tit-box .btm{display:flex!important;align-items:center;justify-content:space-between}',
      '.gallview-tit-box .btm ul.ginfo2{float:none!important;flex:1;min-width:0}',
      '.gallview-tit-box .btm ul.ginfo2>li{display:block!important;float:none!important}',
      '.gallview-tit-box .btm ul.ginfo2>li.dcapp-datehide{display:none!important}',
      '.gallview-tit-box .btm .rt{float:none!important;position:static!important;margin:0 0 0 10px;flex:none}',
      '.gallview-tit-box .btm .rt>*:not(.dcapp-cmtbox){display:none!important}',
      '.gallview-tit-box .btm .rt>.dcapp-titicon{display:inline-block!important;margin-right:6px;vertical-align:middle}',
      '.gall-thum-btm-inner>ul.ginfo2{display:none!important}',
      '.dcapp-meta{margin-top:14px;font-size:13px;color:#777;font-weight:normal}',
      '.dcapp-meta i{display:inline-block;width:1px;height:10px;margin:0 8px;background:#ccc;vertical-align:-1px}',
      '.dcapp-cmtbox{display:inline-flex;align-items:center;gap:4px;height:24px;padding:0 9px;border:1px solid #c9c9cf;border-radius:4px;background:transparent;color:#3b4890;font-size:11px;font-weight:600}',
      '.dcapp-cmtbox svg{width:11px;height:11px}',
      'html.darkmode .dcapp-meta{color:#a5a5ab}',
      'html.darkmode .dcapp-meta i{background:#55565c}',
      'html.darkmode .dcapp-cmtbox{border-color:#55565c;color:#9db0ff}',
      // 개념/비추 버튼: 네모 칸(아이콘 칸 | 숫자) + 실베추·펌·신고는 아이콘만
      // 글 본문 가독성: 제목·본문 글씨를 키우고 줄 간격을 넓히고, 사진은 가로 폭에 맞춤 (공식앱처럼)
      '.gallview-tit-box .tit{font-size:16px!important;line-height:1.4!important;font-weight:400!important}',
      // 듀오 옆 세로 줄(시계·배터리) 아래로 웹이 깔려도 글 제목칸(제목·글쓴이·댓글 버튼)은 줄 밖에 두어 가려지거나 안 눌리는 일이 없게
      '.gallview-tit-box{padding-right:max(12px,env(safe-area-inset-right))!important;padding-left:max(12px,env(safe-area-inset-left))!important}',
      // 펌글: 본문 안의 인용 박스(.crosspost-view)에는 원본 글의 제목칸·본문이 한 번 더 들어 있음 → 본 글용 규칙(메타 세로 쌓기, 세로 줄·컨트롤바 여백, 최소 높이)을 박스 안에서는 되돌림
      // (바깥 본문이 이미 세로 줄·막대 폭만큼 안쪽에 있으므로 박스 안에서 또 비우면 이중으로 좁아짐)
      // 컨트롤바를 접은 듀오: 제목칸도 옆 줄까지 씀
      'html.dcapp-duofull .gallview-tit-box{padding-right:12px!important;padding-left:12px!important}',
      '.thum-txtin .crosspost-view{box-sizing:border-box!important;max-width:100%!important;overflow:hidden!important}',
      '.thum-txtin .crosspost-view .gallview-tit-box{padding-left:12px!important;padding-right:12px!important}',
      '.thum-txtin .crosspost-view .gallview-tit-box .btm ul.ginfo2{display:flex!important;flex-wrap:wrap!important;align-items:center!important;column-gap:6px!important;row-gap:4px!important}',
      '.thum-txtin .crosspost-view .gallview-tit-box .btm ul.ginfo2>li{display:inline-flex!important;align-items:center!important;white-space:nowrap!important}',
      'html .thum-txt .thum-txtin .crosspost-view .gall-thum-btm .thum-txtin{border-left:0!important;border-right:0!important}',
      '.thum-txtin .crosspost-view .thum-txt{min-height:0!important}',
      // 듀오 옆 세로 줄(시계·배터리)이 있을 때: 글자는 줄 안쪽으로 (사진·영상은 줄 아래까지 그대로 깔림)
      // 박스(배경)는 화면 끝까지 채우고 글자만 줄 안쪽으로: 투명 테두리를 줄 폭만큼 둠 (배경은 테두리 밑까지 깔리고, 원래 안쪽 여백은 그대로)
      'html.dcapp-duocol .gall-detail-lnktb,html.dcapp-duocol .thum-txtin,html.dcapp-duocol li.comment,html.dcapp-duocol li.comment-add{box-sizing:border-box!important;border-left:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)) solid transparent!important;border-right:max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)) solid transparent!important}',
      // 글 목록: 제목이 줄어들어도(…) [댓글수]는 항상 보이게, 시간은 줄 안쪽 끝에 (위의 테두리로 줄 폭만큼 안쪽에서 끝남)
      // 글 목록 줄은 display:table;width:100% 라서 테두리를 더하면 폭이 그만큼 커져 오른쪽으로 밀림 → 테두리를 폭 안에 포함
      'html.dcapp-duocol ul.gall-detail-lst > li .gall-detail-lnktb{box-sizing:border-box!important;width:100%!important}',
      'html.dcapp-duocol ul.gall-detail-lst > li .subject-add .subjectin{min-width:0!important;flex:0 1 auto!important}',
      'html.dcapp-duocol .dcapp-cmt{flex:none!important}',
      // 세로 줄 영역은 웹 화면에서 터치되지 않게 (투명 막이 터치를 받아 아래 페이지로 안 넘김). 네이티브 컨트롤바는 이 위에 따로 떠 있어 그대로 조작됨
      'html.dcapp-duocol::before{content:"";position:fixed;top:0;bottom:0;right:0;width:max(env(safe-area-inset-right),var(--dcapp-safe-r,0px));z-index:2147483646;touch-action:none;pointer-events:auto}',
      'html.dcapp-duocol::after{content:"";position:fixed;top:0;bottom:0;left:0;width:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px));z-index:2147483646;touch-action:none;pointer-events:auto}',
      // 돌려서 줄이 왼쪽에 생긴 상태: 글자 여백은 왼쪽이 아니라 오른쪽으로 (컨트롤바가 오른쪽 여백에 들어가게)
      'html.dcapp-duoflip .gall-detail-lnktb,html.dcapp-duoflip .thum-txtin,html.dcapp-duoflip li.comment,html.dcapp-duoflip li.comment-add{border-left:0!important}',
      'html.dcapp-duoflip-r .gall-detail-lnktb,html.dcapp-duoflip-r .thum-txtin,html.dcapp-duoflip-r li.comment,html.dcapp-duoflip-r li.comment-add{border-right:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)) solid transparent!important}',
      // 글 아래 목록보기·수정·삭제 버튼 줄: 오른쪽 끝(삭제)이 세로 줄 터치 차단막 밑에 깔려 안 눌림 → 다른 글자칸처럼 줄 밖으로
      'html.dcapp-duocol .btn-justify-area{box-sizing:border-box!important;border-left:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)) solid transparent!important;border-right:max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)) solid transparent!important}',
      'html.dcapp-duoflip .btn-justify-area{border-left:0!important}',
      'html.dcapp-duoflip-r .btn-justify-area{border-right:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)) solid transparent!important}',
      // 세로 컨트롤바가 페이지 위에 떠 있는 화면(일반 폰·아이패드·분할): 수정·삭제 줄을 바 폭만큼 비움 (앱이 --dcapp-bar-l/r 값을 넣어 줌)
      '.dcapp-btnrow,.view-btn-box,.gallview-btn-box{box-sizing:border-box!important;border-left:var(--dcapp-bar-l,0px) solid transparent!important;border-right:var(--dcapp-bar-r,0px) solid transparent!important}',
      'html.dcapp-duocol .dcapp-btnrow,html.dcapp-duocol .view-btn-box,html.dcapp-duocol .gallview-btn-box{box-sizing:border-box!important;border-left:max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-l,0px)) solid transparent!important;border-right:max(max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)),var(--dcapp-bar-r,0px)) solid transparent!important}',
      'html.dcapp-duoflip .dcapp-btnrow,html.dcapp-duoflip .view-btn-box,html.dcapp-duoflip .gallview-btn-box{border-left:var(--dcapp-bar-l,0px) solid transparent!important}',
      'html.dcapp-duoflip-r .dcapp-btnrow,html.dcapp-duoflip-r .view-btn-box,html.dcapp-duoflip-r .gallview-btn-box{border-right:max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-r,0px)) solid transparent!important}',
      // 오른쪽 세로 컨트롤바가 글 목록 위에 떠 있을 때(듀오 옆 세로 줄이 없는 가로 상태바·일반 화면): 댓글 수·작성시간·제목을 막대 밖으로
      'html.dcapp-barr:not(.dcapp-duocol) ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.rt.dcapp-cmtbadge{right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      'html.dcapp-barr:not(.dcapp-duocol) ul.gall-detail-lst:not(.thum):not(.sch-comment) > li a.lt ul.ginfo > li.dcapp-time{right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      'html.dcapp-barr:not(.dcapp-duocol) ul.gall-detail-lst > li .gall-detail-lnktb{box-sizing:border-box!important;width:100%!important;border-right:var(--dcapp-bar-r,0px) solid transparent!important}',
      // 오른쪽에 떠 있는 세로 컨트롤바: 댓글 정렬 바와 각 댓글의 ⋯ · ⓧ 버튼은 막대 밖으로 옮기고, 댓글 글자는 막대 폭까지만 비움
      // (디시의 오른쪽 여백 12px에 더하지 않고 둘 중 큰 값 → 막대가 없으면 원래 그대로)
      '#comment_box .all-comment-lst li.comment:not(.ad),#comment_box .all-comment-lst li.comment-add{box-sizing:border-box!important;padding-right:max(12px,var(--dcapp-bar-r,0px))!important}',
      // 듀오: 댓글 칸이 이미 옆 세로 줄 폭만큼 테두리로 안쪽에 있으므로, 막대가 줄보다 더 가리는 만큼만
      'html.dcapp-duocol #comment_box .all-comment-lst li.comment:not(.ad),html.dcapp-duocol #comment_box .all-comment-lst li.comment-add{padding-right:max(12px,var(--dcapp-bar-r,0px) - max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)))!important}',
      'html.dcapp-duoflip-r #comment_box .all-comment-lst li.comment:not(.ad),html.dcapp-duoflip-r #comment_box .all-comment-lst li.comment-add{padding-right:max(12px,var(--dcapp-bar-r,0px) - max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))!important}',
      '#comment_box .all-comment-tit{box-sizing:border-box!important;padding-right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      // 왼쪽에 떠 있는 세로 컨트롤바(좌우반전, 분할 화면 왼쪽 창): 본문·댓글·글 목록 글자를 막대 폭만큼 오른쪽으로 (html.dcapp-barl은 앱이 막대가 왼쪽일 때만 붙임)
      // 글 머리(댓글 수·스크랩 버튼)·홈 순위 카드·갤로그도 오른쪽 세로 컨트롤바 자리를 비움 (없으면 막대에 가렸음)
      'html.dcapp-barr:not(.dcapp-duocol) .gallview-tit-box,html.dcapp-barr:not(.dcapp-duocol) .main-wrapping,html.dcapp-barr:not(.dcapp-duocol) .gallog_wrap,html.dcapp-barr:not(.dcapp-duocol) #top.gallog_wrap{box-sizing:border-box!important;border-right:var(--dcapp-bar-r,0px) solid transparent!important}',
      // 듀오 옆 세로 줄 안에 컨트롤바가 있을 때(막대 폭은 0으로 옴): 홈 순위 카드의 숫자·탭이 줄 밑에 깔리지 않게 줄 폭만큼
      'html.dcapp-duocol .main-wrapping{box-sizing:border-box!important;border-left:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)) solid transparent!important;border-right:max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)) solid transparent!important}',
      'html.dcapp-duoflip .main-wrapping{border-left:0!important}',
      'html.dcapp-duoflip-r .main-wrapping{border-right:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)) solid transparent!important}',
      // 듀오 옆 세로 줄(시계) 아래로 웹이 깔릴 때(컨트롤바를 가로로 쓰는 경우) 맨 위의 탭 줄은 줄 밖에 (홈 실북갤·흥한갤, 관리 내역)
      'html:not(.dcapp-duocol):not(.dcapp-barr) .dcapp-hc-top{margin-right:var(--dcapp-safe-r,0px)!important}',
      'html:not(.dcapp-duocol):not(.dcapp-barr).dcapp-managehistory .tab-twoline{padding-right:calc(12px + var(--dcapp-safe-r,0px))!important}',
      // 오른쪽에 떠 있는 세로 컨트롤바: 본문(펌글 인용 박스 포함) 글자를 막대 폭만큼 안쪽으로 (html.dcapp-barr은 앱이 막대가 오른쪽일 때만 붙임)
      'html.dcapp-barr:not(.dcapp-duocol):not(.dcapp-duoflip-r) .thum-txtin{box-sizing:border-box!important;border-right:var(--dcapp-bar-r,0px) solid transparent!important}',
      'html.dcapp-barl:not(.dcapp-duocol) .thum-txtin,html.dcapp-barl:not(.dcapp-duocol) .gall-detail-lnktb,html.dcapp-barl:not(.dcapp-duocol) .btn-justify-area{box-sizing:border-box!important;border-left:var(--dcapp-bar-l,0px) solid transparent!important}',
      'html.dcapp-barl:not(.dcapp-duocol) ul.gall-detail-lst > li .gall-detail-lnktb{width:100%!important}',
      'html.dcapp-barl:not(.dcapp-duocol) #comment_box .all-comment-lst li.comment:not(.ad),html.dcapp-barl:not(.dcapp-duocol) #comment_box .all-comment-lst li.comment-add,html.dcapp-barl:not(.dcapp-duocol) #comment_box .all-comment-tit,html.dcapp-barl:not(.dcapp-duocol) #comment_box .update-re{box-sizing:border-box!important;border-left:var(--dcapp-bar-l,0px) solid transparent!important}',
      'html.dcapp-duocol #comment_box .all-comment-tit{padding-right:calc(12px + max(max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duoflip-r #comment_box .all-comment-tit{padding-right:calc(12px + max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-r,0px)))!important}',
      // PC 미러의 ⋯(.dcm-more-wrap)는 ⓧ(.comment-del)와 늘 같은 규칙을 씀 (따로 계산하면 듀오·세로 컨트롤바에서 세로 줄이 어긋남)
      '#comment_box .all-comment-lst li .comment-more,#comment_box .all-comment-lst li .comment-del,#comment_box .all-comment-lst li .dcm-more-wrap{right:calc(8px + var(--dcapp-bar-r,0px))!important}',
      // 듀오: 댓글 칸이 이미 옆 세로 줄 폭만큼 테두리로 안쪽에 있으므로, 막대가 줄보다 더 가리는 만큼만 옮김
      'html.dcapp-duocol #comment_box .all-comment-lst li .comment-more,html.dcapp-duocol #comment_box .all-comment-lst li .comment-del,html.dcapp-duocol #comment_box .all-comment-lst li .dcm-more-wrap{right:calc(8px + max(0px,var(--dcapp-bar-r,0px) - max(env(safe-area-inset-right),var(--dcapp-safe-r,0px))))!important}',
      'html.dcapp-duoflip-r #comment_box .all-comment-lst li .comment-more,html.dcapp-duoflip-r #comment_box .all-comment-lst li .comment-del,html.dcapp-duoflip-r #comment_box .all-comment-lst li .dcm-more-wrap{right:calc(8px + max(0px,var(--dcapp-bar-r,0px) - max(env(safe-area-inset-left),var(--dcapp-safe-l,0px))))!important}',
      // 댓글 아래 페이지 이동(이전 · 2/5 · 다음 · 페이지 선택): 디시의 네모 칸 대신 둥근 알약 버튼. 오른쪽에 뜬 컨트롤바·듀오 옆 줄은 비우고 남는 폭 가운데에 둠
      '#comment_box .paging.alg-ct{display:flex!important;flex-wrap:wrap!important;align-items:center!important;justify-content:center!important;gap:8px!important;box-sizing:border-box!important;padding:12px calc(12px + var(--dcapp-bar-r,0px)) 12px calc(12px + var(--dcapp-bar-l,0px))!important;border-top:1px solid #eceef5!important}',
      'html.dcapp-duocol #comment_box .paging.alg-ct{padding-left:calc(12px + max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-l,0px)))!important;padding-right:calc(12px + max(max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duoflip #comment_box .paging.alg-ct{padding-left:calc(12px + var(--dcapp-bar-l,0px))!important}',
      'html.dcapp-duoflip-r #comment_box .paging.alg-ct{padding-right:calc(12px + max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-r,0px)))!important}',
      '#comment_box .paging.alg-ct .ctr{display:inline-flex!important;align-items:center!important;gap:6px!important;margin:0!important;padding:0!important}',
      '#comment_box .paging.alg-ct .prev,#comment_box .paging.alg-ct .next{position:relative!important;display:inline-block!important;width:44px!important;height:36px!important;margin:0!important;border:0!important;border-radius:18px!important;background:rgba(120,120,128,.12)!important}',
      '#comment_box .paging.alg-ct .prev::after,#comment_box .paging.alg-ct .next::after{content:""!important;position:absolute!important;top:50%!important;left:50%!important;box-sizing:border-box!important;width:9px!important;height:9px!important;background:none!important;border:solid #3b4890!important}',
      '#comment_box .paging.alg-ct .prev::after{border-width:0 0 2px 2px!important;transform:translate(-35%,-50%) rotate(45deg)!important}',
      '#comment_box .paging.alg-ct .next::after{border-width:2px 2px 0 0!important;transform:translate(-65%,-50%) rotate(45deg)!important}',
      '#comment_box .paging.alg-ct a[href="javascript:;"]{opacity:.4!important}',
      '#comment_box .paging.alg-ct .pgnum{display:inline-flex!important;align-items:center!important;justify-content:center!important;box-sizing:border-box!important;min-width:60px!important;height:36px!important;margin:0!important;padding:0 14px!important;border-radius:18px!important;background:rgba(59,72,144,.1)!important;color:#6e6e76!important;font-size:14px!important;font-weight:600!important;line-height:1!important;font-variant-numeric:tabular-nums}',
      '#comment_box .paging.alg-ct .pgnum strong{margin-right:1px;color:#3b4890!important;font-weight:700!important}',
      '#comment_box .paging.alg-ct .rt{position:static!important;transform:none!important;margin:0!important}',
      '#comment_box .paging.alg-ct .sel-box{position:relative!important;display:inline-block!important;height:36px!important;margin:0!important;border:0!important;border-radius:18px!important;background:rgba(120,120,128,.12)!important;overflow:hidden!important}',
      '#comment_box .paging.alg-ct .sel-box label{display:none!important}',
      '#comment_box .paging.alg-ct .sel{-webkit-appearance:none!important;appearance:none!important;display:block!important;height:36px!important;margin:0!important;padding:0 30px 0 15px!important;border:0!important;border-radius:18px!important;background:transparent!important;color:#222!important;font-family:inherit!important;font-size:13px!important;font-weight:600!important;letter-spacing:0!important;direction:ltr!important;outline:0!important}',
      '#comment_box .paging.alg-ct .sel-box::after{content:""!important;position:absolute!important;top:50%!important;right:13px!important;box-sizing:border-box!important;width:7px!important;height:7px!important;background:none!important;border:solid #8a8a90!important;border-width:0 2px 2px 0!important;transform:translateY(-75%) rotate(45deg)!important;pointer-events:none}',
      'html.darkmode #comment_box .paging.alg-ct{border-top-color:#3a3a3d!important;background:transparent!important}',
      'html.darkmode #comment_box .paging.alg-ct .prev,html.darkmode #comment_box .paging.alg-ct .next,html.darkmode #comment_box .paging.alg-ct .sel-box{background:rgba(120,120,128,.28)!important}',
      'html.darkmode #comment_box .paging.alg-ct .prev::after,html.darkmode #comment_box .paging.alg-ct .next::after{border-color:#9db0ff!important}',
      'html.darkmode #comment_box .paging.alg-ct .pgnum{background:rgba(157,176,255,.16)!important;color:#a5a5ab!important}',
      'html.darkmode #comment_box .paging.alg-ct .pgnum strong{color:#9db0ff!important}',
      'html.darkmode #comment_box .paging.alg-ct .sel{background:transparent!important;color:#eee!important}',
      // 페이지 이동 위의 아랫머리(댓글 수 · 본문 · 댓글 위로)도 오른쪽 컨트롤바 밖으로
      '#comment_box .update-re{box-sizing:border-box!important;padding-right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      '#comment_box .update-re .rt{right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      'html.dcapp-duocol #comment_box .update-re{padding-right:calc(12px + max(max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duocol #comment_box .update-re .rt{right:calc(12px + max(max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duoflip-r #comment_box .update-re{padding-right:calc(12px + max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duoflip-r #comment_box .update-re .rt{right:calc(12px + max(max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duoflip::before{width:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px))!important}',
      // 화면 전체 폭으로 뜨는 창(디시콘 정보 등)은 세로 줄 밑으로 깔려 오른쪽 끝 버튼(사용·X)이 터치 차단막에 막힘 → 창 안쪽을 줄 밖으로 비움
      'html.dcapp-duocol .layer-center-popup.full{box-sizing:border-box!important;padding-left:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px))!important;padding-right:max(env(safe-area-inset-right),var(--dcapp-safe-r,0px))!important}',
      'html.dcapp-duoflip .layer-center-popup.full{padding-left:0!important}',
      'html.dcapp-duoflip-r .layer-center-popup.full{padding-right:max(env(safe-area-inset-left),var(--dcapp-safe-l,0px))!important}',
      // 디시콘 정보 창(#dcconPop, v353): 다른 띠·정렬바보다 위, 상단바 밑으로 안 잘리게(--dcapp-top), 앱 카드 모양, 설명과 스티커 사이 빈 간격 줄임
      '#dcconPop.layer-center-popup{z-index:2147483647!important;padding-top:calc(var(--dcapp-top,0px) + 16px)!important;padding-bottom:16px!important;box-sizing:border-box!important;background-color:rgba(0,0,0,.4)!important;text-align:center!important}',
      '#dcconPop.layer-center-popup::after{display:none!important}',
      '#dcconPop .layer-popup-inner{display:block!important;vertical-align:top!important;width:calc(100% - 24px)!important;max-width:460px!important;margin:0 auto!important;background:#fff!important;border-radius:18px!important;overflow:hidden!important;box-shadow:0 12px 32px rgba(0,0,0,.2)!important;text-align:left!important;white-space:normal!important;font-size:14px!important}',
      '#dcconPop .pp-box,#dcconPop .dccon-info-wrap{background:#fff!important;height:auto!important;min-height:0!important;padding-bottom:0!important}',
      '#dcconPop .dccon-caption-box > *,#dcconPop .dccon-caption-box div{height:auto!important;min-height:0!important;max-height:none!important;padding-bottom:0!important;margin-bottom:0!important}',
      '#dcconPop .dccon-caption-box br{display:none!important}',
      '#dcconPop .dccon-caption-box + div:empty,#dcconPop .dccon-price-box:empty{display:none!important}',
      '#dcconPop .pp-tit-box{border-bottom:0!important;padding:0!important}',
      '#dcconPop .pp-tit2{padding:14px 56px 10px 18px!important;font-size:17px!important;font-weight:700!important;color:#222!important;letter-spacing:-.3px!important}',
      '#dcconPop .pp-tit-box .rt{position:absolute!important;right:14px!important;top:14px!important;transform:none!important}',
      '#dcconPop .btn-x-close{position:relative!important;display:block!important;width:30px!important;height:30px!important;border-radius:15px!important;background:#eef0f5!important;background-image:none!important;transform:none!important;overflow:hidden!important}',
      '#dcconPop .btn-x-close::before,#dcconPop .btn-x-close::after{content:""!important;position:absolute!important;left:50%!important;top:50%!important;width:14px!important;height:2px!important;margin:-1px 0 0 -7px!important;background:#555!important;border-radius:1px!important;transform:rotate(45deg)!important}',
      '#dcconPop .btn-x-close::after{transform:rotate(-45deg)!important}',
      '#dcconPop .dccon-caption-box{background:#fff!important;padding:0 18px!important;border:0!important;height:auto!important;min-height:0!important;margin:0!important}',
      '#dcconPop .dccon-caption-box .top-info{display:flex!important;align-items:flex-start!important;gap:14px!important;overflow:visible!important;height:auto!important;min-height:0!important;max-height:none!important;padding:0!important;margin:0!important}',
      '#dcconPop .dccon-caption-box .top-info::after{display:none!important}',
      '#dcconPop .dccon-caption-box .top-tit{flex:1 1 auto!important;min-width:0!important;height:auto!important;min-height:0!important;max-height:none!important;padding:0!important;margin:0!important}',
      '#dcconPop .dccon-caption-box .thum-img{float:none!important;flex:0 0 88px!important;width:88px!important;height:88px!important;margin:0!important;border-radius:14px!important;overflow:hidden!important;background:#f2f2f7!important}',
      '#dcconPop .dccon-caption-box .thum-img::after{display:none!important}',
      '#dcconPop .dccon-caption-box .thum-img img{width:100%!important;height:100%!important;object-fit:contain!important}',
      '#dcconPop .dccon-caption-box .top-tit .name{font-size:16px!important;font-weight:700!important;color:#222!important;margin:0!important;padding:0!important}',
      '#dcconPop .dccon-caption-box .make{margin:4px 0 0!important;padding:0!important}',
      '#dcconPop .dccon-caption-box .make span{font-size:12px!important;color:#8e8e93!important}',
      '#dcconPop .dccon-caption-box .make .lnk{color:#3b4890!important;text-decoration:none!important}',
      '#dcconPop .dccon-caption-box .txt{font-size:13px!important;color:#555!important;margin:6px 0 0!important;padding:0!important;height:auto!important;min-height:0!important;max-height:none!important;letter-spacing:-.2px!important}',
      '#dcconPop .dccon-btn-box{position:static!important;margin:12px 0 0!important;padding:0 18px!important;height:auto!important;min-height:0!important;border-bottom:0!important;text-align:left!important;background:#fff!important}',
      '#dcconPop .dccon-btn-box .btn-buy,#dcconPop .dccon-btn-box button{display:block!important;width:100%!important;height:38px!important;border:0!important;border-radius:12px!important;background:#3b4890!important;color:#fff!important;font-size:15px!important;font-weight:700!important;padding:0!important;letter-spacing:0!important}',
      '#dcconPop .dccon-img-slider{padding:14px 10px 16px!important;height:auto!important;background:#fff!important}',
      '#dcconPop #swiper-dccon-detail,#dcconPop .dccon-img-lst-wrap{height:auto!important}',
      '#dcconPop .dccon-img-lst{height:auto!important;line-height:0!important;font-size:0!important;background:none!important}',
      '#dcconPop .dccon-img-lst li{padding:6px!important}',
      '#dcconPop .dccon-img-lst li .sm-img{display:block!important;border-radius:14px!important;overflow:hidden!important;background:#f7f7fa!important}',
      '#dcconPop .dccon-img-lst li .sm-img img{border:0!important;border-radius:14px!important}',
      '#dcconPop .dccon-img-lst li.on .sm-img img{border:2px solid #3b4890!important}',
      'html.darkmode #dcconPop .layer-popup-inner,html.darkmode #dcconPop .pp-box,html.darkmode #dcconPop .dccon-caption-box,html.darkmode #dcconPop .dccon-btn-box,html.darkmode #dcconPop .dccon-img-slider{background:#1c1c1e!important}',
      'html.darkmode #dcconPop .pp-tit2,html.darkmode #dcconPop .dccon-caption-box .top-tit .name{color:#f2f2f7!important}',
      'html.darkmode #dcconPop .dccon-caption-box .txt{color:#aeaeb2!important}',
      'html.darkmode #dcconPop .dccon-caption-box .make span{color:#8e8e93!important}',
      'html.darkmode #dcconPop .dccon-caption-box .make .lnk{color:#9db0ff!important}',
      'html.darkmode #dcconPop .dccon-caption-box .thum-img{background:#2c2c2e!important}',
      'html.darkmode #dcconPop .btn-x-close{background:#3a3a3c!important}',
      'html.darkmode #dcconPop .btn-x-close::before,html.darkmode #dcconPop .btn-x-close::after{background:#e5e5ea!important}',
      'html.darkmode #dcconPop .dccon-img-lst li .sm-img{background:#2c2c2e!important}',
      'html.darkmode #dcconPop .dccon-btn-box .btn-buy,html.darkmode #dcconPop .dccon-btn-box button{background:#5a6ad0!important}',
      'html.dcapp-duoflip::after{width:0!important}',
      '.gallview-tit-box .btm{margin-top:8px!important}',
      // 페이지 전체가 좌우로 넘쳐 밀리지 않게 (말머리 탭 등 개별 요소의 가로 스크롤은 그대로)
      'html,body{overflow-x:hidden!important;max-width:100%!important}',
      '.thum-txtin{font-size:16px!important;line-height:1.7!important;word-break:keep-all;overflow-wrap:anywhere}',
      // 펌글 인용 박스 등 본문 안의 칸·표가 고정 폭이면 본문 폭을 넘어 막대 밑까지 나감 → 본문 폭 안으로
      '.thum-txtin div,.thum-txtin table,.thum-txtin blockquote{max-width:100%!important;box-sizing:border-box!important}',
      'li.comment .txt,li.comment-add .txt{font-size:14px!important}',
      // 대댓글 앞 표시: 디시 파란 'ㄴ' 스프라이트(contents.css .all-comment-lst .comment-add::before) 대신 작은 직각 └ 헤어라인 (닉네임 줄 높이, 1px 회색)
      'li.comment-add::before{content:""!important;display:block!important;position:absolute!important;left:20px!important;top:9px!important;width:8px!important;height:8px!important;box-sizing:border-box!important;background:none!important;border:0!important;border-left:1px solid rgba(0,0,0,.2)!important;border-bottom:1px solid rgba(0,0,0,.2)!important;border-radius:0!important}',
      'html.darkmode li.comment-add::before{border-left-color:rgba(255,255,255,.26)!important;border-bottom-color:rgba(255,255,255,.26)!important}',
      // 고닉·반고닉·매니저 아이콘 축소 (힛갤로콘 아이콘 제외): transform은 그려지는 모양만 줄이고 스프라이트 background-position은 건드리지 않음.
      // 레이아웃 박스(14px)의 오른쪽 여백을 0으로 두어 축소된 아이콘(10.5px) 뒤에 약 3.5px 간격이 남아 구분선(|)과 겹치지 않게 함
      '.sp-nick:not(.sp_hitnickcon),.gonick:not(.sp_hitnickcon),.nogonick:not(.sp_hitnickcon),.m-gonick:not(.sp_hitnickcon),.m-nogonick:not(.sp_hitnickcon),.sub-gonick:not(.sp_hitnickcon),.sub-nogonick:not(.sp_hitnickcon){transform:scale(.75)!important;transform-origin:left center!important;margin-right:-1.5px!important}',
      // 본문이 짧아도 글목록 5칸 정도(약 300px)는 보이게 (댓글 영역이 위로 붙지 않도록)
      '.thum-txt{min-height:300px!important}',
      // 같은 문단에 연달아 있는 두 디시콘만 한 줄로. 좁은 분할 창에서는 각각 절반까지 줄인다.
      ':is(#dcapp-m,body) .thum-txtin :is(p,div,span):has(>.written_dccon:first-child+.written_dccon:last-child)>.written_dccon{display:inline-block!important;vertical-align:top!important;float:none!important;margin:0!important;max-width:50%!important}',
      ':is(#dcapp-m,body) .thum-txtin .cont.dccon:has(>.cont-inr+.cont-inr){display:inline-flex!important;flex-wrap:nowrap!important;max-width:100%!important}',
      ':is(#dcapp-m,body) .thum-txtin .cont.dccon:has(>.cont-inr+.cont-inr)>.cont-inr{max-width:50%!important;min-width:0!important}',
      '.thum-txtin img:not(.written_dccon){max-width:100%!important;height:auto!important}',
      // 매니저 차단 이미지: 디시의 흐릿한 안내 그림 대신 누를 수 있는 카드. 펼친 뒤에는 디시가 원본을 감싼 칸의 숨김을 풂
      '.thum-txtin button.btn_img_block{display:flex!important;align-items:center!important;justify-content:center!important;box-sizing:border-box!important;width:100%!important;max-width:360px!important;min-height:96px!important;height:auto!important;margin:6px 0!important;padding:16px!important;border:1px dashed rgba(128,128,128,.55)!important;border-radius:12px!important;background:rgba(128,128,128,.10)!important;-webkit-appearance:none!important;cursor:pointer}',
      '.thum-txtin button.btn_img_block img{display:none!important}',
      '.thum-txtin button.btn_img_block::after{content:"매니저가 차단한 이미지\\A눌러서 보기";white-space:pre-line;text-align:center;font:600 14px/1.7 -apple-system,sans-serif;color:#6b6b73}',
      '.thum-txtin button.btn_img_block[data-dcapp-opened]{display:none!important}',
      '.thum-txtin [data-dcapp-mgr-closed]{display:none!important}',
      'html.darkmode .thum-txtin button.btn_img_block::after{color:#c7c7cc}',
      '.thum-txtin video,.thum-txtin iframe{max-width:100%!important}',
      // 스포일러 글: 경고 칸(#spoiler) 또는 흐려진 본문(.dcapp-spo-blur)을 누르기 전까지 본문을 흐리게 (내부 링크·사진 오동작은 차단, 블러 영역 탭 시 해제)
      '.thum-txtin > .dcapp-spo-blur{display:block!important;padding:0!important;margin:0!important;filter:blur(22px)!important;-webkit-filter:blur(22px)!important;clip-path:inset(0)!important;pointer-events:auto!important;cursor:pointer!important;-webkit-user-select:none!important;user-select:none!important}',
      '.thum-txtin > .dcapp-spo-blur *{pointer-events:none!important}',
      '.thum-txtin #spoiler{cursor:pointer}',
      // 본문 사진 길게 누르면 iOS 기본 메뉴(사진 저장 등) 대신 앱 차단 메뉴
      '.thum-txtin img,.thum-txtin video.dc_mv{-webkit-touch-callout:none!important;-webkit-user-select:none!important;user-select:none!important}',
      // 본문 사진 차단: 그 사진만 가림 (.dcapp-imgblk = 사진을 감싼 칸, applyImageBlocks가 만듦). 블러 또는 회색 칸, 짧게 누르면 잠깐 보임
      '.dcapp-imgblk{display:inline-block;position:relative;max-width:100%;line-height:0;vertical-align:top}',
      '.dcapp-imgblk-badge{display:none;position:absolute;left:50%;top:50%;transform:translate(-50%,-50%);white-space:nowrap;font-size:13px;line-height:1.2;font-weight:600;letter-spacing:0;color:#fff;background:rgba(0,0,0,.55);padding:8px 14px;border-radius:16px;pointer-events:none}',
      '.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"]) > .dcapp-imgblk-badge{display:block}',
      '.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"])[data-dcapp-style="blur"] > img,.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"])[data-dcapp-style="blur"] > video{filter:blur(22px) brightness(.82)!important;-webkit-filter:blur(22px) brightness(.82)!important}',
      '.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"]){overflow:hidden;border-radius:8px}',
      '.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"])[data-dcapp-style="gray"]{background:#c7c7cc}',
      '.darkmode .dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"])[data-dcapp-style="gray"]{background:#3a3a3c}',
      '.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"])[data-dcapp-style="gray"] > img,.dcapp-imgblk[data-dcapp-blocked="1"]:not([data-dcapp-img-revealed="1"])[data-dcapp-style="gray"] > video{visibility:hidden!important}',
      // 생김새·유사 이미지 판별 중에는 배지 없이 먼저 가려 두어 차단 사진이 순간적으로 비치는 현상 방지
      '.dcapp-imgblk[data-dcapp-checking="1"]{overflow:hidden;border-radius:8px}',
      '.dcapp-imgblk[data-dcapp-checking="1"][data-dcapp-style="blur"] > img,.dcapp-imgblk[data-dcapp-checking="1"][data-dcapp-style="blur"] > video{filter:blur(22px) brightness(.88)!important;-webkit-filter:blur(22px) brightness(.88)!important}',
      '.dcapp-imgblk[data-dcapp-checking="1"][data-dcapp-style="gray"]{background:#c7c7cc}',
      '.darkmode .dcapp-imgblk[data-dcapp-checking="1"][data-dcapp-style="gray"]{background:#3a3a3c}',
      '.dcapp-imgblk[data-dcapp-checking="1"][data-dcapp-style="gray"] > img,.dcapp-imgblk[data-dcapp-checking="1"][data-dcapp-style="gray"] > video{visibility:hidden!important}',
      // 경고 칸 아래쪽 안내 (디시 사진에는 '스크롤 해주세요'라고만 적혀 있어서, 눌러야 풀린다는 걸 알려 줌)
      // 스포일러 경고 칸: 디시 경고 그림 대신 앱 스타일 카드 (문구 + 탭하여 보기, 다크모드). 누르면 보이는 동작(revealSpoiler)은 그대로
      '.thum-txtin #spoiler{height:auto!important;min-height:0!important;max-height:none!important;padding:0!important;margin:0 0 10px!important;background:none!important;border:0!important;box-sizing:border-box!important}',
      '.thum-txtin #spoiler *{display:none!important;height:auto!important;min-height:0!important;max-height:none!important;background-image:none!important}',
      '.thum-txtin #spoiler > .spoiler-wrap{display:flex!important;position:relative!important;height:auto!important;min-height:0!important;box-sizing:border-box!important;display:flex!important;flex-direction:row!important;align-items:center!important;justify-content:center!important;gap:8px!important;padding:9px 14px!important;margin:0 0 10px!important;border-radius:12px!important;background:#f2f3f8!important;text-align:center!important}',
      '.thum-txtin #spoiler > .spoiler-wrap::before{content:"스포일러 주의";font-size:14px;font-weight:700;line-height:1.2;color:#222;letter-spacing:0;white-space:nowrap}',
      '.thum-txtin #spoiler > .spoiler-wrap::after{content:"탭하여 보기";position:static;transform:none;font-size:12px;font-weight:600;line-height:1.2;color:#3b4890;padding:4px 10px;border-radius:999px;background:rgba(59,72,144,.10);letter-spacing:0;white-space:nowrap}',
      'html.darkmode .thum-txtin #spoiler > .spoiler-wrap{background:#2c2c2e!important}',
      'html.darkmode .thum-txtin #spoiler > .spoiler-wrap::before{color:#e5e5ea}',
      'html.darkmode .thum-txtin #spoiler > .spoiler-wrap::after{color:#9db0ff;background:rgba(157,176,255,.14)}',
      '.gall-thum-btm{padding-top:14px!important}',
      // 댓글 입력 칸: 한 줄에서 시작해 줄이 늘면 같이 커지고, 10줄을 넘으면 스크롤 (높이는 fitCommentBox가 맞춤)
      '#comment_memo.comment-caption{min-height:44px!important;resize:none!important;white-space:pre-wrap!important;padding:12px 8px!important;box-sizing:border-box!important;line-height:20px!important}',
      // 디시가 글·댓글 등록을 막을 때(차단된 IP 등) 띄우는 안내 창은 안 보이게 — 앱이 같은 문구를 따로 띄우고 이전 화면으로 돌아감
      '#ip_not_popup{display:none!important}',
      // 앱 댓글 입력창을 쓰면: 글 아래 댓글창은 한 줄 입력칸 모양으로 (닉네임·비밀번호·코드·디시콘·등록은 앱 입력창에 있음). 글자콘 창은 화면 밖에 두고 앱이 조작
      'html.dcapp-nc .comment-write{border:0!important;background:transparent!important}',
      // 컨트롤바가 세로 막대일 때: 댓글 입력칸을 화면(분할이면 글 화면) 아래에 고정 — 입력칸만 (댓글 수·새로고침·본문·댓글 위로 머리글은 없음)
      // 입력칸은 화면 아래에 고정하되, 원래 자리에는 '글 목록' 띠를 남겨 댓글과 아래 글 목록이 섞여 보이지 않게
      'html.dcapp-nc.dcapp-pin .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm){position:relative!important;display:flex!important;align-items:center!important;box-sizing:border-box!important;height:44px!important;min-height:0!important;padding:0 14px!important;background:#e9ebf2!important;border-top:1px solid #d3d6e0!important;border-bottom:1px solid #d3d6e0!important}',
      'html.dcapp-pin .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm)::after{content:"▼ 글 목록";display:inline-flex;align-items:center;box-sizing:border-box;height:28px;padding:0 14px;border:1px solid #d3d6e0;border-radius:14px;background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.06);font-size:13px;line-height:1;font-weight:700;color:#6b6f80}',
      'html.dcapp-pin .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm) .comment-write{position:fixed!important;left:0!important;right:0!important;bottom:0!important;z-index:9000!important;padding:8px 12px 22px!important;background:#f9fafc!important;border-top:1px solid #e1e3ea!important;box-sizing:border-box!important}',
      'html.darkmode.dcapp-nc.dcapp-pin .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm){background:#2a2a2d!important;border-color:#3d3d40!important}',
      'html.darkmode.dcapp-pin .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm)::after{color:#9a9ca6;background:#2c2c2e;border-color:#48484c;box-shadow:none}',
      'html.darkmode.dcapp-pin .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm) .comment-write{background:#1c1c1e!important;border-top-color:#2c2c2e!important}',
      'html.dcapp-pin body{padding-bottom:84px!important}',
      // 평소(댓글 등록을 시도해 체크가 필요해지기 전)에는 댓글 밑 Cloudflare 확인 상자를 보이지 않게: display:none은 Turnstile이 멈추므로 높이 0 + 잘라내기로 숨김 (자동 통과는 그대로 진행)
      'html.dcapp-nc:not(.dcapp-ts-show) .cf-turnstile,html.dcapp-nc:not(.dcapp-ts-show) #dc-turnstile,html.dcapp-nc:not(.dcapp-ts-show) .dc-ts-slot,html.dcapp-nc:not(.dcapp-ts-show) .dc-ts-wait{height:0!important;min-height:0!important;max-height:0!important;overflow:hidden!important;margin:0!important;padding:0!important;border:0!important;opacity:0!important;pointer-events:none!important}',
      // 글 내용 찾기 하이라이트 (찾은 글자 / 지금 고른 글자)
      'mark.dcapp-find{background:#ffe27a!important;color:#111!important;border-radius:2px;padding:0!important}',
      'mark.dcapp-find.dcapp-find-cur{background:#ff9f1a!important;color:#000!important;outline:2px solid #ff7a00;outline-offset:0}',
      'html.darkmode mark.dcapp-find{background:#8a6d00!important;color:#fff!important}',
      'html.darkmode mark.dcapp-find.dcapp-find-cur{background:#e08400!important;color:#fff!important;outline-color:#ffb347}',
      // 통합검색(/search/...): 디시 헤더를 숨겼는데 탭 줄(통합·갤러리·동영상·게시물)이 헤더 높이만큼(46px) 아래에 떠 있어 위가 뚫려 보임 → 맨 위에 붙이고 본문 위 여백도 탭 줄 높이만
      '.search-wrapping .sch-menu-slider,.search-wrapping .sch-menu-slider.scroll-on{top:0!important;transition:none!important}',
      '.search-wrapping .container{padding-top:44px!important}',
      'html.darkmode .search-wrapping .sch-menu-slider{background:#272729!important;border-bottom-color:rgba(255,255,255,.08)!important}',
      // 댓글 등록·재시도 중: 아래 댓글 입력 바 안에 스피너 + 상태 글자를 입력칸 자리에 덮어 그림 (앱이 setCmtBusy로 켜고 끔. 위치·크기는 입력칸을 재서 변수로 받음)
      '.dcapp-cmt-busy{position:relative!important}',
      '.dcapp-cmt-busy::after{content:attr(data-dcapp-busy);position:absolute;z-index:5;left:var(--dcapp-bl,0);top:var(--dcapp-bt,0);width:var(--dcapp-bw,100%);height:var(--dcapp-bh,40px);box-sizing:border-box;display:block;padding:0 14px 0 42px;border-radius:var(--dcapp-br,999px);background:var(--dcapp-bg,#fff);color:#3b4890;font-size:14px;font-weight:600;line-height:var(--dcapp-bh,40px);white-space:nowrap;overflow:hidden;text-overflow:ellipsis;pointer-events:none}',
      '.dcapp-cmt-busy::before{content:"";position:absolute;z-index:6;left:calc(var(--dcapp-bl,0px) + 15px);top:calc(var(--dcapp-bt,0px) + var(--dcapp-bh,40px) / 2 - 9px);width:18px;height:18px;box-sizing:border-box;border:2px solid #3b4890;border-right-color:transparent;border-radius:50%;animation:dcapp-spin .8s linear infinite;pointer-events:none}',
      '@keyframes dcapp-spin{to{transform:rotate(360deg)}}',
      'html.darkmode .dcapp-cmt-busy::after{color:#a9b4f0}',
      'html.darkmode .dcapp-cmt-busy::before{border-color:#a9b4f0;border-right-color:transparent}',
      'html.dcapp-nc .comment-write-btm:not([id^="img_comment_write_div"]){padding:10px 12px!important}',
      'html.dcapp-nc #comment_write .who,html.dcapp-nc #comment_write .btm-wrt-btns,html.dcapp-nc [id^="comment_addDiv"]:not([data-dcapp-show]){height:0!important;overflow:hidden!important;visibility:hidden!important;margin:0!important;padding:0!important;border:0!important;min-height:0!important}',
      // Cloudflare 체크가 필요해 드러난 답글 칸: 칸은 보이되, 닉네임·입력칸·버튼 줄은 .dcapp-tsx로 숨겨 체크박스만 남김
      'html.dcapp-nc [id^="comment_addDiv"][data-dcapp-show]{height:auto!important;overflow:visible!important;visibility:visible!important;min-height:0!important}',
      '.dcapp-tsx{display:none!important}',
      '[data-dcapp-unclip]{overflow:visible!important;height:auto!important;max-height:none!important;min-height:0!important;visibility:visible!important}',
      'html.dcapp-nc #comment_write #comment_memo.comment-caption{height:44px!important;min-height:44px!important;border:1px solid #d6d8e2!important;border-radius:22px!important;background:#f2f3f8!important;padding:11px 18px!important;font-size:15px!important;line-height:20px!important;overflow:hidden!important;box-shadow:none!important}',
      'html.darkmode.dcapp-nc #comment_write #comment_memo.comment-caption{background:#2c2c2e!important;border-color:#3d3d40!important}',
      'html.dcapp-nc #txtconBoxComment,html.dcapp-nc #txtconBoxReple,html.dcapp-nc #dcconBoxComment,html.dcapp-nc #dcconBoxReple{position:fixed!important;left:-3000px!important;top:0!important;width:360px!important}',
      // 댓글 헤더: 새로고침·본문·정렬 드롭다운은 숨기고, 등록순/최신순/답글순 체크 버튼으로 대신함
      '#comment_box .all-comment-tit .sp-reload{display:none!important}',
      '.dcapp-cmtin{margin-left:8px;height:24px;padding:0 9px;border:1px solid #c9c9cf;border-radius:4px;background:none;color:#3b4890;font-size:12px;font-weight:600;flex:none}',
      'html.darkmode .dcapp-cmtin{border-color:#55565c;color:#9db0ff}',
      '#comment_box .all-comment-tit .rt>*:not(.dcapp-sort){display:none!important}',
      // 본문 사진 위 '댓글' 버튼: 디시 원본(검은 각진 그림) 대신 반투명 둥근 캡슐 (다크모드도 같은 모양, 글자 크기는 앱 기준)
      '.btn-imgcomment{box-sizing:border-box!important;height:26px!important;width:auto!important;min-width:0!important;padding:0 11px!important;border:0!important;border-radius:13px!important;background:rgba(20,20,22,.58)!important;-webkit-backdrop-filter:blur(6px);backdrop-filter:blur(6px);color:#fff!important;font-family:inherit!important;font-size:12px!important;font-weight:600!important;line-height:26px!important;letter-spacing:0!important;text-align:center!important;white-space:nowrap!important;-webkit-appearance:none!important;box-shadow:none!important}',
      'html.darkmode .btn-imgcomment{background:rgba(255,255,255,.22)!important;color:#f2f2f7!important}',
      // 본문 사진의 '댓글' 영역(img-comment): 디시 원본 회색 판 대신 앱 댓글창과 같은 카드 모양 (헤더·목록·입력칸·다크모드)
      '.img-comment{margin:10px 0 4px!important;border:1px solid #e3e5ee!important;border-radius:12px!important;background:#fff!important;overflow:hidden!important;box-sizing:border-box!important}',
      '.img-comment .all-comment{background:transparent!important;padding:0!important}',
      '.img-comment .all-comment-tit{display:flex!important;align-items:center!important;height:40px!important;min-height:40px!important;padding:0 12px!important;margin:0!important;background:#f9fafc!important;border-bottom:1px solid #eceef5!important;box-sizing:border-box!important}',
      '.img-comment .all-comment-tit .tit-box{flex:1 1 auto;min-width:0}',
      '.img-comment .all-comment-tit .tit{font-size:14px!important;font-weight:600!important;color:#222!important;line-height:1!important}',
      '.img-comment .all-comment-tit .tit .ct{color:#3b4890!important;font-weight:600!important;margin-left:3px}',
      '.img-comment .all-comment-tit .tit .ct.dcapp-ct{display:inline-flex!important;align-items:center!important;justify-content:center!important;min-width:20px!important;height:18px!important;padding:0 6px!important;margin-left:6px!important;border-radius:9px!important;background:rgba(59,72,144,.12)!important;color:#3b4890!important;font-size:12px!important;font-weight:600!important;line-height:1!important;vertical-align:middle!important;box-sizing:border-box!important}',
      'html.darkmode .img-comment .all-comment-tit .tit .ct.dcapp-ct{background:rgba(157,176,255,.16)!important;color:#9db0ff!important}',
      '.img-comment .all-comment-tit .rt{margin-left:auto;font-size:13px!important}',
      '.img-comment .all-comment-tit .comment-close{color:#8a8a90!important;font-size:13px!important}',
      '.img-comment .all-comment-tit .sp-reload{width:18px!important;height:18px!important;margin-left:4px!important}',
      '.img-comment .all-comment-lst{border:0!important;background:#fff!important}',
      '.img-comment .all-comment-lst > li{border-top:1px solid #eef0f6!important}',
      '.img-comment .all-comment-lst > li:first-child{border-top:0!important}',
      '.img-comment .all-comment-lst .comment{padding:8px 12px!important;background:#fff!important}',
      // 미리보기의 ㄴ 표시(디시 ::before, 왼쪽 7px·폭 9px)는 위 여백 12px 안에 겹침 → 글자를 표시 뒤로
      '.img-comment .all-comment.preview .all-comment-lst .comment{padding-left:24px!important}',
      '.img-comment .all-comment-lst .nick{font-size:13px!important;color:#222!important}',
      '.img-comment .all-comment-lst .txt{font-size:14px!important;line-height:1.5!important;color:#222!important;margin-top:2px!important}',
      '.img-comment .all-comment-lst .ip,.img-comment .all-comment-lst .date{font-size:12px!important;color:#9a9aa3!important}',
      '.img-comment .all-comment-lst .comment-add{padding:6px 12px 6px 36px!important;background:#f9fafc!important}',
      '.img-comment .all-comment-lst .comment-write-btm,.img-comment .comment-write-btm{border:0!important;background:#fff!important;padding:8px 12px 10px!important;margin:0!important}',
      '.img-comment .comment-write{border:1px solid #d6d8e2!important;border-radius:10px!important;background:#f2f3f8!important;padding:6px 8px!important;box-sizing:border-box!important}',
      '.img-comment textarea,.img-comment input[type=text],.img-comment input[type=password]{font-size:16px!important;border:0!important;background:transparent!important;color:#222!important;box-shadow:none!important}',
      '.img-comment .btn-comment-write,.img-comment .comment-write button[type=submit]{height:32px!important;min-width:56px!important;padding:0 12px!important;margin:0!important;border:0!important;border-radius:8px!important;background:#3b4890!important;color:#fff!important;font-size:13px!important;font-weight:600!important;line-height:32px!important;vertical-align:middle!important}',
      'html.darkmode .img-comment{background:#1c1c1e!important;border-color:#2c2c2e!important}',
      'html.darkmode .img-comment .all-comment-tit{background:#1c1c1e!important;border-bottom-color:#2c2c2e!important}',
      'html.darkmode .img-comment .all-comment-tit .tit{color:#e5e5ea!important}',
      'html.darkmode .img-comment .all-comment-tit .tit .ct{color:#9db0ff!important}',
      'html.darkmode .img-comment .all-comment-tit .comment-close{color:#8e8e93!important}',
      'html.darkmode .img-comment .all-comment-lst,html.darkmode .img-comment .all-comment-lst .comment,html.darkmode .img-comment .comment-write-btm{background:#1c1c1e!important}',
      'html.darkmode .img-comment .all-comment-lst > li{border-top-color:#2c2c2e!important}',
      'html.darkmode .img-comment .all-comment-lst .nick,html.darkmode .img-comment .all-comment-lst .txt{color:#e5e5ea!important}',
      'html.darkmode .img-comment .all-comment-lst .ip,html.darkmode .img-comment .all-comment-lst .date{color:#8e8e93!important}',
      'html.darkmode .img-comment .all-comment-lst .comment-add{background:#1c1c1e!important}',
      'html.darkmode .img-comment .comment-write{background:#2c2c2e!important;border-color:#3d3d40!important}',
      'html.darkmode .img-comment textarea,html.darkmode .img-comment input[type=text],html.darkmode .img-comment input[type=password]{color:#e5e5ea!important}',
      '.dcapp-sort{display:flex;align-items:center;gap:15px}',
      // 정렬 버튼 앞의 디시 구분선(.rt > *::before, 불투명한 밝은 색): 댓글 등록 중 어두운 막(.loading-box)보다 위에 그려지면(듀오) 선만 하얗게 튐
      // → 반투명 색으로 바꿔, 평소 모습은 같고 막이 어떻게 겹치든 주변과 같이 어두워 보이게
      '#comment_box .all-comment-tit.flex .rt > .dcapp-sort::before{background:rgba(0,0,0,.12)!important}',
      'html.darkmode #comment_box .all-comment-tit.flex .rt > .dcapp-sort::before{background:rgba(255,255,255,.11)!important}',
      // 듀오 안전 영역의 터치 차단막(z 2147483646)이 정렬 줄(답글순)을 덮을 때만 정렬 줄을 위로 (다른 상태의 디시 팝업은 그대로)
      'html.dcapp-duocol .dcapp-sort,html.dcapp-duoflip .dcapp-sort{position:relative;z-index:10}',
      '.dcapp-sort button{display:inline-flex;align-items:center;gap:3px;border:0;background:none;padding:6px 0;font-size:16px;color:#8a8a90}',
      '.dcapp-sort button.on{color:#222;font-weight:600}',
      '.dcapp-sort svg{width:24px;height:24px;flex:none;color:#b5b5bb}',
      '.dcapp-sort button.on svg{color:#3b4890}',
      'html.darkmode .dcapp-sort button{color:#a5a5ab}',
      'html.darkmode .dcapp-sort button.on{color:#eee}',
      'html.darkmode .dcapp-sort button.on svg{color:#9db0ff}',
      // 글 아래 목록: 이전글 1개만 보이고 나머지는 '글목록 더보기'로 접음 / 다음글 1개(없으면 '다음 글 없음')
      // 모바일 원본의 추가 로딩 버튼은 목록을 펼쳤을 때만 허용. 분할 오른쪽은 앞뒤 글만 남김.
      // 관리 내역(탭 줄 .tab-twoline이 있는 섹션)은 섹션째 숨기지 않음 — 삭제 내역 탭에는 검색 상자가 섹션 안에 있어서 빈 화면이 됐음
      'section.grid:has(.con-search-box):not(:has(.tab-twoline)),.con-search-box,html:not(:has(ul#view_next.dcapp-more-open)) #viewlistMore,html.dcapp-split-detail #viewlistMore{display:none!important}',
      // 관리 내역 '삭제 내역' 탭의 게시물·댓글 검색 상자는 보이게 (위 규칙보다 구체적이라 우선)
      '#deleteList .con-search-box{display:block!important}',
      'ul#view_next:not(.dcapp-more-open) > li.dcapp-fold{display:none!important}',
      'ul#view_next > li.dcapp-more-li{display:block!important;width:100%!important;box-sizing:border-box!important;padding:10px 16px!important;margin:0!important;border:0!important;background:none!important}',
      'html.dcapp-split-detail ul#view_next > li:is(.dcapp-more-li,.dcapp-fold){display:none!important}',
      '.dcapp-more-btn{display:block;width:100%;box-sizing:border-box;height:40px;padding:0 12px;margin:0;text-align:center;border:1px solid #c9c9cf;border-radius:8px;background:none;color:#3b4890;font-size:14px;font-weight:600;line-height:1}',
      '#dcapp-nextrow{display:flex;align-items:center;gap:10px;padding:12px 16px;font-size:15px;color:#222;border-bottom:1px solid #eee;min-width:0}',
      '#dcapp-nextrow .dcapp-nlabel{flex:none;color:#8a8a90;font-size:13px}',
      '#dcapp-nextrow a{min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;color:#222}',
      '#dcapp-nextrow .dcapp-none{color:#8a8a90}',
      'html.darkmode #dcapp-nextrow{color:#eee;border-color:#3d3d41}',
      'html.darkmode #dcapp-nextrow a{color:#eee}',
      'html.darkmode .dcapp-more-btn{border-color:#55565c;color:#9db0ff}',
      // 홈 순위 외형: 앱 테마 색·글씨에 맞춤
      '#rank_tap,#rank_gall_type{background:#fff!important;border-bottom:1px solid #e6e6ea!important}',
      '#rank_tap .tab-lst li a,#rank_gall_type .tab-lst li a{color:#8a8a90;font-weight:600}',
      '#rank_tap .tab-lst li.on a,#rank_gall_type .tab-lst li.on a{color:#3b4890}',
      '#swiper-rank .tab-child-lst li{border-bottom:1px solid #f0f0f3}',
      '#swiper-rank .tab-child-lst li a{padding:10px 16px!important;font-size:15px!important;color:#222!important}',
      '#swiper-rank .tab-child-lst .num{color:#3b4890;font-weight:700;margin-right:6px}',
      'html.darkmode #rank_tap,html.darkmode #rank_gall_type{background:#2d2d30!important;border-color:#3d3d41!important}',
      'html.darkmode #swiper-rank .tab-child-lst li{border-color:#3d3d41}',
      'html.darkmode #swiper-rank .tab-child-lst li a{color:#eee!important}',
      // 홈 순위 영역은 좌우 넘김만 되고, 위아래 스크롤은 막음 (touch-action: pan-x)
      '#swiper-rank,#swiper-hot{touch-action:pan-x!important}',
      // 넓은 화면(아이패드 가로)에서 좌우에 보이던 회색 여백을 흰색으로
      'html:not(.darkmode),html:not(.darkmode) body{background-color:#fff!important}',
      // 아주 넓은 화면(아이패드 가로 1400px 이상)에서 디시가 목록·글 칸 양옆에 두는 64px 여백을 없애 끝까지 쓰게
      '.brick-wid{margin-left:0!important;margin-right:0!important;max-width:none!important;width:auto!important;min-width:0!important}',
      // 홈 순위 아래 좌우 화살표는 필요 없어서 숨김
      '#gallrank_btprev,#gallrank_btnext,#gallhot_btprev,#gallhot_btnext,#livebest_btprev_rank,#livebest_btnext_rank,#livebest_btprev2_rank,#livebest_btnext2_rank{display:none!important}',
      // 추천·비추천 버튼은 앱의 추천 줄(.dcapp-vote)이 대신함. 디시 추천 영역(코드 칸 포함)은 평소엔 숨기고,
      // 추천·비추천을 눌러 코드가 필요할 때만 앱이 .dcapp-codeopen을 붙여 펼침 (디시 버튼·숫자는 계속 숨김)
      '.reco-area{display:none!important}',
      '.reco-area.dcapp-codeopen{display:block!important;margin:0!important;padding:0 12px!important;text-align:left!important}',
      '.reco-area.dcapp-codeopen > :not(.capcha-code-box):not(.dcapp-vcode-ok){display:none!important}',
      '.reco-area.dcapp-codeopen > .capcha-code-box{margin:0 0 8px!important}',
      '.reco-area.dcapp-codeopen .dcapp-vcode-ok{display:block;width:100%;height:40px;margin:0 0 8px;border:0;border-radius:8px;background:#3b4890;color:#fff;font-size:15px;font-weight:700}',
      '.darkmode .reco-area .capcha-code-lst .ipt::placeholder{color:#8e8e93!important}',
      '.dcapp-vote{display:flex;align-items:center;justify-content:center;flex-wrap:nowrap;gap:5px;margin:10px 0 6px}',
      '.dcapp-vbox{display:flex;align-items:stretch;height:30px;border:1px solid #c9c9cf;border-radius:5px;overflow:hidden;flex:none}',
      '.dcapp-vcell{width:28px;flex:none;border:0;border-right:1px solid #c9c9cf;background:#ececf0;color:#3b4890;display:flex;align-items:center;justify-content:center;padding:0}',
      '.dcapp-vbox.down .dcapp-vcell{color:#8a8a90}',
      '.dcapp-vcell svg{width:16px;height:16px}',
      '.dcapp-vcell.on{background:#3b4890;color:#ffd54a}',
      '.dcapp-vcell.on svg path{fill:#ffd54a}',
      '.dcapp-vnum{display:flex;align-items:center;justify-content:center;text-align:center;white-space:nowrap;min-width:0;padding:0 8px;font-size:16px;line-height:1;color:#3b4890}',
      '.dcapp-vbox.down .dcapp-vnum{color:#8a8a90}',
      '.dcapp-vmem{display:flex;align-items:center;justify-content:center;white-space:nowrap;gap:3px;padding:0 6px 0 0;font-size:16px;line-height:1;color:#3b4890}',
      '.dcapp-vmem::before{content:"";width:1px;height:12px;background:#d8d8dd;margin-right:6px}',
      '.dcapp-vmem svg{width:14px;height:14px;flex:none}',
      '.dcapp-vmem b{font-weight:normal}',
      '.dcapp-vicons{display:flex;gap:0;margin-left:0;flex:none}',
      '.dcapp-vicons button{width:39px;height:32px;border:0;background:none;display:flex;align-items:center;justify-content:center;color:#7d7d84;padding:0}',
      '.dcapp-vicons svg{width:18px;height:18px}',
      '.dcapp-vmain{display:flex;align-items:center;gap:5px;flex:none;justify-self:center;grid-row:1;grid-column:2}',
      // 개추/비추는 가운데, 실베추·펌은 오른쪽, 수정·삭제는 그 아래 줄 가운데
      '.dcapp-vote{display:grid!important;grid-template-columns:minmax(0,1fr) auto minmax(0,1fr);align-items:center;padding:0 12px!important}',
      '.dcapp-vicons{display:flex;gap:0;margin:0!important;flex:none}',
      '.dcapp-vote{padding:0 12px}',
      '.dcapp-postact{display:flex;gap:4px;grid-row:2;grid-column:1 / -1;justify-self:stretch;justify-content:space-between;margin:16px 0 0!important;padding:0!important;flex:none}',
      '.dcapp-postact .grp{display:flex;gap:4px;margin-left:auto}',
      '.dcapp-postact button{width:69px;height:26px;padding:0;border:1px solid #c9c9cf;border-radius:5px;background:none;color:#3b4890;font-size:13px;font-weight:600}',
      '.dcapp-postact button.del{color:#e53935;border-color:#e8b4b1}',
      'html.darkmode .dcapp-postact button{border-color:#55565c;color:#9db0ff}',
      'html.darkmode .dcapp-postact button.del{color:#ff7b72;border-color:#6b4a48}',
      'html.darkmode .dcapp-vbox{border-color:#55565c}',
      'html.darkmode .dcapp-vcell{background:#3d3d41;border-right-color:#55565c;color:#9db0ff}',
      'html.darkmode .dcapp-vbox.down .dcapp-vcell{color:#a5a5ab}',
      'html.darkmode .dcapp-vcell.on{background:#3b4890;color:#ffd54a}',
      'html.darkmode .dcapp-vnum,html.darkmode .dcapp-vmem{color:#9db0ff}',
      'html.darkmode .dcapp-vbox.down .dcapp-vnum{color:#a5a5ab}',
      'html.darkmode .dcapp-vmem::before{background:#55565c}',
      'html.darkmode .dcapp-vicons button{color:#a5a5ab}',
      // 내 글·댓글: 닉네임 글자 둘레를 어두운 하늘색 상자로 칠함(흰 글자), 디시가 내 댓글에 칠하는 파란 배경은 지움
      // 닉네임 글자만 감싼 span에 칠해서 글씨 크기에 딱 맞게 (버튼·칸 여백까지 칠하지 않도록)
      // 연한 하늘색 상자에 글자가 위아래 가운데 오도록 (inline-flex로 상자 높이를 글자에 맞춤)
      'html.darkmode .dcapp-mine-name{background:rgb(52,78,112)!important;color:#e8eefc!important}',
      '.dcapp-mine-name{display:inline-flex!important;align-items:center!important;height:1.45em!important;padding:0 4px!important;vertical-align:middle!important;background:rgb(207,230,255)!important;color:#111!important;border-radius:3px!important;line-height:1!important;box-sizing:border-box!important}',
      // 디시는 내 댓글 li에 'on' 클래스를 붙여 파랗게 칠함 → 디시 쪽 규칙보다 우선하도록 클래스를 겹쳐 씀
      'li.comment.on.dcapp-mine.dcapp-mine.dcapp-mine>*{background:none!important;background-color:transparent!important;box-shadow:none!important}',
      'li.comment.on.dcapp-mine.dcapp-mine.dcapp-mine::before,li.comment.on.dcapp-mine.dcapp-mine.dcapp-mine::after{background:none!important;box-shadow:none!important}',
      // 글 목록 페이지 이동 (디시 페이지 번호 대신 앱이 만든 큰 버튼)
      // 아래 여백: 맨 끝까지 내려도 앱의 떠 있는 버튼(새로고침 등)에 가리지 않게
      '#dcapp-pager{display:flex;flex-direction:column;gap:8px;padding:14px 12px 84px;box-sizing:border-box}',
      '#dcapp-pager .dcapp-pg-row{display:flex;gap:6px;justify-content:center}',
      '#dcapp-pager a{flex:1 1 0;max-width:58px;height:44px;display:flex;align-items:center;justify-content:center;border-radius:10px;background:rgba(127,127,127,.12);color:#222;font-size:17px;font-weight:500;text-decoration:none;-webkit-tap-highlight-color:transparent}',
      '#dcapp-pager a:active{background:rgba(127,127,127,.28)}',
      '#dcapp-pager a.on{background:#3b4890;color:#fff;font-weight:700}',
      '#dcapp-pager a.dcapp-pg-arw{font-size:24px;font-weight:600;line-height:1}',
      '#dcapp-pager a.off{opacity:.3;pointer-events:none}',
      '#dcapp-pager .dcapp-pg-sub a{max-width:none;height:38px;font-size:14px;white-space:nowrap}',
      '#dcapp-pager .dcapp-pg-sub a.dcapp-pg-keep{color:#3b4890;font-weight:700}',
      'html.darkmode #dcapp-pager .dcapp-pg-sub a.dcapp-pg-keep{color:#a9b4f0}',
      '#dcapp-pager .dcapp-pg-huntrow{align-items:center;font-size:13px;line-height:1.4;color:#888}',
      '#dcapp-pager .dcapp-pg-huntrow span{flex:0 1 auto;min-width:0;text-align:center}',
      '#dcapp-pager .dcapp-pg-huntrow a{flex:0 0 64px;height:34px;font-size:14px}',
      // 듀오 옆 세로 줄·떠 있는 세로 컨트롤바에 버튼(다음 검색 등)이 깔리지 않게
      'html.dcapp-barr #dcapp-pager{padding-right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      'html.dcapp-barl #dcapp-pager{padding-left:calc(12px + var(--dcapp-bar-l,0px))!important}',
      'html.dcapp-duocol:not(.dcapp-duoflip) #dcapp-pager{padding-right:calc(12px + max(env(safe-area-inset-right),var(--dcapp-safe-r,0px),var(--dcapp-bar-r,0px)))!important}',
      'html.dcapp-duoflip-r #dcapp-pager{padding-right:calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px),var(--dcapp-bar-r,0px)))!important}',
      'html.darkmode #dcapp-pager a{color:#ddd;background:rgba(255,255,255,.1)}',
      'html.darkmode #dcapp-pager a.on{background:#5a6bc4;color:#fff}',
      '.dcapp-dock-head{display:flex!important;align-items:center!important;justify-content:space-between!important;height:44px!important;padding:0 6px 0 16px!important;border-bottom:1px solid rgba(127,127,127,.18)!important;font-size:15px!important;color:#888!important}',
      '.dcapp-dock-close{width:44px!important;height:44px!important;font-size:22px!important;line-height:44px!important;color:#888!important;background:none!important;border:0!important;padding:0!important}',
      '.dcapp-docked .all-comment-tit{display:none!important}',
      '.dcapp-docked{position:fixed!important;left:0!important;right:0!important;bottom:auto!important;width:auto!important;max-width:none!important;margin:0!important;z-index:2147483000!important;max-height:60vh!important;overflow-y:auto!important;box-shadow:0 -4px 14px rgba(0,0,0,.14)!important;box-sizing:border-box!important;transform:none!important}'
    ];
    // 댓글: 고닉 아이콘·IP 뒤의 메모(식별코드)를 아이콘에 바짝 붙임 (기본 8px 여백이 벌어져 보였음). 글목록 메모는 그대로
    rules.push(
      'li.comment .ginfo-area .dcapp-memo,li.comment-add .ginfo-area .dcapp-memo{margin:0 0 0 4px!important}',
      // 고닉·반고닉 아이콘 스프라이트 상자(14px)는 오른쪽에 빈 여백이 있어서, 뒤따르는 메모와의 사이를 2px 당겨 바짝 붙임
      'li.comment .ginfo-area > .sp-nick:has(+ .dcapp-memo),li.comment-add .ginfo-area > .sp-nick:has(+ .dcapp-memo){margin-right:-2px!important}',
      // 댓글 고닉·반고닉 아이콘 수직 높이를 닉네임 글자 중앙에 맞춤
      'li.comment .ginfo-area > .sp-nick:not(.sp_hitnickcon),li.comment-add .ginfo-area > .sp-nick:not(.sp_hitnickcon),li.comment .ginfo-area .gonick:not(.sp_hitnickcon),li.comment-add .ginfo-area .gonick:not(.sp_hitnickcon),li.comment .ginfo-area .nogonick:not(.sp_hitnickcon),li.comment-add .ginfo-area .nogonick:not(.sp_hitnickcon){vertical-align:middle!important;position:relative!important;top:1.5px!important}'
    );
    // 홈 순위 카드 (v350): 실북갤·흥한갤 한 블록 + 갤러리·마이너갤·미니갤·인물갤 4칸 (좁은 화면은 세로, 700px 이상은 2×2)
    rules.push(
      '.dcapp-hc-raw{position:absolute!important;left:-9999px!important;top:0!important;width:1px!important;height:1px!important;overflow:hidden!important;opacity:0!important;pointer-events:none!important}',
      '.main-wrapping section.rank-group.dcapp-hc-host{background:transparent!important;box-shadow:none!important;border:0!important;padding:0!important;margin:0!important;position:relative}',
      '.dcapp-hc{display:flex;flex-direction:column;gap:12px;padding:12px 12px 16px;box-sizing:border-box}',
      '.dcapp-hc-card{background:#fff;border-radius:16px;padding:14px 14px 8px;box-shadow:0 1px 3px rgba(0,0,0,.05);box-sizing:border-box;margin:0;min-width:0;overflow:hidden}',
      '.dcapp-hc-top{padding:10px}',
      '.dcapp-hc-seg{display:flex;background:#f0f0f4;border-radius:12px;padding:3px}',
      '.dcapp-hc-seg button{flex:1;border:0;background:transparent;height:34px;border-radius:10px;font-size:15px;font-weight:600;color:#6b6b72}',
      '.dcapp-hc-seg button.on{background:#fff;color:#222;box-shadow:0 1px 2px rgba(0,0,0,.08)}',
      '.dcapp-hc-grid{display:flex;flex-direction:column;gap:12px}',
      '.dcapp-hc-title{margin:0 0 6px;font-size:16px;font-weight:700;color:#222;letter-spacing:-.3px}',
      '.dcapp-hc-list{list-style:none;margin:0;padding:0}',
      '.dcapp-hc-list li{border-bottom:1px solid #f0f0f4}',
      '.dcapp-hc-list li:last-child{border-bottom:0}',
      '.dcapp-hc-link{display:flex;align-items:center;gap:8px;padding:10px 2px;font-size:15px;color:#222;text-decoration:none;min-width:0}',
      '.dcapp-hc-no{flex:0 0 auto;min-width:20px;color:#8a8a90;font-weight:600;text-align:right}',
      '.dcapp-hc-tt{flex:1 1 auto;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}',
      '.dcapp-hc-ch{flex:0 0 auto;min-width:44px;font-size:12px;font-weight:700;text-align:right}',
      '.dcapp-hc-up{color:#e5484d}',
      '.dcapp-hc-down{color:#3b82f6}',
      '.dcapp-hc-new{color:#16a34a}',
      '.dcapp-hc-same{color:#9aa0a6}',
      'html.darkmode .dcapp-hc-up{color:#ff7b72}',
      'html.darkmode .dcapp-hc-down{color:#6ea8ff}',
      'html.darkmode .dcapp-hc-new{color:#4ade80}',
      'html.darkmode .dcapp-hc-same{color:#7d8290}',
      '.main-wrapping .sec-wrap .brick-lf{float:none!important;width:100%!important;max-width:none!important}',
      '.main-wrapping .sec-wrap .brick-rt{display:none!important}',
      '.main-wrapping,.main-wrapping .container,.main-wrapping .sec-wrap{max-width:none!important;width:100%!important}',
      '.dcapp-hc-empty{padding:12px 2px;color:#8a8a90;font-size:14px}',
      '.dcapp-hc-track{display:flex;overflow-x:auto;scroll-snap-type:x mandatory;scrollbar-width:none;-webkit-overflow-scrolling:touch;touch-action:pan-x pan-y;margin:0 -14px}',
      '.dcapp-hc-track::-webkit-scrollbar{display:none}',
      '.dcapp-hc-page{flex:0 0 100%;min-width:100%;box-sizing:border-box;scroll-snap-align:start;padding:0 14px;margin:0;list-style:none}',
      '.dcapp-hc-dots{display:flex;justify-content:center;gap:6px;margin:6px 0 2px}',
      '.dcapp-hc-dot{width:6px;height:6px;border-radius:3px;background:#d1d1d6}',
      '.dcapp-hc-dot.on{background:#8e8e93;width:14px}',
      'html.darkmode .dcapp-hc-dot{background:#48484a}',
      'html.darkmode .dcapp-hc-dot.on{background:#aeaeb2}',
      '@media (min-width:700px){.dcapp-hc-grid{display:grid;grid-template-columns:1fr 1fr;gap:12px}}',
      'html.darkmode .dcapp-hc-card{background:#2c2c2e;box-shadow:none}',
      'html.darkmode .dcapp-hc-seg{background:#1c1c1e}',
      'html.darkmode .dcapp-hc-seg button{color:#9a9ca6}',
      'html.darkmode .dcapp-hc-seg button.on{background:#3a3a3c;color:#f2f2f7}',
      'html.darkmode .dcapp-hc-title{color:#f2f2f7}',
      'html.darkmode .dcapp-hc-link{color:#e5e5ea}',
      'html.darkmode .dcapp-hc-list li{border-bottom-color:rgba(255,255,255,.08)}'
    );
    // 디시 모바일 홈(m.dcinside.com/): 실북갤·흥한갤 등 칸을 앱 카드 모양으로 (회색 바탕 위 흰 카드, 둥근 모서리, 얇은 구분선). 다크모드도 같은 톤
    // .main-wrapping은 홈에만 있어서 다른 화면에는 나가지 않음
    rules.push(
      '.main-wrapping{background:#f2f2f7!important}',
      'html.darkmode .main-wrapping{background:#1c1c1e!important}',
      '.main-wrapping .sec-wrap .grid{margin:10px 12px!important;padding:14px 14px 8px!important;border:0!important;border-radius:16px!important;background:#fff!important;box-shadow:0 1px 3px rgba(0,0,0,.05)!important;box-sizing:border-box!important}',
      'html.darkmode .main-wrapping .sec-wrap .grid{background:#2c2c2e!important;box-shadow:none!important}',
      '.main-wrapping .rank-tit-box{padding:0 0 10px!important;margin:0 0 6px!important;border-bottom:1px solid #f0f0f4}',
      'html.darkmode .main-wrapping .rank-tit-box{border-bottom-color:rgba(255,255,255,.08)}',
      '.main-wrapping .rank-tit{font-size:16px!important;font-weight:700!important;color:#222!important;letter-spacing:-.3px}',
      'html.darkmode .main-wrapping .rank-tit{color:#f2f2f7!important}',
      '.main-wrapping .tab-basic{background:transparent!important;border:0!important}',
      '.main-wrapping .tab-basic .tab-lst{border-bottom:1px solid #f0f0f4}',
      'html.darkmode .main-wrapping .tab-basic .tab-lst{border-bottom-color:rgba(255,255,255,.08)}',
      '.main-wrapping .tab-child-lst > li{border-bottom:1px solid #f0f0f4}',
      '.main-wrapping .tab-child-lst > li:last-child{border-bottom:0}',
      'html.darkmode .main-wrapping .tab-child-lst > li{border-bottom-color:rgba(255,255,255,.08)}',
      '.main-wrapping .child-lnk .num{color:#8a8a90;font-weight:600}',
      'html.darkmode .main-wrapping .child-lnk .num{color:#9a9ca6}',
      'html.darkmode .main-wrapping .child-lnk{color:#e5e5ea}'
    );
    // 로그인 페이지(msign): 디시 헤더·광고·푸터는 숨기고 입력 카드를 앱 스타일로 다듬음.
    // 입력 칸(#code·#password)·로그인 버튼(#loginAction)·폼은 그대로 둬서 디시 로그인 스크립트와 자동 로그인이 그대로 동작함
    rules.push(
      'body:has(.login-group){background:#f2f2f7!important}',
      'html.darkmode body:has(.login-group){background:#1c1c1e!important}',
      '.login-group{min-height:100vh;min-height:100dvh;display:flex;flex-direction:column;align-items:center;justify-content:center;padding:24px 16px!important;box-sizing:border-box;background:none!important}',
      '.login-group .login-group-inner{width:100%;max-width:380px;box-sizing:border-box;padding:26px 22px 18px!important;border-radius:18px;background:#fff;box-shadow:0 6px 24px rgba(0,0,0,.08)}',
      'html.darkmode .login-group-inner{background:#2c2c2e;box-shadow:none}',
      '.login-group .dclogo{display:none!important}',
      '.login-group-inner::before{content:"디시인사이드 로그인";display:block;margin:0 0 22px;text-align:center;font-size:20px;font-weight:700;color:#3b4890}',
      'html.darkmode .login-group-inner::before{color:#a9b4f0}',
      '.login-brick-wid{width:100%!important;max-width:none!important;margin:0!important}',
      '.login-form3{border:0;margin:0;padding:0;min-width:0}',
      '.login-ipt-box{position:relative;margin:0 0 10px}',
      '.login-group .ipt{display:block;width:100%;height:48px;box-sizing:border-box;padding:0 14px;border:1px solid #d6d6dc;border-radius:12px;background:#fff;color:#222;font-size:16px;outline:0;-webkit-appearance:none}',
      '.login-group .ipt:focus{border-color:#3b4890;box-shadow:0 0 0 3px rgba(59,72,144,.16)}',
      '.login-group .ipt::placeholder{color:#9a9aa2}',
      'html.darkmode .login-group .ipt{background:#1c1c1e;border-color:#48484c;color:#eee}',
      '.login-group .btn-ico-del{display:none!important}',
      '.login-group .btn-login{display:block;width:100%;height:48px;margin:12px 0 0;border:0;border-radius:12px;background:#3b4890;color:#fff;font-size:16px;font-weight:700}',
      '.login-group .btn-login:active{opacity:.85}',
      '.login-check-box{margin:14px 0 0;text-align:center}',
      '.check-login{display:inline-flex;align-items:center;gap:6px}',
      '.chklbl{font-size:14px;color:#6e6e76}',
      'html.darkmode .chklbl{color:#b5b5bb}',
      '.login-search{display:flex;justify-content:center;flex-wrap:wrap;gap:6px 14px;margin:20px 0 0}',
      '.login-search a{font-size:13px;color:#8a8a90;text-decoration:none}',
      'html.darkmode .login-search a{color:#a5a5ab}',
      '.grid.adv-group,.kakao_ad_area,.footer,.menu_privacy{display:none!important}'
    );
    // 댓글 ⋯ 메뉴(수정·삭제)와 댓글 수정 칸: 디시 기능은 그대로 두고 모양만 앱 카드(둥근 모서리·여백·강조색·다크모드)로
    rules.push(
      '.comment-option{top:30px!important;right:0!important;width:124px!important;margin:0!important;padding:4px 0!important;border:0!important;border-radius:12px!important;background:#fff!important;box-shadow:0 6px 20px rgba(0,0,0,.14)!important;box-sizing:border-box!important;overflow:hidden!important;z-index:50!important}',
      '.comment-option li+li{border-top:1px solid #f0f0f4!important}',
      '.comment-option button{display:flex!important;align-items:center!important;gap:8px!important;width:100%!important;height:auto!important;margin:0!important;padding:10px 14px!important;border:0!important;background:none!important;font-size:14px!important;line-height:18px!important;font-weight:500!important;color:#222!important;text-align:left!important;box-sizing:border-box!important}',
      '.comment-option button:has(.opt-del),.comment-option button.opt-del{color:#e53935!important}',
      'html.darkmode .comment-option{background:#2c2c2e!important;box-shadow:0 6px 20px rgba(0,0,0,.45)!important}',
      'html.darkmode .comment-option li+li{border-color:#3d3d41!important}',
      'html.darkmode .comment-option button{color:#eee!important}',
      'html.darkmode .comment-option button:has(.opt-del),html.darkmode .comment-option button.opt-del{color:#ff7b72!important}',
      '.all-comment-lst li.edit{background:#f2f6ff!important}',
      'html.darkmode .all-comment-lst li.edit{background:#1f2433!important}',
      '.comment-edit{margin:8px 0 4px!important;border:1px solid #d6d8e2!important;border-radius:12px!important;background:#fff!important;overflow:hidden!important;box-sizing:border-box!important}',
      '.comment-edit-caption{display:block!important;width:100%!important;height:76px!important;margin:0!important;padding:10px 12px!important;border:0!important;outline:0!important;border-radius:0!important;background:transparent!important;font-size:16px!important;line-height:22px!important;color:#222!important;resize:none!important;box-sizing:border-box!important}',
      '.comment-edit .btm-wrt-btns{display:flex!important;align-items:center!important;justify-content:space-between!important;height:auto!important;padding:8px 10px!important;border-top:1px solid #eef0f6!important;background:#fafafc!important;box-sizing:border-box!important}',
      '.comment-edit .btm-wrt-btns .rt{position:static!important;display:flex!important;align-items:center!important;gap:8px!important;margin-left:auto!important}',
      '.comment-timer{font-size:13px!important;line-height:32px!important;color:#6e6e76!important;font-variant-numeric:tabular-nums}',
      '.comment-timer.red{color:#e53935!important}',
      '.btn-comment-cancel,.comment-edit .btn-comment-write{height:32px!important;min-width:56px!important;margin:0!important;padding:0 14px!important;border-radius:16px!important;font-size:14px!important;font-weight:700!important;line-height:30px!important;box-sizing:border-box!important}',
      '.btn-comment-cancel{border:1px solid #d6d8e2!important;background:#fff!important;color:#555!important}',
      '.comment-edit .btn-comment-write{border:0!important;background:#3b4890!important;color:#fff!important}',
      'html.darkmode .comment-edit{background:#1c1c1e!important;border-color:#48484c!important}',
      'html.darkmode .comment-edit-caption{color:#eee!important}',
      'html.darkmode .comment-edit .btm-wrt-btns{background:#252528!important;border-color:#3d3d41!important}',
      'html.darkmode .btn-comment-cancel{background:#2c2c2e!important;border-color:#48484c!important;color:#ddd!important}',
      'html.darkmode .comment-edit .btn-comment-write{background:#5a6bc4!important}',
      'html.darkmode .comment-timer{color:#a5a5ab!important}',
      'html.darkmode .comment-timer.red{color:#ff7b72!important}'
    );
    // 갤로그(고닉을 눌러 들어가는 개인 페이지, /gallog/…: 홈·게시물·댓글·스크랩·방명록 탭): 디시 머리글 줄·광고·푸터는 숨기고,
    // 탭과 카드·방명록 쓰기 칸·댓글을 앱 스타일로 (탭 구조·링크·입력 칸 id는 그대로라 디시 기능은 그대로 동작)
    rules.push(
      'body:has(.gallog-wrapping) .footer,.gallog-wrapping .footer,.gallog-wrapping .flex-header .lnk-lf,.gallog-wrapping .gotop,.gallog-wrapping .tip_box2,.gallog-wrapping .sns-box,.gallog-wrapping .adv-group,.gallog-wrapping .kakao_ad_area{display:none!important}',
      '.gallog-wrapping{background:#f2f2f7!important;min-height:100vh}',
      'html.darkmode .gallog-wrapping{background:#1c1c1e!important}',
      '.gallog-wrapping .flex-header{display:flex!important;align-items:center!important;justify-content:space-between!important;height:48px!important;padding:0 12px!important;background:#fff!important;border-bottom:1px solid #e6e6ea!important;box-sizing:border-box!important}',
      'html.darkmode .gallog-wrapping .flex-header{background:#1c1c1e!important;border-color:#2c2c2e!important}',
      '.gallog-wrapping .flex-header .ct{flex:1 1 auto!important;min-width:0!important;margin:0!important;padding:0 8px!important;text-align:center!important}',
      '.gallog-wrapping .flex-header .tit{display:block!important;overflow:hidden!important;text-overflow:ellipsis!important;white-space:nowrap!important;font-size:16px!important;font-weight:700!important;color:#222!important}',
      'html.darkmode .gallog-wrapping .flex-header .tit{color:#eee!important}',
      '.gallog-wrapping .flex-header .rt{flex:none!important}',
      '.gallog-wrapping .set-setting{width:32px!important;height:32px!important;padding:0!important;border:0!important;background:none!important}',
      '.gallog-wrapping .profile-img img{width:28px!important;height:28px!important;border-radius:50%!important;object-fit:cover!important}',
      '.gallog-wrapping .nav{height:auto!important;line-height:normal!important;background:#fff!important;border-bottom:1px solid #e6e6ea!important}',
      'html.darkmode .gallog-wrapping .nav{background:#1c1c1e!important;border-color:#2c2c2e!important}',
      '.gallog-wrapping .menu-box ul{display:flex!important;overflow-x:auto!important;margin:0!important;padding:0 4px!important;list-style:none!important;-webkit-overflow-scrolling:touch}',
      '.gallog-wrapping .menu-box li{flex:1 0 auto!important;margin:0!important;padding:0!important;border:0!important}',
      '.gallog-wrapping .menu-box a{display:block!important;padding:12px 10px!important;font-size:14px!important;font-weight:600!important;color:#8a8a90!important;text-align:center!important;white-space:nowrap!important;text-decoration:none!important}',
      '.gallog-wrapping .menu-box li.on a{color:#3b4890!important;box-shadow:inset 0 -2px 0 #3b4890!important}',
      'html.darkmode .gallog-wrapping .menu-box a{color:#8e8e93!important}',
      'html.darkmode .gallog-wrapping .menu-box li.on a{color:#a9b4f0!important;box-shadow:inset 0 -2px 0 #a9b4f0!important}',
      '.gallog-wrapping .sec-wrap-sub{margin:0!important;padding:10px 12px 28px!important;background:none!important}',
      '.gallog-wrapping .brick-wid{width:100%!important;max-width:none!important;margin:0!important;padding:0!important;min-width:0!important}',
      '.gallog-wrapping .brick-wid > section.grid{display:block!important;float:none!important;width:auto!important;margin:0 0 12px!important;padding:14px 16px!important;box-sizing:border-box!important;border:0!important;border-radius:14px!important;background:#fff!important;box-shadow:0 1px 4px rgba(0,0,0,.06)!important}',
      'html.darkmode .gallog-wrapping .brick-wid > section.grid{background:#2c2c2e!important;box-shadow:none!important}',
      '.gallog-wrapping .gall-tit-box{display:flex!important;align-items:center!important;justify-content:space-between!important;padding:0 44px 2px 0!important}',
      '.gallog-wrapping .gall-tit{font-size:16px!important;font-weight:700!important;color:#222!important}',
      '.gallog-wrapping .gall-tit .count2,.gallog-wrapping .md-tit .ct2{color:#3b4890!important;font-weight:600!important;margin-left:4px!important;font-size:14px!important}',
      'html.darkmode .gallog-wrapping .gall-tit{color:#eee!important}',
      'html.darkmode .gallog-wrapping .gall-tit .count2,html.darkmode .gallog-wrapping .md-tit .ct2{color:#a9b4f0!important}',
      '.gallog-wrapping .today-visit{font-size:12px!important;color:#8a8a90!important}',
      '.gallog-wrapping .today-visit .ct{color:#3b4890!important;font-weight:700!important}',
      'html.darkmode .gallog-wrapping .today-visit .ct{color:#a9b4f0!important}',
      '.gallog-wrapping .md-tit-box{display:block!important;padding:0 0 10px!important;margin:0!important;border:0!important;background:none!important}',
      '.gallog-wrapping .md-tit-box .md-lnk{display:block!important;width:100%!important}',
      '.gallog-wrapping .gall-tit-box,.gallog-wrapping .gall-detail-lst,.gallog-wrapping .gall-detail-lst > li,.gallog-wrapping .no-mgall,.gallog-wrapping .today-visit{background:none!important}',
      '.gallog-wrapping .md-tit{display:block!important;margin:0!important;font-size:16px!important;font-weight:700!important;color:#222!important;line-height:22px!important}',
      '.gallog-wrapping .md-tit a{display:inline!important;font-size:16px!important;font-weight:700!important;color:#222!important;text-decoration:none!important}',
      '.gallog-wrapping .md-tit .ct2{vertical-align:middle!important}',
      'html.darkmode .gallog-wrapping .md-tit a{color:#eee!important}',
      '.gallog-wrapping .btn-mline{display:inline-block!important;margin:0 0 0 auto!important;padding:2px 8px!important;border:1px solid #d6d6dc!important;border-radius:10px!important;background:none!important;font-size:12px!important;font-weight:500!important;color:#8a8a90!important}',
      'html.darkmode .gallog-wrapping .btn-mline{border-color:#48484c!important;color:#a5a5ab!important}',
      '.gallog-wrapping .no-mgall{padding:22px 0 8px!important;text-align:center!important}',
      '.gallog-wrapping .no-mgall .txt{font-size:14px!important;color:#8a8a90!important}',
      '.gallog-wrapping ul.gall-detail-lst{margin:0!important;padding:0!important;list-style:none!important}',
      '.gallog-wrapping ul.gall-detail-lst > li{margin:0!important;padding:12px 0!important;background-image:none!important;border-top:1px solid #f0f0f4!important;list-style:none!important}',
      '.gallog-wrapping ul.gall-detail-lst > li:first-child{border-top:0!important}',
      'html.darkmode .gallog-wrapping ul.gall-detail-lst > li{border-color:#3d3d41!important}',
      '.gallog-wrapping .gall-detail-lnktb,.gallog-wrapping .gall-detail-lnktb .lt{display:block!important;position:static!important;width:auto!important;max-width:none!important;table-layout:auto!important;white-space:normal!important;overflow:visible!important;text-overflow:clip!important;padding:0!important}',
      '.gallog-wrapping .gall-detail-lnktb .txt{display:block!important;font-size:15px!important;line-height:21px!important;color:#222!important;word-break:break-all!important;overflow-wrap:anywhere!important;white-space:normal!important}',
      'html.darkmode .gallog-wrapping .gall-detail-lnktb .txt{color:#eee!important}',
      '.gallog-wrapping .gall-detail-lnktb ul.ginfo{display:flex!important;flex-wrap:wrap!important;gap:8px!important;margin:4px 0 0!important;padding:0!important;font-size:12px!important;color:#8a8a90!important}',
      '.gallog-wrapping .gall-detail-lnktb ul.ginfo li{font-size:12px!important;color:#8a8a90!important}',
      '.gallog-wrapping #guest_write{margin:0!important}',
      '.gallog-wrapping .comment-write-btm.nomg:not(:has(textarea)){display:none!important}',
      '.gallog-wrapping .comment-write-btm.nomg{padding:0!important;border:0!important;background:none!important}',
      '.gallog-wrapping #guest_write .comment-write{border:0!important;border-radius:0!important;background:none!important;padding:0!important;box-sizing:border-box!important}',
      '.gallog-wrapping #guest_write .who-lst{display:flex!important;gap:8px!important;margin:0 0 8px!important;padding:0!important;list-style:none!important}',
      '.gallog-wrapping #guest_write .who-lst li{flex:1 1 0!important;min-width:0!important;margin:0!important}',
      '.gallog-wrapping #guest_write .ipt{display:block!important;width:100%!important;height:38px!important;box-sizing:border-box!important;padding:0 10px!important;border:1px solid #d6d6dc!important;border-radius:10px!important;background:#fff!important;color:#222!important;font-size:15px!important;outline:0!important}',
      'html.darkmode .gallog-wrapping #guest_write .ipt{background:#2c2c2e!important;border-color:#48484c!important;color:#eee!important}',
      '.gallog-wrapping #guest_write .comment-caption{display:block!important;width:100%!important;min-height:64px!important;margin:0!important;padding:10px!important;border:1px solid #d6d6dc!important;border-radius:10px!important;background:#fff!important;color:#222!important;font-size:15px!important;line-height:21px!important;box-sizing:border-box!important;resize:none!important;outline:0!important}',
      'html.darkmode .gallog-wrapping #guest_write .comment-caption{background:#2c2c2e!important;border-color:#48484c!important;color:#eee!important}',
      '.gallog-wrapping #guest_write .btm-wrt-btns{display:flex!important;justify-content:flex-end!important;height:auto!important;margin:8px 0 0!important;padding:0!important;border:0!important}',
      '.gallog-wrapping #guest_write .btm-wrt-btns .rt{position:static!important}',
      'html.darkmode .gallog-wrapping #guest_write .btm-wrt-btns,html.darkmode .gallog-wrapping .comment-write-btm{background:transparent!important}',
      '.gallog-wrapping .sel-box,.gallog-wrapping .sel-wrap,.gallog-wrapping .gallog-sel,.gallog-wrapping .btm-sel-box,.gallog-wrapping .list-sel-box,.gallog-wrapping .sort-box,.gallog-wrapping .sub-menu,.gallog-wrapping .gallog-menu-box,.gallog-wrapping div:has(> .sel-box),.gallog-wrapping div:has(> select.sel),.gallog-wrapping div:has(> .btn-mline),.gallog-wrapping section:has(> .sel-box){border:0!important;border-top:0!important;border-bottom:0!important;background:none!important;background-color:transparent!important;box-shadow:none!important;outline:0!important}',
      'html.darkmode .gallog-wrapping .sel-box,html.darkmode .gallog-wrapping .sel-wrap,html.darkmode .gallog-wrapping .gallog-sel,html.darkmode .gallog-wrapping .btm-sel-box,html.darkmode .gallog-wrapping .list-sel-box,html.darkmode .gallog-wrapping .sort-box,html.darkmode .gallog-wrapping .sub-menu,html.darkmode .gallog-wrapping .gallog-menu-box,html.darkmode .gallog-wrapping div:has(> .sel-box),html.darkmode .gallog-wrapping div:has(> select.sel),html.darkmode .gallog-wrapping div:has(> .btn-mline),html.darkmode .gallog-wrapping section:has(> .sel-box){border:0!important;border-top:0!important;border-bottom:0!important;background:none!important;background-color:transparent!important;box-shadow:none!important}',
      '.gallog-wrapping select.sel{border:0!important;background:none!important;background-color:transparent!important;box-shadow:none!important;outline:0!important;margin-right:44px!important}',
      'html.darkmode .gallog-wrapping select.sel{color:#eee!important;border:0!important;background:none!important;background-color:transparent!important}',
      '.dcapp-gallog-hide{display:none!important}',
      // 갤러리 관리 내역(/managehistory/...): 앱 카드 스타일 + 다크모드 대응
      'html.dcapp-managehistory body{background:#f2f2f7!important}',
      'html.darkmode.dcapp-managehistory body{background:#000!important}',
      'html.dcapp-managehistory header,html.dcapp-managehistory .header,html.dcapp-managehistory footer,html.dcapp-managehistory .footer,html.dcapp-managehistory .all-tit-box{display:none!important}',
      'html.dcapp-managehistory .tab-twoline{background:transparent!important;border:0!important;padding:10px 12px 8px!important}',
      'html.dcapp-managehistory .tab-twoline ul.tab-lst{display:flex!important;gap:4px!important;padding:4px!important;border-radius:12px!important;background:rgba(120,120,128,.12)!important;border:0!important}',
      'html.darkmode.dcapp-managehistory .tab-twoline ul.tab-lst{background:rgba(120,120,128,.24)!important}',
      'html.dcapp-managehistory .tab-twoline ul.tab-lst > li{flex:1 1 0!important;border:0!important;background:transparent!important;border-radius:9px!important;overflow:hidden!important}',
      'html.dcapp-managehistory .tab-twoline ul.tab-lst > li > a,html.dcapp-managehistory .tab-twoline ul.tab-lst > li > button{display:flex!important;align-items:center!important;justify-content:center!important;width:100%!important;height:34px!important;border:0!important;border-radius:9px!important;font-size:13px!important;font-weight:600!important;background:transparent!important;color:#636366!important}',
      'html.darkmode.dcapp-managehistory .tab-twoline ul.tab-lst > li > a,html.darkmode.dcapp-managehistory .tab-twoline ul.tab-lst > li > button{color:#aeaeb2!important}',
      'html.dcapp-managehistory .tab-twoline ul.tab-lst > li.on > a,html.dcapp-managehistory .tab-twoline ul.tab-lst > li.on > button,html.dcapp-managehistory .tab-twoline ul.tab-lst > li > a.on{background:#fff!important;color:#1c1c1e!important;box-shadow:0 1px 3px rgba(0,0,0,.12)!important}',
      'html.darkmode.dcapp-managehistory .tab-twoline ul.tab-lst > li.on > a,html.darkmode.dcapp-managehistory .tab-twoline ul.tab-lst > li.on > button,html.darkmode.dcapp-managehistory .tab-twoline ul.tab-lst > li > a.on{background:#2c2c2e!important;color:#f5f5f7!important}',
      'html.dcapp-managehistory .ct-info-box{margin:4px 12px 10px!important;padding:12px 14px!important;border-radius:12px!important;border:0!important;background:rgba(120,120,128,.08)!important;font-size:13px!important;line-height:1.45!important}',
      'html.darkmode.dcapp-managehistory .ct-info-box{background:#1c1c1e!important;color:#aeaeb2!important}',
      // 빈 결과('내역이 없습니다')는 디시가 글자색을 검정으로 고정해 둬서 검은 배경에서 안 보였음
      'html.darkmode.dcapp-managehistory .full-info-box .tit{color:#f5f5f7!important}',
      'html.darkmode.dcapp-managehistory .full-info-box .txt{color:#aeaeb2!important}',
      'html.dcapp-managehistory .adm-detail-lst{background:#fff!important;border-radius:14px!important;margin:0 12px 10px!important;padding:10px 14px!important;border:1px solid rgba(0,0,0,.05)!important;box-shadow:0 1px 2px rgba(0,0,0,.04)!important}',
      'html.darkmode.dcapp-managehistory .adm-detail-lst{background:#1c1c1e!important;border-color:rgba(255,255,255,.08)!important;box-shadow:none!important}',
      'html.dcapp-managehistory ul.adm-detail-inr{display:flex!important;flex-direction:column!important;gap:0!important;background:transparent!important;border:0!important;padding:0!important;margin:0!important}',
      'html.dcapp-managehistory ul.adm-detail-inr > li{background:transparent!important;border:0!important;border-bottom:1px solid rgba(120,120,128,.12)!important;border-radius:0!important;padding:6px 0!important;margin:0!important;box-shadow:none!important}',
      'html.dcapp-managehistory ul.adm-detail-inr > li:last-child{border-bottom:0!important}',
      'html.dcapp-managehistory .con-search-box{margin:0 12px 10px!important;padding:0!important;background:transparent!important;border:0!important}',
      'html.dcapp-managehistory .con-search-box > div,html.dcapp-managehistory .con-search-box .search-box,html.dcapp-managehistory .con-search-box .sch-box{display:flex!important;align-items:center!important;border-radius:12px!important;border:1px solid rgba(120,120,128,.22)!important;background:#fff!important;overflow:hidden!important;padding:0 10px!important;height:40px!important;box-sizing:border-box!important}',
      'html.darkmode.dcapp-managehistory .con-search-box > div,html.darkmode.dcapp-managehistory .con-search-box .search-box,html.darkmode.dcapp-managehistory .con-search-box .sch-box{background:#1c1c1e!important;border-color:rgba(255,255,255,.14)!important}',
      'html.dcapp-managehistory .con-search-box input[type="text"],html.dcapp-managehistory .con-search-box input[type="search"],html.dcapp-managehistory #search{border:0!important;outline:0!important;background:transparent!important;font-size:14px!important;height:38px!important;flex:1 1 auto!important}',
      'html.darkmode.dcapp-managehistory .con-search-box input[type="text"],html.darkmode.dcapp-managehistory .con-search-box input[type="search"],html.darkmode.dcapp-managehistory #search{color:#f5f5f7!important}',
      // 실시간 베스트(dcbest): 상단 중복 헤더 정리 + 실베/실베라이트/실베나이트 세그먼트 탭 앱 스타일
      'html.dcapp-dcbest section.gall-tit-group,html.dcapp-dcbest .gall-tit-box{display:none!important}',
      'html.dcapp-dcbest .livebest-tab{display:flex!important;gap:4px!important;margin:8px 12px 6px!important;padding:4px!important;border-radius:12px!important;background:rgba(120,120,128,.12)!important;border:0!important;box-sizing:border-box!important}',
      'html.darkmode.dcapp-dcbest .livebest-tab{background:rgba(120,120,128,.24)!important}',
      'html.dcapp-dcbest .livebest-tab > a{flex:1 1 0!important;display:flex!important;align-items:center!important;justify-content:center!important;height:34px!important;margin:0!important;padding:0 6px!important;border:0!important;border-radius:9px!important;background:transparent!important;color:#636366!important;font-size:13px!important;font-weight:600!important;text-decoration:none!important;white-space:nowrap!important}',
      'html.darkmode.dcapp-dcbest .livebest-tab > a{color:#aeaeb2!important}',
      'html.dcapp-dcbest .livebest-tab > a.on{background:#fff!important;color:#1c1c1e!important;box-shadow:0 1px 3px rgba(0,0,0,.12)!important}',
      'html.darkmode.dcapp-dcbest .livebest-tab > a.on{background:#2c2c2e!important;color:#f5f5f7!important}',
      'html.dcapp-dcbest ul.gall-detail-lst > li .gall-detail-lnktb a.lt{display:grid!important;grid-template-columns:56px minmax(0,1fr)!important;grid-template-rows:auto auto!important;column-gap:12px!important;row-gap:4px!important;align-items:center!important;padding-left:12px!important;margin-left:0!important}',
      'html.dcapp-dcbest ul.gall-detail-lst .thum-img{display:block!important;grid-column:1!important;grid-row:1 / span 2!important;float:none!important;width:56px!important;height:56px!important;margin:0!important;border-radius:10px!important;overflow:hidden!important;background:rgba(120,120,128,.12)!important}',
      'html.dcapp-dcbest ul.gall-detail-lst .thum-img img{width:100%!important;height:100%!important;object-fit:cover!important;display:block!important;border-radius:10px!important}',
      'html.dcapp-dcbest ul.gall-detail-lst .sp-lst-bestlight,html.dcapp-dcbest ul.gall-detail-lst .sp-lst-bestnight,html.dcapp-dcbest ul.gall-detail-lst .sp-lst-best{display:none!important}',
      'html.dcapp-dcbest ul.gall-detail-lst > li .subject-add{grid-column:2!important;grid-row:1!important;min-width:0!important;padding-left:0!important;margin-left:0!important}',
      'html.dcapp-dcbest ul.gall-detail-lst > li ul.ginfo{grid-column:2!important;grid-row:2!important;min-width:0!important;padding-left:0!important;margin-left:0!important}',
      'html.dcapp-dcbest ul.gall-detail-lst .subjectin > b:first-child{display:inline-flex!important;align-items:center!important;padding:1px 7px!important;margin-right:5px!important;border-radius:999px!important;background:rgba(59,72,144,.12)!important;color:#3b4890!important;font-size:11px!important;font-weight:700!important;line-height:1.5!important;vertical-align:1px!important}',
      'html.darkmode.dcapp-dcbest ul.gall-detail-lst .subjectin > b:first-child{background:rgba(130,150,255,.2)!important;color:#a8b8ff!important}',
      // 삭제/숨김 처리된 게시물: 디시 원본 헤더·강아지 페이지 숨기고 앱 카드 UI 표시
      'html.dcapp-deleted-post,html.dcapp-deleted-post body{background:#f2f2f7!important;min-height:100vh!important;margin:0!important;padding:0!important}',
      'html.darkmode.dcapp-deleted-post,html.darkmode.dcapp-deleted-post body{background:#000!important}',
      'html.dcapp-deleted-post header,html.dcapp-deleted-post .header,html.dcapp-deleted-post footer,html.dcapp-deleted-post .footer,html.dcapp-deleted-post .container,html.dcapp-deleted-post .penalty-box{display:none!important}',
      '#dcapp-deleted-card{position:fixed!important;inset:0!important;display:flex!important;align-items:center!important;justify-content:center!important;padding:24px!important;z-index:2147483000!important;background:#f2f2f7!important}',
      'html.darkmode #dcapp-deleted-card{background:#000!important}',
      '#dcapp-deleted-card .dcapp-del-box{width:min(320px,100%)!important;background:#fff!important;color:#1c1c1e!important;border-radius:18px!important;padding:26px 20px 20px!important;text-align:center!important;box-shadow:0 8px 28px rgba(0,0,0,.08)!important}',
      'html.darkmode #dcapp-deleted-card .dcapp-del-box{background:#1c1c1e!important;color:#f5f5f7!important;box-shadow:none!important;border:1px solid rgba(255,255,255,.08)!important}',
      '#dcapp-deleted-card .dcapp-del-ico{font-size:34px!important;margin-bottom:10px!important;line-height:1!important}',
      '#dcapp-deleted-card .dcapp-del-tit{font-size:16px!important;font-weight:700!important;margin:0 0 6px!important}',
      '#dcapp-deleted-card .dcapp-del-sub{font-size:13px!important;color:#8e8e93!important;margin:0 0 18px!important}',
      '#dcapp-deleted-card .dcapp-del-btn{display:inline-flex!important;align-items:center!important;justify-content:center!important;width:100%!important;height:42px!important;border:0!important;border-radius:12px!important;background:#3b4890!important;color:#fff!important;font-size:14px!important;font-weight:600!important;cursor:pointer!important}',
      // 마이너/메이저 갤러리 정보 팝업: 앱 둥근 카드 스타일 + 다크모드
      '#minor_info_pop .layer-popup-inner,#major_info_pop .layer-popup-inner,#minor_info_pop .popup-inner,#major_info_pop .popup-inner,.layer-center-popup[id*="info_pop"] .layer-popup-inner{border-radius:18px!important;overflow:hidden!important;box-shadow:0 14px 40px rgba(0,0,0,.32)!important;border:1px solid rgba(0,0,0,.06)!important;background:#fff!important}',
      'html.darkmode #minor_info_pop .layer-popup-inner,html.darkmode #major_info_pop .layer-popup-inner,html.darkmode #minor_info_pop .popup-inner,html.darkmode #major_info_pop .popup-inner,html.darkmode .layer-center-popup[id*="info_pop"] .layer-popup-inner{background:#1c1c1e!important;border-color:rgba(255,255,255,.12)!important}',
      '#minor_info_pop .pp-box,#major_info_pop .pp-box,.layer-center-popup[id*="info_pop"] .pp-box{background:#fff!important;border-radius:18px!important;padding-bottom:16px!important;border:0!important}',
      'html.darkmode #minor_info_pop .pp-box,html.darkmode #major_info_pop .pp-box,html.darkmode .layer-center-popup[id*="info_pop"] .pp-box{background:#1c1c1e!important;color:#f5f5f7!important}',
      '#minor_info_pop .pp-tit-box,#major_info_pop .pp-tit-box,.layer-center-popup[id*="info_pop"] .pp-tit-box{background:transparent!important;border-bottom:1px solid rgba(120,120,128,.16)!important;padding:14px 16px!important;display:flex!important;align-items:center!important;justify-content:space-between!important}',
      '#minor_info_pop .pp-tit2,#major_info_pop .pp-tit2,.layer-center-popup[id*="info_pop"] .pp-tit2{font-size:16px!important;font-weight:700!important;letter-spacing:-.01em!important}',
      '#minor_info_pop .btn-x-close,#major_info_pop .btn-x-close,.layer-center-popup[id*="info_pop"] .btn-x-close{border-radius:999px!important;background-color:rgba(120,120,128,.14)!important}',
      'html.darkmode #minor_info_pop .btn-x-close,html.darkmode #major_info_pop .btn-x-close,html.darkmode .layer-center-popup[id*="info_pop"] .btn-x-close{background-color:rgba(255,255,255,.14)!important}',
      '#minor_info_pop .gall_history_btn,#major_info_pop .gall_history_btn,.layer-center-popup[id*="info_pop"] button[onclick*="managehistory"]{border-radius:12px!important;font-weight:600!important;height:40px!important}',
      'div.container > div.sec-wrap-sub > div.brick-wid > section.grid.clkhigh > div{display:none!important}',
      '.gallog-wrapping #guest_write .btn-comment-write{height:34px!important;min-width:64px!important;padding:0 16px!important;border:0!important;border-radius:17px!important;background:#3b4890!important;color:#fff!important;font-size:14px!important;font-weight:700!important}',
      'html.darkmode .gallog-wrapping #guest_write .btn-comment-write{background:#5a6bc4!important}',
      '.gallog-wrapping .all-comment-lst li.comment{position:relative!important;padding:12px 0!important;background:none!important;border-top:1px solid #f0f0f4!important}',
      '.gallog-wrapping .all-comment-lst li.comment:first-child{border-top:0!important}',
      'html.darkmode .gallog-wrapping .all-comment-lst li.comment{border-color:#3d3d41!important}',
      '.gallog-wrapping .all-comment-lst .nick{font-size:14px!important;font-weight:600!important;color:#222!important;text-decoration:none!important}',
      'html.darkmode .gallog-wrapping .all-comment-lst .nick{color:#eee!important}',
      '.gallog-wrapping .all-comment-lst .txt{margin:4px 0 0!important;font-size:15px!important;line-height:21px!important;color:#222!important;word-break:break-all!important}',
      'html.darkmode .gallog-wrapping .all-comment-lst .txt{color:#eee!important}',
      '.gallog-wrapping .gallog-wrap-lst{background:none!important}',
      '.gallog-wrapping .gallog-wrap-lst .all-comment-lst li .date,.gallog-wrapping .gallog-wrap-lst .all-comment-lst .comment-add .date{position:static!important;left:auto!important;bottom:auto!important;display:inline-block!important;margin-top:6px!important;font-size:12px!important;color:#8a8a90!important}',
      '.gallog-wrapping .gallog-wrap-lst .all-comment-lst li .modify{position:static!important;top:auto!important;right:auto!important;bottom:auto!important;display:inline-flex!important;align-items:center!important;margin:6px 0 0 8px!important}',
      '.gallog-wrapping .all-comment-lst .modify button,.gallog-wrapping .all-comment-lst .modify a{height:24px!important;padding:0 8px!important;border:1px solid #d6d6dc!important;border-radius:12px!important;background:none!important;font-size:12px!important;color:#8a8a90!important}',
      'html.darkmode .gallog-wrapping .all-comment-lst .modify button,html.darkmode .gallog-wrapping .all-comment-lst .modify a{border-color:#48484c!important;color:#a5a5ab!important}'
    );
    // 글 본문의 디시 투표 상자(제목·보기·썸네일·득표 막대·투표하기/공유): 디시 클래스는 그대로 두고 모양만 앱 카드로
    rules.push(
      '.vote-view-scope{margin:14px 0!important;border:0!important;background:transparent!important;box-shadow:none!important;padding:0!important}',
      'iframe[id^="vote_iframe"],.thum-txtin iframe[src*="vote"],.thum-txtin iframe[src*="poll"]{width:100%!important;border:0!important;background:transparent!important;box-shadow:none!important;border-radius:16px!important;overflow:hidden!important}',
      '.vote-view-inner{border:1px solid rgba(0,0,0,0.12)!important;border-radius:16px!important;background:#fff!important;box-shadow:none!important;overflow:hidden!important;padding:0!important;box-sizing:border-box!important}',
      '.vote-view-top{padding:14px 16px!important;border-bottom:1px solid #f0f0f4!important;background:#fff!important}',
      '.vote-view-top .vote-tit-inner{font-size:16px!important;font-weight:700!important;color:#222!important;letter-spacing:-.3px!important}',
      '.vote-date-lst li{font-size:12px!important;color:#8a8a90!important;letter-spacing:0!important}',
      '.vote-date-lst li::before{background:#d6d6dc!important}',
      '.vote-view-result .all-ct{padding:12px 16px!important}',
      '.vote-view-result .vote-join{font-size:13px!important;color:#666!important;letter-spacing:0!important}',
      '.vote-view-result .vote-join .ct{color:#3b4890!important;font-weight:700!important}',
      '.vote-view-result .vote-join:before{background-color:#d6d6dc!important}',
      '.vote-view-result .vote-go-txt{font-size:13px!important;color:#3b4890!important;font-weight:600!important;text-decoration:none!important;letter-spacing:0!important}',
      '.vote-ask-wrap{background:#f7f8fb!important;padding:14px!important;border-radius:12px!important;border:0!important}',
      '.vote-ask-lst li+li{margin-top:8px!important}',
      '.vote-ask-lst li .lnk{box-sizing:border-box!important;min-height:52px!important;height:auto!important;padding:8px 12px!important;border:1px solid #e3e5ee!important;border-radius:12px!important;background:#fff!important}',
      '.vote-ask-lst li.on .lnk,.vote-ask-lst li.pick{border:2px solid #3b4890!important;padding:7px 11px!important}',
      '.vote-ask-lst .vote-thum{width:40px!important;height:40px!important;border:0!important;border-radius:10px!important;overflow:hidden!important;margin-right:10px!important}',
      '.vote-ask-lst .vote-txt{font-size:15px!important;color:#222!important;height:auto!important;min-height:40px!important;line-height:1.3!important;letter-spacing:0!important}',
      '.vote-ask-lst li.on .vote-txt{color:#3b4890!important;font-weight:700!important}',
      '.vote-gp-lst li{margin-top:8px!important;padding:12px 14px!important;border-radius:12px!important;background:#fff!important;box-shadow:0 1px 3px rgba(0,0,0,.05)!important}',
      '.vote-gp-lst li:first-child{margin-top:0!important;padding-top:12px!important}',
      '.vote-gp-lst .vote-txt{font-size:15px!important;color:#222!important;font-weight:600!important;letter-spacing:0!important}',
      '.vote-gp-lst .gp-img{height:10px!important;border-radius:6px!important;background:#ececf1!important}',
      '.vote-gp-lst .gp-percent{height:10px!important;border-radius:6px!important;background:#a9b0c8!important}',
      '.vote-gp-lst li:first-child .gp-percent{background:#3b4890!important}',
      '.vote-gp-lst .percent{font-size:14px!important;color:#3b4890!important;font-weight:700!important}',
      '.vote-gp-lst .vote-ct{font-size:12px!important;color:#8a8a90!important}',
      '.vote-thum-img{width:44px!important;height:44px!important;border:0!important;border-radius:10px!important;margin-right:10px!important}',
      '.vote-btn-box{margin:0!important;padding:14px 16px 16px!important;text-align:center!important}',
      '.btn-vote-go{height:38px!important;padding:0 28px!important;border:0!important;border-radius:19px!important;background:#3b4890!important;color:#fff!important;font-size:15px!important;font-weight:700!important}',
      '.btn-vote-sns,.vote-btn-box .sp-sharesns,.vote-btn-box button[class*="share"],.vote-btn-box a[class*="share"]{display:inline-flex!important;align-items:center!important;justify-content:center!important;width:38px!important;height:38px!important;border:1px solid rgba(0,0,0,0.08)!important;border-radius:50%!important;background:#f2f3f8!important;box-sizing:border-box!important;vertical-align:middle!important}',
      '.vote-btn-box .btn-vote-go + .sp-sharesns{margin-left:8px!important}',
      '.vote-status-info{padding:12px 16px 18px!important;background:#fff!important}',
      '.vote-sns-txt{color:#8a8a90!important}',
      '.vote-day{color:#8a8a90!important}',
      '.vote-orilnk-box{margin:0 0 12px!important;padding:0 16px!important}',
      '.vote-ori-lnk,.vote-ori-lnk2{color:#8a8a90!important}',
      'html.darkmode .vote-view-inner{background:#2c2c2e!important;border-color:rgba(255,255,255,0.16)!important;box-shadow:none!important}',
      'html.darkmode .vote-view-top{background:#2c2c2e!important;border-color:#3d3d41!important}',
      'html.darkmode .vote-view-top .vote-tit-inner{color:#eee!important}',
      'html.darkmode .vote-date-lst li{color:#a5a5ab!important}',
      'html.darkmode .vote-date-lst li::before,html.darkmode .vote-view-result .vote-join:before{background-color:#55565c!important}',
      'html.darkmode .vote-view-result .vote-join{color:#c7c7cc!important}',
      'html.darkmode .vote-view-result .vote-join .ct,html.darkmode .vote-view-result .vote-go-txt{color:#a9b4f0!important}',
      'html.darkmode .vote-ask-wrap{background:#1c1c1e!important}',
      'html.darkmode .vote-ask-lst li .lnk{background:#2c2c2e!important;border-color:#48484c!important}',
      'html.darkmode .vote-ask-lst li.on .lnk,html.darkmode .vote-ask-lst li.pick{border-color:#7d8ee0!important}',
      'html.darkmode .vote-ask-lst .vote-txt{color:#eee!important}',
      'html.darkmode .vote-ask-lst li.on .vote-txt{color:#a9b4f0!important}',
      'html.darkmode .vote-gp-lst li{background:#2c2c2e!important;box-shadow:none!important}',
      'html.darkmode .vote-gp-lst .vote-txt{color:#eee!important}',
      'html.darkmode .vote-gp-lst .gp-img{background:#48484c!important}',
      'html.darkmode .vote-gp-lst .gp-percent{background:#7a7d8c!important}',
      'html.darkmode .vote-gp-lst li:first-child .gp-percent{background:#7d8ee0!important}',
      'html.darkmode .vote-gp-lst .percent{color:#a9b4f0!important}',
      'html.darkmode .vote-gp-lst .vote-ct{color:#a5a5ab!important}',
      'html.darkmode .btn-vote-sns,html.darkmode .vote-btn-box .sp-sharesns,html.darkmode .vote-btn-box button[class*="share"],html.darkmode .vote-btn-box a[class*="share"]{background:#3a3a3c!important;border-color:rgba(255,255,255,0.12)!important}',
      'html.darkmode .vote-status-info{background:#2c2c2e!important}',
      'html.darkmode .vote-sns-txt,html.darkmode .vote-day,html.darkmode .vote-ori-lnk,html.darkmode .vote-ori-lnk2{color:#a5a5ab!important}',
      // 본문 내 인라인 투표([class*="vote"] / [class*="poll"]): 바깥 래퍼 이중 테두리·패딩 제거
      '.thum-txtin > div[class*="vote"],.thum-txtin > div[class*="poll"]{margin:14px 0!important;border:0!important;background:transparent!important;box-shadow:none!important;padding:0!important;box-sizing:border-box!important}',
      '.vote_box,.vote-box,.dc_vote,.vote_wrap,.vote-wrap,.poll_box,.poll-box{margin:14px 0!important;border:1px solid rgba(0,0,0,0.12)!important;border-radius:16px!important;background:#fff!important;box-shadow:none!important;overflow:hidden!important;padding:14px 16px!important;box-sizing:border-box!important}',
      'html.darkmode .vote_box,html.darkmode .vote-box,html.darkmode .dc_vote,html.darkmode .vote_wrap,html.darkmode .vote-wrap,html.darkmode .poll_box,html.darkmode .poll-box{background:#2c2c2e!important;border-color:rgba(255,255,255,0.16)!important;box-shadow:none!important;color:#eee!important}',
      '.thum-txtin [class*="vote"] [class*="tit"],.thum-txtin [class*="poll"] [class*="tit"],.vote_box .vote_tit,.vote-box .vote-tit,.dc_vote .vote_tit{font-size:16px!important;font-weight:700!important;color:#222!important;margin:0 0 10px!important}',
      '.thum-txtin [class*="vote"] li,.thum-txtin [class*="poll"] li,.vote_box .vote_list li,.vote-box .vote-list li,.dc_vote li{margin-top:8px!important;padding:10px 12px!important;border:1px solid #e3e5ee!important;border-radius:12px!important;background:#f7f8fb!important}',
      '.thum-txtin [class*="vote"] [class*="bar"],.thum-txtin [class*="poll"] [class*="bar"],.vote_box .vote_bar,.vote-box .vote-bar{height:10px!important;border-radius:6px!important;background:#ececf1!important;overflow:hidden!important}',
      '.thum-txtin [class*="vote"] [class*="bar"] > span,.thum-txtin [class*="poll"] [class*="bar"] > span,.vote_box .vote_bar > span,.vote-box .vote-bar > span,.vote_box .vote_per,.vote-box .vote-per{border-radius:6px!important;background:#3b4890!important}',
      '.thum-txtin [class*="vote"] button,.thum-txtin [class*="poll"] button,.vote_box .btn_vote,.vote-box .btn-vote{border-radius:18px!important}',
      'html.darkmode .thum-txtin [class*="vote"] [class*="tit"],html.darkmode .thum-txtin [class*="poll"] [class*="tit"],html.darkmode .vote_box .vote_tit,html.darkmode .vote-box .vote-tit,html.darkmode .dc_vote .vote_tit{color:#eee!important}',
      'html.darkmode .thum-txtin [class*="vote"] li,html.darkmode .thum-txtin [class*="poll"] li,html.darkmode .vote_box .vote_list li,html.darkmode .vote-box .vote-list li,html.darkmode .dc_vote li{background:#1c1c1e!important;border-color:#48484c!important;color:#eee!important}',
      'html.darkmode .thum-txtin [class*="vote"] [class*="bar"],html.darkmode .thum-txtin [class*="poll"] [class*="bar"],html.darkmode .vote_box .vote_bar,html.darkmode .vote-box .vote-bar{background:#48484c!important}',
      'html.darkmode .thum-txtin [class*="vote"] [class*="bar"] > span,html.darkmode .thum-txtin [class*="poll"] [class*="bar"] > span,html.darkmode .vote_box .vote_bar > span,html.darkmode .vote-box .vote-bar > span{background:#7d8ee0!important}'
    );
    // 투표 '공유하기' 버튼(투표 완료 줄의 공유 아이콘): 기본 네모 회색 테두리 대신 둥근 원형 버튼 + 앱 색 아이콘 (아이콘은 마스크로 그려 스프라이트에 기대지 않음)
    rules.push(
      '.vote-status-info .sp-sharesns,.vote-btn-box .sp-sharesns,.btn-vote-sns{display:inline-flex!important;align-items:center!important;justify-content:center!important;position:relative!important;box-sizing:border-box!important;width:38px!important;height:38px!important;min-width:38px!important;margin:0 0 0 8px!important;padding:0!important;border:1px solid #e3e5ee!important;border-radius:50%!important;background-color:#fff!important;background-image:none!important;box-shadow:none!important;font-size:0!important;line-height:0!important;text-indent:-9999px!important;overflow:hidden!important;vertical-align:middle!important}',
      '.vote-status-info .sp-sharesns::after,.vote-btn-box .sp-sharesns::after,.btn-vote-sns::after{content:none!important;display:none!important}',
      '.vote-status-info .sp-sharesns::before,.vote-btn-box .sp-sharesns::before,.btn-vote-sns::before{content:""!important;display:block!important;width:18px!important;height:18px!important;background-color:#3b4890!important;background-image:none!important;-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M12 3v12M8 7l4-4 4 4M5 12v7a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-7%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27 stroke-linecap=%27round%27 stroke-linejoin=%27round%27/%3E%3C/svg%3E")!important;-webkit-mask-repeat:no-repeat!important;-webkit-mask-position:center!important;-webkit-mask-size:contain!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M12 3v12M8 7l4-4 4 4M5 12v7a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2v-7%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27 stroke-linecap=%27round%27 stroke-linejoin=%27round%27/%3E%3C/svg%3E")!important;mask-repeat:no-repeat!important;mask-position:center!important;mask-size:contain!important;text-indent:0!important}',
      'html.darkmode .vote-status-info .sp-sharesns,html.darkmode .vote-btn-box .sp-sharesns,html.darkmode .btn-vote-sns{background-color:#3a3a3c!important;border-color:rgba(255,255,255,0.12)!important}',
      'html.darkmode .vote-status-info .sp-sharesns::before,html.darkmode .vote-btn-box .sp-sharesns::before,html.darkmode .btn-vote-sns::before{background-color:#a9b4f0!important}'
    );
    // 보이스리플 기본 UI / 재생 UI / 공유 팝업 UI (인라인 및 m.dcinside.com/voice/ iframe 공통)
    var voiceRules = [
      '.voice-box{height:auto!important;min-height:30px!important;margin:6px 0!important;width:auto!important;max-width:100%!important;display:flex!important;flex-wrap:wrap!important;align-items:center!important;gap:6px!important}',
      '.voice-box .btn-voice{display:inline-flex!important;align-items:center!important;justify-content:center!important;gap:5px!important;width:auto!important;height:30px!important;padding:0 12px!important;margin:0!important;border-radius:999px!important;font-size:12px!important;font-weight:600!important;line-height:1!important;letter-spacing:0!important;box-sizing:border-box!important;border:1px solid #e3e5ee!important;background:#f5f6fa!important;color:#444!important}',
      '.voice-box .btn-voice.go-sound{background:rgba(59,72,144,.10)!important;border-color:rgba(59,72,144,.22)!important;color:#3b4890!important}',
      '.voice-box .btn-voice .sp-voice{display:inline-block!important;width:12px!important;height:12px!important;margin:0!important;background:currentColor!important;-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M7 4l13 8-13 8V4z%27 fill=%27%23000%27/%3E%3C/svg%3E")!important;-webkit-mask-repeat:no-repeat!important;-webkit-mask-position:center!important;-webkit-mask-size:contain!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M7 4l13 8-13 8V4z%27 fill=%27%23000%27/%3E%3C/svg%3E")!important;mask-repeat:no-repeat!important;mask-position:center!important;mask-size:contain!important}',
      '.voice-box .voice-lnk,.voice-lnk{flex-basis:100%!important;margin-top:2px!important;font-size:12px!important;color:#8a8a90!important}',
      '.voice-box .voice-player{display:flex!important;align-items:center!important;justify-content:space-between!important;gap:8px!important;width:100%!important;max-width:340px!important;height:38px!important;padding:0 10px!important;border-radius:19px!important;background:#f2f4fa!important;border:1px solid #e1e4f0!important;box-sizing:border-box!important;overflow:visible!important}',
      '.voice-box .voice-player .voice-lt{float:none!important;flex:1 1 auto!important;min-width:0!important;display:flex!important;align-items:center!important;gap:8px!important}',
      '.voice-box .voice-player .voice-rt{float:none!important;flex:none!important;display:flex!important;align-items:center!important;gap:4px!important}',
      '.voice-player .play,.voice-player .sound,.voice-player .copy{float:none!important;flex:none!important;position:relative!important;width:26px!important;height:26px!important;margin:0!important;padding:0!important;border-radius:13px!important;background-color:transparent!important;background-image:none!important;display:inline-flex!important;align-items:center!important;justify-content:center!important;font-size:0!important;text-indent:-9999px!important;overflow:hidden!important}',
      '.voice-player .play::before,.voice-player .sound::before,.voice-player .copy::before{content:""!important;display:block!important;width:15px!important;height:15px!important;background-color:#3b4890!important;-webkit-mask-repeat:no-repeat!important;-webkit-mask-position:center!important;-webkit-mask-size:contain!important;mask-repeat:no-repeat!important;mask-position:center!important;mask-size:contain!important}',
      '.voice-player .play::before{-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M7 4l13 8-13 8V4z%27 fill=%27%23000%27/%3E%3C/svg%3E")!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M7 4l13 8-13 8V4z%27 fill=%27%23000%27/%3E%3C/svg%3E")!important}',
      '.voice-player .play.on::before{-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M6 4h4v16H6V4zm8 0h4v16h-4V4z%27 fill=%27%23000%27/%3E%3C/svg%3E")!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M6 4h4v16H6V4zm8 0h4v16h-4V4z%27 fill=%27%23000%27/%3E%3C/svg%3E")!important}',
      '.voice-player .sound::before{-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M11 5L6 9H2v6h4l5 4V5zm4.5 3.5a5 5 0 0 1 0 7M18.5 5.5a9 9 0 0 1 0 13%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27 stroke-linecap=%27round%27 stroke-linejoin=%27round%27/%3E%3C/svg%3E")!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M11 5L6 9H2v6h4l5 4V5zm4.5 3.5a5 5 0 0 1 0 7M18.5 5.5a9 9 0 0 1 0 13%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27 stroke-linecap=%27round%27 stroke-linejoin=%27round%27/%3E%3C/svg%3E")!important}',
      '.voice-player .sound.on::before{-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M11 5L6 9H2v6h4l5 4V5zm11 4l-6 6m0-6l6 6%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27 stroke-linecap=%27round%27 stroke-linejoin=%27round%27/%3E%3C/svg%3E")!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Cpath d=%27M11 5L6 9H2v6h4l5 4V5zm11 4l-6 6m0-6l6 6%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27 stroke-linecap=%27round%27 stroke-linejoin=%27round%27/%3E%3C/svg%3E")!important}',
      '.voice-player .copy::before{-webkit-mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Crect x=%279%27 y=%279%27 width=%2713%27 height=%2713%27 rx=%272%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27/%3E%3Cpath d=%27M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27/%3E%3C/svg%3E")!important;mask-image:url("data:image/svg+xml,%3Csvg xmlns=%27http://www.w3.org/2000/svg%27 viewBox=%270 0 24 24%27%3E%3Crect x=%279%27 y=%279%27 width=%2713%27 height=%2713%27 rx=%272%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27/%3E%3Cpath d=%27M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1%27 fill=%27none%27 stroke=%27%23000%27 stroke-width=%272%27/%3E%3C/svg%3E")!important}',
      '.voice-player .time{float:none!important;flex:none!important;width:auto!important;margin:0!important;line-height:1!important;font-size:12px!important;font-weight:600!important;font-variant-numeric:tabular-nums!important;color:#3b4890!important}',
      '.voice-player .prograss{float:none!important;flex:1 1 auto!important;width:auto!important;min-width:60px!important;height:4px!important;margin:0!important;border-radius:2px!important;background:rgba(59,72,144,.18)!important}',
      '.voice-player .prograss .bar{height:4px!important;border-radius:2px!important;background:#3b4890!important}',
      '.voice-player .prograss .bar::after{width:12px!important;height:12px!important;top:-4px!important;right:-6px!important;background:#3b4890!important;box-shadow:0 1px 3px rgba(0,0,0,.25)!important}',
      'html.darkmode .voice-box .btn-voice{background:#2c2c2e!important;border-color:rgba(255,255,255,.12)!important;color:#e5e5ea!important}',
      'html.darkmode .voice-box .btn-voice.go-sound{background:rgba(169,180,240,.16)!important;border-color:rgba(169,180,240,.28)!important;color:#a9b4f0!important}',
      'html.darkmode .voice-box .voice-player{background:#2c2c2e!important;border-color:rgba(255,255,255,.1)!important}',
      'html.darkmode .voice-player .play::before,html.darkmode .voice-player .sound::before,html.darkmode .voice-player .copy::before,html.darkmode .voice-player .prograss .bar,html.darkmode .voice-player .prograss .bar::after{background-color:#a9b4f0!important}',
      'html.darkmode .voice-player .time{color:#a9b4f0!important}',
      'html.darkmode .voice-player .prograss{background:rgba(169,180,240,.22)!important}',
      '.layer-popup-inner:has(.share-lst){border-radius:18px!important;overflow:hidden!important;background:#fff!important;border:1px solid rgba(0,0,0,.08)!important;box-shadow:0 10px 30px rgba(0,0,0,.2)!important}',
      '.layer-popup-inner:has(.share-lst) .ly-tit-box{border:0!important;background:none!important;padding:14px 48px 4px 16px!important}',
      '.layer-popup-inner:has(.share-lst) .ly-tit-box .tit{padding:0!important;font-size:16px!important;font-weight:700!important;color:#222!important;letter-spacing:0!important}',
      '.layer-popup-inner:has(.share-lst) .btn-x-close{width:28px!important;height:28px!important;border:0!important;border-radius:14px!important;background:#f0f0f4!important}',
      '.share-lst{display:flex!important;justify-content:center!important;gap:16px!important;padding:12px 16px 18px!important}',
      '.share-lst li{width:auto!important;min-width:68px!important}',
      '.share-lst li .icon::before{border-radius:14px!important}',
      '.share-lst li .txt{font-size:12px!important;font-weight:600!important;letter-spacing:0!important;margin-top:6px!important;color:#333!important}',
      'html.darkmode .layer-popup-inner:has(.share-lst){background:#2c2c2e!important;border-color:rgba(255,255,255,.12)!important;box-shadow:none!important}',
      'html.darkmode .layer-popup-inner:has(.share-lst) .ly-tit-box .tit,html.darkmode .share-lst li .txt{color:#eee!important}',
      'html.darkmode .layer-popup-inner:has(.share-lst) .btn-x-close{background:#3a3a3c!important}'
    ];
    rules.push.apply(rules, voiceRules);
    // 갤로그 '방명록 차단 설정' 팝업: 각진 박스 대신 둥근 카드, 둥근 X, 둥근 입력창, 알약형 저장 버튼 (다크모드 포함)
    rules.push(
      '#guestbook_block_setting .layer-popup-inner{box-sizing:border-box!important;max-width:calc(100% - 32px)!important;width:340px!important;border-radius:18px!important;background:#fff!important;overflow:hidden!important;box-shadow:0 10px 30px rgba(0,0,0,.2)!important;text-align:left!important;white-space:normal!important}',
      'html.darkmode #guestbook_block_setting .layer-popup-inner{background:#2c2c2e!important;box-shadow:none!important}',
      '#guestbook_block_setting .ly-tit-box{border:0!important;background:none!important;padding:16px 56px 0 18px!important;min-height:0!important}',
      '#guestbook_block_setting .ly-tit-box .tit{padding:0!important;font-size:17px!important;font-weight:700!important;color:#222!important;letter-spacing:0!important}',
      'html.darkmode #guestbook_block_setting .ly-tit-box .tit{color:#eee!important}',
      '#guestbook_block_setting .ly-tit-box .rt{top:12px!important;right:12px!important;transform:none!important}',
      '#guestbook_block_setting .btn-x-close{width:28px!important;height:28px!important;border:0!important;border-radius:14px!important;background:#f0f0f4!important;position:relative!important}',
      'html.darkmode #guestbook_block_setting .btn-x-close{background:#3a3a3c!important}',
      '#guestbook_block_setting .gallog-set-ly{padding:12px 18px 18px!important}',
      '#guestbook_block_setting .form-minifx-lst > li{border:0!important;padding:0 0 10px!important}',
      '#guestbook_block_setting .txtlbl{font-size:13px!important;color:#6e6e76!important;margin:0 0 6px!important}',
      'html.darkmode #guestbook_block_setting .txtlbl{color:#a5a5ab!important}',
      '#guestbook_block_setting .txt-box textarea{display:block!important;width:100%!important;min-height:120px!important;box-sizing:border-box!important;padding:12px!important;border:1px solid #d6d6dc!important;border-radius:14px!important;background:#f7f8fb!important;color:#222!important;font-size:15px!important;line-height:1.4!important;resize:none!important;outline:0!important}',
      '#guestbook_block_setting .txt-box textarea:focus{border-color:#3b4890!important;box-shadow:0 0 0 3px rgba(59,72,144,.16)!important}',
      'html.darkmode #guestbook_block_setting .txt-box textarea{background:#1c1c1e!important;border-color:#48484c!important;color:#eee!important}',
      '#guestbook_block_setting .ipt{border:1px solid #d6d6dc!important;border-radius:12px!important;padding:8px 12px!important;font-size:15px!important;box-sizing:border-box!important;background:#fff!important;color:#222!important}',
      'html.darkmode #guestbook_block_setting .ipt{background:#1c1c1e!important;border-color:#48484c!important;color:#eee!important}',
      '#guestbook_block_setting .dashlst li{color:#8a8a90!important;font-size:12px!important}',
      '#guestbook_block_setting .btn-line-blue{height:34px!important;min-width:56px!important;padding:0 14px!important;border:0!important;border-radius:17px!important;background:#3b4890!important;color:#fff!important;font-size:13px!important;font-weight:700!important;width:auto!important}',
      '#guestbook_block_setting .btm-btns-ctr{border:0!important;padding:10px 0 4px!important;text-align:center!important}',
      '#guestbook_block_setting .btn-line-inblue{height:40px!important;min-width:120px!important;padding:0 28px!important;border:0!important;border-radius:20px!important;background:#3b4890!important;color:#fff!important;font-size:15px!important;font-weight:700!important}',
      'html.darkmode #guestbook_block_setting .btn-line-inblue,html.darkmode #guestbook_block_setting .btn-line-blue{background:#5a6bc4!important}'
    );
    // 갤로그 방명록 입력 띠: '▼ 글 목록' 라벨은 앱이 CSS(::after)로 그린 것이라 DOM 버튼이 없음 → 라벨과 띠(44px 자리·배경·테두리)를 없애고 입력칸만 남김
    rules.push(
      'html.dcapp-nc.dcapp-pin .gallog-wrapping .comment-write-btm.nomg::after{content:none!important;display:none!important}',
      // 입력칸이 화면 아래로 고정되면 그 자리를 감싸던 흰 카드(section.grid)가 비어 남음 → 카드 자체를 접음 (입력 폼은 고정되어 그대로 씀. display:none은 폼까지 숨기므로 쓰지 않음)
      'html.dcapp-pin .gallog-wrapping .brick-wid > section.grid:has(> .comment-write-btm.nomg){padding:0!important;margin:0!important;height:0!important;min-height:0!important;border:0!important;border-radius:0!important;background:none!important;box-shadow:none!important;overflow:visible!important}',
      'html.dcapp-nc.dcapp-pin .gallog-wrapping .comment-write-btm.nomg{height:auto!important;min-height:0!important;padding:0!important;border:0!important;background:none!important}',
      'html.darkmode.dcapp-nc.dcapp-pin .gallog-wrapping .comment-write-btm.nomg{background:none!important;border:0!important}',
      'html.dcapp-pin body:has(.gallog-wrapping){padding-bottom:0!important}'
    );
    (cfg.selectors || []).forEach(function (s) {
      if (s && validSel(s)) rules.push(s + '{display:none!important}');
    });
    if (cfg.hideOriginalAttachments) rules.push('#dcapp-m .dcm-attach{display:none!important}');
    // 본문 사진 위에 뜨는 디시 기본 이미지 댓글 버튼(button.btn-imgcomment, #img_comment_open_btn<n>) 숨김 (설정 → 세부 설정)
    if (cfg.hideImgComment) rules.push('.btn-imgcomment,.img-comment{display:none!important}');   // 사진 댓글 버튼 + 미리보기·댓글 패널
    else rules.push('.btn-imgcomment{display:inline-block!important}');   // 댓글창을 열어도 사진 위 버튼은 남김 (누르면 열림/닫힘)
    // 본문 사진 위 디시 기본 '이미지 순서' 번호(data-nummark → .num)와 처음 몇 번 뜨는 안내 말풍선 숨김 (설정 → 세부 설정)
    if (cfg.imgNum === false) rules.push('.gall-thum-btm .imgwrap .num,.gall-thum-btm .imgwrap~.num,.thum-txtin .imgwrap .num,.thum-txtin .gifarea~.num,#img_num_tipbox{display:none!important}');
    var dcAccent = (cfg.tint && tintColor('rgb(59,72,144)', cfg.tint)) || '#3b4890';
    var dcAccentDark = (cfg.tint && tintColor('rgb(157,176,255)', cfg.tint)) || '#9db0ff';
    var dcDeferBorder = (cfg.tint && tintColor('rgb(198,204,226)', cfg.tint)) || '#d6d8e2';
    var dcDeferBg = (cfg.tint && tintColor('rgb(235,238,248)', cfg.tint)) || '#f2f3f8';
    rules.push('.cloned_card .gallview_head h3.title{color:' + dcAccent + '!important}', 'html.darkmode .cloned_card .gallview_head h3.title{color:' + dcAccentDark + '!important}');
    // 대댓글의 '@닉네임'은 앱 강조색(테마 색)으로
    rules.push('#comment_box a.mention,.img-comment a.mention{color:' + dcAccent + '!important;font-weight:600;text-decoration:none!important;margin-right:2px}',
      'html.darkmode #comment_box a.mention,html.darkmode .img-comment a.mention{color:' + dcAccentDark + '!important}');
    if (cfg.tint) {
      rules.push(
        '#comment_box .paging.alg-ct .pgnum strong{color:' + dcAccent + '!important}',
        '#dcapp-m .dcm-cpage strong{background:' + dcAccent + '!important}',
        '#comment_box .paging.alg-ct .prev::after,#comment_box .paging.alg-ct .next::after{border-color:' + dcAccent + '!important}',
        'html.darkmode #comment_box .paging.alg-ct .pgnum strong{color:' + dcAccentDark + '!important}',
        'html.darkmode #comment_box .paging.alg-ct .prev::after,html.darkmode #comment_box .paging.alg-ct .next::after{border-color:' + dcAccentDark + '!important}',
        '#dcapp-pager a.on,.btn-comment-write,.btn-vote-go,.gallog-wrapping #guest_write .btn-comment-write{background:' + dcAccent + '!important}',
        'html.darkmode #dcapp-pager a.on,html.darkmode .btn-comment-write,html.darkmode .btn-vote-go,html.darkmode .gallog-wrapping #guest_write .btn-comment-write{background:' + dcAccentDark + '!important}',
        '.gallog-wrapping .menu-box li.on a,.vote-view-result .vote-join .ct,.vote-view-result .vote-go-txt{color:' + dcAccent + '!important}',
        'html.darkmode .gallog-wrapping .menu-box li.on a,html.darkmode .vote-view-result .vote-join .ct,html.darkmode .vote-view-result .vote-go-txt{color:' + dcAccentDark + '!important}'
      );
    }
    if (cfg.deferImages) rules.push('.thum-txtin .dcapp-defer-img{display:none!important}', '.imgwrap:has(.dcapp-defer-img) + .btn-imgcomment,.imgwrap:has(.dcapp-defer-img) .btn-imgcomment,.dcapp-defer-img + .btn-imgcomment{display:none!important}', '.dcapp-defer-btn,.dcapp-defer-all{display:flex;align-items:center;justify-content:center;width:100%;box-sizing:border-box;height:44px;margin:8px 0;padding:0 12px;border:1px solid ' + dcDeferBorder + ';border-radius:10px;background:' + dcDeferBg + ';color:' + dcAccent + ';font-size:14px;font-weight:600;font-family:inherit;-webkit-appearance:none}', '.dcapp-defer-btn:disabled,.dcapp-defer-all:disabled{opacity:.6}', 'html.darkmode .dcapp-defer-btn,html.darkmode .dcapp-defer-all{background:#2c2c2e;border-color:#3d3d40;color:' + dcAccentDark + '}');
    // 사용자가 고른 글꼴 (설정 → 글꼴). FontFace ArrayBuffer로 로드해 커스텀 스킴 차단 우회
    var wf = cfg.webFont;
    if (wf && /^[a-z0-9-]+$/.test(String(wf.id || ''))) {
      // 글 목록·글·댓글·입력칸·버튼의 글자 (아이콘 글꼴은 자기 font-family를 따로 쓰므로 그대로 남음)
      rules.push('body,input,textarea,select,button,.gall-detail-lst .subjectin,.gallview-tit-box .tit,.thum-txtin,.cmt-txt{font-family:"DCAppFont","Apple SD Gothic Neo",-apple-system,sans-serif!important}');
    }
    var fs = cfg.fontSizes || {};
    rules.push('.gallview-tit-box .tit{font-size:' + (fs.title || 17) + 'px!important}');
    rules.push('.thum-txtin{font-size:' + (fs.body || 16) + 'px!important}');
    rules.push('.all-comment-lst .txt,.all-comment-lst .cmt-txt,.cmt-txt{font-size:' + (fs.comment || 15) + 'px!important}');
    rules.push('.gall-detail-lst .subjectin{font-size:' + (fs.list || 16) + 'px!important}');
    return rules.join('\n');
  }
  var loadedFontKey = '';
  function b64ToBytes(b64) {
    var bin = atob(b64);
    var len = bin.length;
    var bytes = new Uint8Array(len);
    for (var i = 0; i < len; i++) bytes[i] = bin.charCodeAt(i);
    return bytes;
  }
  function removeDCAppFonts() {
    if (!document.fonts) return;
    document.fonts.forEach(function (f) {
      if (f.family === 'DCAppFont' || f.family === '"DCAppFont"') {
        document.fonts.delete(f);
      }
    });
  }
  function loadFontWeight(id, weight, cssWeight, expectKey) {
    var handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dcappFont;
    if (!handler || typeof FontFace === 'undefined') return Promise.resolve();
    return handler.postMessage({ id: id, weight: weight }).then(function (b64) {
      if (!b64 || loadedFontKey !== expectKey) return;
      var face = new FontFace('DCAppFont', b64ToBytes(b64), { weight: cssWeight, style: 'normal', display: 'swap' });
      return face.load().then(function (loaded) {
        if (loadedFontKey === expectKey) document.fonts.add(loaded);
      });
    }).catch(function () {});
  }
  function syncWebFont(wf) {
    if (!wf || !/^[a-z0-9-]+$/.test(String(wf.id || ''))) {
      if (loadedFontKey) {
        loadedFontKey = '';
        removeDCAppFonts();
      }
      return;
    }
    var key = wf.id + ':' + (wf.bold ? '1' : '0');
    if (loadedFontKey === key) return;
    loadedFontKey = key;
    removeDCAppFonts();
    loadFontWeight(wf.id, 'regular', '400', key);
    if (wf.bold) loadFontWeight(wf.id, 'bold', '700', key);
  }
  function ensureStyle() {
    syncWebFont(cfg.webFont);
    var st = document.getElementById(STYLE_ID);
    if (!st) {
      st = document.createElement('style');
      st.id = STYLE_ID;
      (document.head || document.documentElement).appendChild(st);
    }
    var css = buildCSS();
    if (st.textContent !== css) st.textContent = css;
  }

  // ---------- 글/댓글 단위 찾기 ----------
  // ---------- 읽은 글: 앱이 기억한 글은 목록에서 보라색 (웹뷰 방문 기록이 지워져도 유지) ----------
  var readSet = null;
  function postKeyOf(href) {
    var pc = String(href || '').match(/^(?:https?:\/\/gall\.dcinside\.com)?\/(?:(mgallery|mini|person)\/)?board\/view\/?\?([^#]*)/);
    if (pc) {
      var q = new URLSearchParams(pc[2]), id = q.get('id'), no = q.get('no');
      if (!id || !no) return null;
      return (pc[1] === 'mini' ? 'mi$' : (pc[1] === 'person' ? 'pr$' : '')) + id + '/' + no;
    }
    var m = String(href || '').match(/\/(board|mini|person)\/([^\/?#]+)\/(\d+)/);
    if (!m) return null;
    var g = m[2].replace(/^(mi|pr)\$/, '');
    return (m[1] === 'mini' ? 'mi$' : (m[1] === 'person' ? 'pr$' : '')) + g + '/' + m[3];
  }
  function markReadRows() {
    if (!readSet) return;
    document.querySelectorAll('ul.gall-detail-lst > li:not(.app-info-ban):not(.dcapp-pg-sep)').forEach(function (li) {
      var a = li.querySelector('a.lt, a[href]');
      var k = a && postKeyOf(a.getAttribute('href'));
      li.classList.toggle('dcapp-read', !!(k && readSet.has(k)));
    });
    // PC 목록(표)
    document.querySelectorAll('table.gall_list tbody tr.ub-content').forEach(function (tr) {
      var a = tr.querySelector('td.gall_tit a');
      var k = a && postKeyOf(a.getAttribute('href'));
      tr.classList.toggle('dcapp-read', !!(k && readSet.has(k)));
    });
  }
  /// 글 목록 정보 줄 칸 나누기 (자리는 CSS order로만 옮김 — 칸 순서는 그대로라 차단·메모 판정에 영향 없음)
  /// 글 화면 작성자 닉네임: 디시가 긴 닉네임을 '가나다..'로 줄여 보냄 → 페이지의 숨은 칸(real_name)에 있는 원래 닉네임으로 되돌려 표시
  function expandArticleNick() {
    var rn = document.getElementById('real_name');
    var full = rn ? (rn.value || '').trim() : '';
    if (!full) return;
    var nk = document.querySelector('.gallview-tit-box .ginfo2 .ginfo-area .nick, .ginfo2 .ginfo-area .nick');
    if (nk) {
      var tw = document.createTreeWalker(nk, NodeFilter.SHOW_TEXT, null), n;
      while ((n = tw.nextNode())) {
        var m = n.nodeValue.match(/^(\s*)(.*?)\.\.(\s*)$/);
        if (!m) continue;
        var pre = m[2].trim();
        if (pre && full.length > pre.length && full.indexOf(pre) === 0) n.nodeValue = m[1] + full + m[3];
      }
    }
    var bn = document.getElementById('blockNick');          // 디시 '차단 닉네임'에 쓰이는 값도 원래 이름으로
    var cur = bn ? (bn.getAttribute('data-set') || '') : '';
    if (bn && /\.\.$/.test(cur) && full.indexOf(cur.replace(/\.+$/, '')) === 0) bn.setAttribute('data-set', full);
  }
  /// 글 아래 수정·삭제·목록보기·글쓰기 버튼이 든 '전체 폭 줄'을 찾아 표시 → 세로 줄(시계 자리) 밖으로 비움
  /// (줄의 클래스가 글마다 달라서 이름이 아니라 버튼 글자로 찾음)
  function markViewButtons() {
    var area = document.querySelector('.gall-thum-btm');
    if (!area) return;
    Array.prototype.forEach.call(area.querySelectorAll('button, a'), function (b) {
      if (!/^(수정|삭제|목록보기|글\s?목록|글쓰기)$/.test(txt(b))) return;
      // 댓글 칸도 이 영역 안에 있음: 댓글 ⋯ 메뉴의 '수정·삭제'를 버튼 줄로 보면 그 댓글에 컨트롤바 여백이 한 번 더 붙음
      if (b.closest('#comment_box, .all-comment, .img-comment, li.comment, li.comment-add, .dcm-more-wrap')) return;
      var br = b.getBoundingClientRect();
      if (!br.width) return;
      var row = b.parentElement;
      while (row && row !== area && row.getBoundingClientRect().width < innerWidth - 2) row = row.parentElement;
      if (!row || row === area || row.classList.contains('dcapp-btnrow')) return;
      if (row.getBoundingClientRect().height <= 140 && !row.querySelector('.thum-txt, .thum-txtin')) row.classList.add('dcapp-btnrow');
    });
  }
  /// 글 목록의 닉네임: 디시가 긴 닉네임을 '가나다..'로 줄여 보냄 → 같은 행의 숨은 정보(blockInfo)에 있는 원래 닉네임으로 되돌려 표시
  function expandListNicks() {
    document.querySelectorAll('ul.gall-detail-lst > li:not(.app-info-ban):not(.dcapp-pg-sep)').forEach(function (li) {
      var bi = li.querySelector('.blockInfo');
      var full = bi ? (bi.getAttribute('data-name') || '').trim() : '';
      if (!full) return;
      var g = li.querySelector('ul.ginfo');
      if (!g) return;
      var nk = g.querySelector('li.list-nick');
      if (!nk) {
        var lis = Array.prototype.filter.call(g.children, function (c) { return c.tagName === 'LI'; });
        nk = lis.length >= 5 ? lis[1] : lis[0];
      }
      if (!nk) return;
      var tw = document.createTreeWalker(nk, NodeFilter.SHOW_TEXT, null), n;
      while ((n = tw.nextNode())) {
        var m = n.nodeValue.match(/^(\s*)(.*?)\.\.(\([^)]*\))?\s*$/);
        if (!m) continue;
        var pre = m[2].trim();
        if (pre && full.length > pre.length && full.indexOf(pre) === 0) n.nodeValue = m[1] + full + (m[3] || '');
      }
    });
  }
  function listRowLayout() {
    document.querySelectorAll('ul.gall-detail-lst > li ul.ginfo').forEach(function (g) {
      if (g.getAttribute('data-dcapp-layout') === '1') return;
      var lis = Array.prototype.filter.call(g.children, function (c) { return c.tagName === 'LI'; });
      if (lis.length < 4) return;
      var hasHead = lis.length >= 5;
      var time = lis[hasHead ? 2 : 1];
      if (time && /^\s*[\d.:\-\/]+\s*$/.test(txt(time))) time.classList.add('dcapp-time');
      if (hasHead) {
        var head = lis[0];
        head.classList.add('dcapp-head');
        if (/^\s*일반\s*$/.test(txt(head))) head.classList.add('dcapp-head-default');   // 기본 말머리는 숨김
        else if (time) time.classList.add('dcapp-after-head');
      }
      g.setAttribute('data-dcapp-layout', '1');
    });
  }
  // ---------- 게시물 필터 (앱 상단바 깔때기): 읽음 여부·추천·댓글·조회 수 ----------
  var listFilter = null;
  function numIn(li, label) {
    var n = -1;
    var pc = li.querySelector(label === '추천' ? 'td.gall_recommend' : (label === '조회' ? 'td.gall_count' : null) || 'td.dcapp-none');
    if (pc) return parseInt((pc.textContent || '').replace(/[^0-9]/g, '') || '0', 10);
    li.querySelectorAll('ul.ginfo > li').forEach(function (x) {
      var m = txt(x).match(new RegExp(label + '\\s*([\\d,]+)'));
      if (m) n = parseInt(m[1].replace(/,/g, ''), 10);
    });
    return n;
  }
  /// 행의 말머리 이름 (메타 줄 맨 앞 칸, 없으면 빈 문자열)
  function headNameOf(li) {
    var h = li.querySelector('ul.ginfo > li.dcapp-head, td.gall_subject');
    return h ? txt(h) : (li.getAttribute('data-head') || '');
  }
  function applyListFilter() {
    document.querySelectorAll('ul.gall-detail-lst > li:not(.app-info-ban):not(.dcapp-pg-sep)').forEach(function (li) {
      var hide = false;
      if (listFilter && li.querySelector('ul.ginfo, td.gall_count')) {
        var f = listFilter;
        var a = li.querySelector('a.lt, a[href]');
        var k = a && postKeyOf(a.getAttribute('href'));
        var isRead = !!(k && readSet && readSet.has(k));
        if (f.read === 'read' && !isRead) hide = true;
        if (f.read === 'unread' && isRead) hide = true;
        if (f.rec >= 0 && numIn(li, '추천') < f.rec) hide = true;
        if (f.view >= 0 && numIn(li, '조회') < f.view) hide = true;
        if (f.cmt >= 0) {
          var ct = li.querySelector('.ct, .reply_num');
          var c = ct ? parseInt((ct.textContent || '').replace(/[^0-9]/g, '') || '0', 10) : 0;
          if (c < f.cmt) hide = true;
        }
        if (f.heads && f.heads.length && f.heads.indexOf(headNameOf(li)) < 0) hide = true;   // 고른 말머리만
      }
      li.classList.toggle('dcapp-filtered', hide);
    });
    var fbtn = document.getElementById('dcapp-filterbtn');
    if (fbtn) fbtn.classList.toggle('dcapp-on', !!listFilter);
  }

  /// 글목록을 '더보기'나 당기기로 이어 붙이면 디시는 페이지마다 <ul id="listthumN">을 새로 만든다(N = 그 페이지 번호).
  /// 각 목록 맨 앞에 "N페이지" 구분선(li.dcapp-pg-sep)을 한 번만 넣는다. 첫 목록(id 없음)은 처음 열린 주소의 page 값을 쓴다.
  /// 주소는 더보기 뒤 pushState로 바뀌므로 첫 페이지 번호는 처음 한 번만 읽는다.
  var pgBase = null;
  function pageSeparators() {
    if (!document.getElementById('pagination_div')) return;
    if (pgBase === null) pgBase = parseInt(new URL(location.href).searchParams.get('page'), 10) || 1;
    document.querySelectorAll('ul.gall-detail-lst:not(#view_next):not(.sch-comment):not(.thum)').forEach(function (ul) {
      if (ul.querySelector(':scope > li.dcapp-pg-sep')) return;
      if (!ul.querySelector(':scope > li:not(.dcapp-pg-sep):not(.app-info-ban)')) return;   // 행이 아직 안 채워졌으면 다음 변화 때
      var m = /^listthum(\d+)$/.exec(ul.id || '');
      var pg = m ? parseInt(m[1], 10) : pgBase;
      var sep = document.createElement('li');
      sep.className = 'dcapp-pg-sep';
      sep.setAttribute('data-page', String(pg));
      var label = document.createElement('span');
      label.textContent = pg + '페이지';
      sep.appendChild(label);
      ul.insertBefore(sep, ul.firstChild);
    });
  }
  // ---------- 글 목록 맨 아래에서 위로 더 당기면 → 디시 '더보기'(v) 눌러 다음 글 이어 붙이기 ----------
  /// 말머리 목록 아래에 지나온 페이지 표시줄(#dcapp-pgwrap > #dcapp-pgbar)을 둠. 목록을 내리다 페이지 구분선을 지나면 그 페이지 번호를 위에 띄우고,
  /// 구분선이 다시 보이면 숨김. 표시줄은 absolute라 보이고 숨겨도 목록이 밀리지 않음
  var pgTick = false;
  function pageStickyBar() {
    var lst = document.querySelector('ul.gall-detail-lst:not(#view_next):not(.sch-comment):not(.thum)');
    var wrap = document.getElementById('dcapp-pgwrap');
    if (!lst || !document.getElementById('pagination_div')) {
      if (wrap) wrap.parentNode.removeChild(wrap);
      return;
    }
    if (!wrap) {
      wrap = document.createElement('div');
      wrap.id = 'dcapp-pgwrap';
      var pb = document.createElement('div');
      pb.id = 'dcapp-pgbar';
      wrap.appendChild(pb);
    }
    if (wrap.nextElementSibling !== lst) lst.parentNode.insertBefore(wrap, lst);
    var head = document.getElementById('dcapp-headbar');
    var t = (head ? head.offsetHeight : 0) + 'px';
    if (wrap.style.top !== t) wrap.style.top = t;
    pageStickyUpdate();
  }
  function pageStickyUpdate() {
    var pb = document.getElementById('dcapp-pgbar');
    if (!pb) return;
    var head = document.getElementById('dcapp-headbar');
    var line = head ? head.offsetHeight : 0;
    var seps = document.querySelectorAll('ul.gall-detail-lst:not(#view_next):not(.sch-comment):not(.thum) > li.dcapp-pg-sep');
    var pick = null;
    for (var i = 0; i < seps.length; i++) {
      if (seps[i].getBoundingClientRect().bottom <= line) pick = seps[i]; else break;
    }
    if (!pick) { pb.classList.remove('dcapp-on'); return; }
    var label = (pick.textContent || '').trim();
    if (pb.textContent !== label) pb.textContent = label;
    pb.classList.add('dcapp-on');
  }
  document.addEventListener('scroll', function () {
    if (pgTick) return;
    pgTick = true;
    requestAnimationFrame(function () { pgTick = false; try { pageStickyUpdate(); } catch (e) {} });
  }, { capture: true, passive: true });

  /// 글목록 자동 이어 불러오기: 맨 아래에서 350px 남은 지점에 닿으면 당기기·손 떼기 없이 다음 페이지를 불러옴.
  /// DC의 list_more는 요청이 실패하거나 멈춰도 스피너를 지우지 않으므로(오류 처리 없음) 앱이 요청을 감시함:
  /// 12초 넘게 끝나지 않으면 요청을 끊고 '더보기'로 되돌림, 스피너만 남은 채 요청이 없으면 4초 뒤 되돌림.
  /// 되돌린 뒤 연속 3번 실패하면 자동 부르기를 멈춤 (더보기 버튼은 그대로 사용 가능). list_more가 알림을 띄우면 그때도 멈춤.
  var autoMoreState = { calling: false, stopped: false };
  (function autoMore() {
    var NEAR = 420, COOL = 2000, STALL = 7000, SPIN_MAX = 4000, MAX_FAILS = 3;
    var lastFire = 0, lastFireCount = -1, tick = false;
    var listReq = null, listReqAt = 0, listReqFailed = false, spinSince = 0, fails = 0, okCount = -1;
    var prefilterHooked = false;
    var ORIG = '<span class="sp-arrow arrow-down-lg">더보기</span>';
    function ensurePrefilter() {
      if (prefilterHooked || !(window.jQuery && window.jQuery.ajaxPrefilter)) return;
      prefilterHooked = true;
      window.jQuery.ajaxPrefilter(function (options, original, jqXHR) {
        if (options && String(options.url || '').indexOf('/ajax/response-list') >= 0) {
          listReq = jqXHR;
          listReqAt = Date.now();
          listReqFailed = false;
          jqXHR.fail(function () { if (listReq === jqXHR) listReqFailed = true; });
          jqXHR.always(function () { if (listReq === jqXHR) listReq = null; });
        }
      });
    }
    ensurePrefilter();
    function moreBtn() {
      var b = document.getElementById('listMore');
      return b && b.offsetParent !== null && document.querySelector('ul.gall-detail-lst') ? b : null;
    }
    function spinning(b) { return !!(b && b.querySelector('.dc-spinner')); }
    function listCount() { return document.querySelectorAll('ul.gall-detail-lst > li').length; }
    function fire(b) {
      ensurePrefilter();
      lastFire = Date.now();
      lastFireCount = listCount();
      listReqFailed = false;
      autoMoreState.calling = true;
      try { if (typeof window.list_more === 'function') window.list_more(); else b.click(); }
      finally { autoMoreState.calling = false; }
    }
    function check() {
      tick = false;
      ensurePrefilter();
      if (autoMoreState.stopped) return;
      var b = moreBtn();
      if (!b || spinning(b)) return;
      var se = document.scrollingElement || document.documentElement;
      if (window.scrollY + window.innerHeight < se.scrollHeight - NEAR) return;
      var now = Date.now();
      if (listCount() <= lastFireCount && now - lastFire < COOL) return;
      fire(b);
    }
    function watch() {
      ensurePrefilter();
      var b = moreBtn();
      if (!b) { spinSince = 0; return; }
      if (!spinning(b)) {
        spinSince = 0;
        var n = listCount();
        if (okCount >= 0 && n > okCount) fails = 0;   // 목록이 늘었으면 성공
        okCount = n;
        return;
      }
      var now = Date.now();
      if (!spinSince) spinSince = now;
      var stalled = false;
      if (listReq && now - listReqAt > STALL) {
        try { listReq.abort(); } catch (e) {}
        listReq = null;
        stalled = true;
      }
      if (stalled || listReqFailed || (!listReq && now - spinSince > SPIN_MAX)) {
        listReqFailed = false;
        b.innerHTML = ORIG;   // 스피너를 걷어 '더보기'로 되돌림
        spinSince = 0;
        fails += 1;
        if (fails >= MAX_FAILS) autoMoreState.stopped = true;
        // 실패(대개 429)가 거듭될수록 점점 길게 쉬었다가 다시 부름 (3.2초 → 6.2초 → 12초). 바로 다시 부르면 제한만 길어짐
        lastFire = now - COOL + Math.min(12000, 1200 + 2000 * Math.pow(2, fails - 1));
        lastFireCount = -1;
      }
    }
    // 사용자가 직접 더보기 버튼을 누르면 실패 카운트 초기화
    document.addEventListener('click', function (e) {
      var t = e.target && e.target.closest ? e.target.closest('#listMore') : null;
      if (t) { fails = 0; autoMoreState.stopped = false; listReqFailed = false; }
    }, true);
    document.addEventListener('scroll', function () {
      if (tick) return;
      tick = true;
      requestAnimationFrame(check);
    }, { capture: true, passive: true });
    setInterval(function () { watch(); check(); }, 1000);
  })();

  // ---------- 계속 검색: 결과가 있는 구간이 나올 때까지 '다음 검색'을 차례로 확인 ----------
  var hunt = null, huntResume = null, huntNote = '';
  var HUNT_MAX = 10, HUNT_GAP = 1000;   // 한 번에 확인하는 구간 수, 구간 사이 간격(ms)
  /// 다음 구간 주소. 검색 조건(개념글·말머리 등)이 빠져 있으면 지금 주소의 값을 붙임
  function huntURL(href) {
    var u = new URL(href, location.href), here = new URL(location.href);
    ['id', 's_type', 's_keyword', 'exception_mode', 'search_head', 'headid'].forEach(function (k) {
      if (here.searchParams.has(k)) u.searchParams.set(k, here.searchParams.get(k));
    });
    return u.toString();
  }
  /// 받은 PC 검색 화면: 글 수와 다음 구간 링크. 목록 화면이 아니면(보안 확인 등) null
  function readSearchDoc(doc) {
    var boxes = Array.prototype.slice.call(doc.querySelectorAll('.bottom_paging_box'));
    if (!doc.querySelector('table.gall_list') || !boxes.length) return null;
    var rows = Array.prototype.filter.call(doc.querySelectorAll('table.gall_list tbody tr.ub-content'), function (tr) {
      var n = tr.querySelector('td.gall_num');
      if (new URLSearchParams(location.search).get('exception_mode') === 'recommend' &&
          /^(icon_txt|icon_pic|icon_movie)$/.test(tr.getAttribute('data-type'))) return false;
      return !!n && /^\d+$/.test((n.textContent || '').trim()) && !(tr.closest && tr.closest('#kakao_search'));
    });
    var next = null;
    boxes.forEach(function (b) {
      if (next || (b.closest && b.closest('#kakao_search')) || b.querySelector('a[href^="javascript:"]')) return;
      next = b.querySelector('a.search_next');
    });
    return { count: rows.length, next: next && next.getAttribute('href') };
  }
  function paintHunt() {
    var box = document.getElementById('dcapp-pager');
    if (!box) return;
    var key = box.querySelector('a.dcapp-pg-keep');
    if (key) key.classList.toggle('off', !!hunt);
    var row = box.querySelector('.dcapp-pg-huntrow');
    if (!hunt && !huntNote) { if (row) row.parentNode.removeChild(row); return; }
    if (!row) { row = document.createElement('div'); row.className = 'dcapp-pg-row dcapp-pg-huntrow'; box.appendChild(row); }
    row.textContent = '';
    var msg = document.createElement('span');
    msg.textContent = hunt ? hunt.n + '구간 확인 중…' : huntNote;
    row.appendChild(msg);
    if (hunt) {
      var stop = document.createElement('a');
      stop.textContent = '중단'; stop.href = 'javascript:void(0)';
      stop.addEventListener('click', function (e) { e.preventDefault(); stopHunt('중단했어요. 계속 검색을 누르면 이어서 찾아요.'); });
      row.appendChild(stop);
    }
  }
  function stopHunt(note) {
    if (!hunt) return;
    clearTimeout(hunt.timer);
    if (hunt.ctl) hunt.ctl.abort();
    hunt = null;
    huntNote = note;
    paintHunt();
  }
  function startHunt(first) {
    if (hunt) return;
    var me = hunt = { n: 1, ctl: null, timer: 0 };
    huntNote = '';
    (function step(url) {
      if (hunt !== me) return;
      huntResume = url;
      paintHunt();
      me.ctl = new AbortController();
      var limit = setTimeout(function () { me.ctl.abort(); }, 15000);
      fetch(url, { credentials: 'include', signal: me.ctl.signal }).then(function (r) {
        if (!r.ok) throw { status: r.status };
        return r.text();
      }).then(function (html) {
        clearTimeout(limit);
        if (hunt !== me) return;
        var got = readSearchDoc(new DOMParser().parseFromString(html, 'text/html'));
        if (!got) { stopHunt('검색 화면을 받지 못했어요. 보안 확인이 필요할 수 있으니 다음 검색을 눌러 확인해 주세요.'); return; }
        if (got.count) { stopHunt('결과를 찾았어요.'); location.href = url; return; }
        if (!got.next) { huntResume = null; stopHunt('마지막 구간까지 결과가 없어요.'); return; }
        var next = huntURL(got.next);
        huntResume = next;
        if (me.n >= HUNT_MAX) { stopHunt(HUNT_MAX + '구간까지 결과가 없어요. 계속 검색을 누르면 이어서 찾아요.'); return; }
        me.n += 1;
        me.timer = setTimeout(function () { step(next); }, HUNT_GAP);
      }).catch(function (e) {
        clearTimeout(limit);
        if (hunt !== me) return;
        stopHunt(e && e.status === 429 ? '접속이 잠시 제한됐어요(429). 잠시 뒤 다시 눌러 주세요.'
          : (e && e.status ? '디시 서버 오류(' + e.status + ')로 멈췄어요.' : '네트워크 오류로 멈췄어요.'));
      });
    })(first);
  }
  window.addEventListener('pagehide', function () { stopHunt(''); });

  /// 글 목록 페이지 이동: 디시 페이지 번호는 숨기고 앱이 큰 버튼으로 다시 그림
  /// « 처음 · ‹ 이전 · 지금 페이지 앞뒤 번호 · › 다음 · 이동(번호 입력). 검색 결과면 아래 줄에 이전/다음 검색·날짜 이동
  function buildPager() {
    var pg = document.getElementById('pagination_div');
    if (!pg || !document.querySelector('ul.gall-detail-lst')) return;
    var sig = location.href + '|' + pg.innerHTML.length;
    var bar = document.getElementById('dcapp-pager');
    if (bar && bar.getAttribute('data-sig') === sig) return;
    var links = Array.prototype.slice.call(pg.querySelectorAll('.paging-inner a'));
    var nums = links.map(function (a) { return parseInt(txt(a), 10); }).filter(function (n) { return n > 0; });
    var curEl = pg.querySelector('.paging-inner strong');
    var cur = parseInt(curEl ? txt(curEl) : '', 10);
    var base = new URL(links.length ? links[0].href : location.href);
    if (!(cur > 0)) cur = parseInt(new URL(location.href).searchParams.get('page'), 10) || 1;
    var prev = pg.querySelector('a.prev'), next = pg.querySelector('a.next');
    // 검색 구간(s_pos): 디시는 검색 결과를 1만 개 단위 구간으로 나누고 주소에 s_pos를 붙여 다님. 구간을 옮기는 링크(다음/이전 검색)는
    // s_pos 값이 지금 주소의 값과 다름. 주소에 s_pos가 이미 있는 구간 페이지에서도 이 기준으로 봐야 함
    var inSearch = /[?&](serval|s_keyword|s_pos)=/.test(location.search);
    function sPosOf(href) {
      try { var sp = new URL(href, location.href).searchParams; return sp.has('s_pos') ? sp.get('s_pos') : null; } catch (e) { return null; }
    }
    var curSPos = sPosOf(location.href) || '';
    function isSearchJump(a) {
      var p = a ? sPosOf(a.getAttribute('href') || '') : null;   // s_pos가 없는 링크는 구간 이동이 아님
      return p !== null && p !== curSPos;
    }
    // 뒤 페이지가 더 있나. 일반 목록: 디시 '다음'이 있으면 있음 (기존 그대로). 검색: 같은 구간에서 page가 지금보다 큰 '다음'일 때만 있음
    var hasMore = false;
    if (next && !isSearchJump(next)) {
      if (!inSearch) hasMore = true;
      else {
        var np = 0;
        try { np = parseInt(new URL(next.getAttribute('href') || '', location.href).searchParams.get('page'), 10); } catch (e) {}
        hasMore = np > cur;
      }
    }
    // 뒤가 더 있으면 끝을 모름(무한). 없으면 보이는 번호 중 가장 큰 번호가 끝 (검색 구간의 마지막 페이지)
    var last = hasMore ? Infinity : Math.max(cur, nums.length ? Math.max.apply(null, nums) : cur);
    function pageURL(n) { var u = new URL(base.toString()); u.searchParams.set('page', String(n)); u.hash = ''; return u.toString(); }
    function btn(label, href, cls, aria) {
      var a = document.createElement('a');
      a.textContent = label;
      if (href) a.href = href; else a.className = 'off';
      if (cls) a.className = (a.className ? a.className + ' ' : '') + cls;
      if (aria) a.setAttribute('aria-label', aria);
      return a;
    }
    var start = Math.max(1, cur - 2), end = start + 4;
    if (end > last) { end = last; start = Math.max(1, end - 4); }
    var row = document.createElement('div');
    row.className = 'dcapp-pg-row';
    row.appendChild(btn('«', cur > 1 ? pageURL(1) : null, 'dcapp-pg-arw', '처음'));
    row.appendChild(btn('‹', cur > 1 ? pageURL(cur - 1) : null, 'dcapp-pg-arw', '이전 페이지'));
    for (var n = start; n <= end; n++) row.appendChild(btn(String(n), n === cur ? null : pageURL(n), n === cur ? 'on' : null));
    row.querySelectorAll('a.off.on').forEach(function (a) { a.classList.remove('off'); });
    row.appendChild(btn('›', cur < last ? pageURL(cur + 1) : null, 'dcapp-pg-arw', '다음 페이지'));
    var go = btn('이동', 'javascript:void(0)', null, '페이지 번호로 이동');
    go.addEventListener('click', function (e) {
      e.preventDefault();
      var v = window.prompt('이동할 페이지 번호 (지금 ' + cur + '페이지)', '');
      var to = parseInt((v || '').replace(/[^0-9]/g, ''), 10);
      if (!(to > 0) || to === cur) return;
      if (!hasMore && to > last) { window.alert('이동할 페이지가 없습니다. 마지막 페이지는 ' + last + '페이지예요.'); return; }
      location.href = pageURL(to);
    });
    row.appendChild(go);
    var box = document.createElement('div');
    box.id = 'dcapp-pager';
    box.setAttribute('data-sig', sig);
    box.appendChild(row);
    // 검색 결과: 디시는 검색을 구간으로 나눠서 '이전/다음 검색'과 날짜 이동이 따로 있음
    var dateBtn = pg.querySelector('button.sch-move');
    // PC 검색 화면은 구간 이동 링크를 페이지 링크와 따로 둠
    var sPrev = pg.querySelector('a.search-prev') || (isSearchJump(prev) ? prev : null);
    var sNext = pg.querySelector('a.search-next') || (isSearchJump(next) ? next : null);
    if (sPrev || sNext || /[?&]s_pos=/.test(base.search)) {
      var sub = document.createElement('div');
      sub.className = 'dcapp-pg-row dcapp-pg-sub';
      if (sPrev) sub.appendChild(btn('이전 검색', sPrev.href));
      if (dateBtn) {
        var d = btn('날짜로 이동', 'javascript:void(0)');
        d.addEventListener('click', function (e) { e.preventDefault(); dateBtn.click(); });
        sub.appendChild(d);
      }
      if (sNext) sub.appendChild(btn('다음 검색', sNext.href));
      if (pg.querySelector('a.search-next')) {
        var keep = btn('계속 검색', 'javascript:void(0)', 'dcapp-pg-keep', '결과가 나올 때까지 다음 구간 검색');
        keep.addEventListener('click', function (e) { e.preventDefault(); startHunt(huntResume || huntURL(sNext.getAttribute('href'))); });
        sub.appendChild(keep);
      }
      if (sub.children.length) box.appendChild(sub);
    }
    if (bar) bar.parentNode.removeChild(bar);
    pg.classList.add('dcapp-hide');
    pg.parentNode.insertBefore(box, pg.nextSibling);
    paintHunt();
  }

  /// 글 목록: 페이지 번호 아래(개념글보기·글쓰기 버튼, 검색칸, 디시 바닥글)는 전부 숨김 — 앱 컨트롤바에 다 있음
  function hideBelowPaging() {
    var pg = document.getElementById('pagination_div');
    if (!pg || !document.querySelector('ul.gall-detail-lst')) return;
    var sec = pg.closest('section') || pg;
    for (var n = sec.nextElementSibling; n; n = n.nextElementSibling) {
      if (/^(SECTION|FOOTER)$/.test(n.tagName) || n.classList.contains('footer')) n.classList.add('dcapp-hide');
    }
    document.querySelectorAll('footer, .footer').forEach(function (f) { f.classList.add('dcapp-hide'); });
  }
  function setListFilter(f) { listFilter = f || null; applyListFilter(); return true; }
  function setReadPosts(keys) { readSet = new Set(keys || []); markReadRows(); return readSet.size; }
  // 글 화면의 글쓴이 (작성한 글 기록용)
  function articleIdentity() {
    var h = articleHead();
    if (!h) {
      var ph = document.querySelector('.gallview_head');      // PC 글 화면
      if (!ph) return null;
      var w = ph.querySelector('.gall_writer'), sub = ph.querySelector('.title_subject');
      return { nick: w ? (w.getAttribute('data-nick') || '') : '', id: w ? (w.getAttribute('data-uid') || '') : '',
               ip: w ? (w.getAttribute('data-ip') || '') : '', title: sub ? txt(sub) : '' };
    }
    var r = identity({ el: h, kind: 'article' });
    r.title = txt(h.querySelector('.tit') || h).replace(/^\s*\[[^\]]*\]\s*/, '').trim();
    return r;
  }
  // 디시 원래 글쓰기 화면에서 등록을 누르면 → 앱에 알림 (작성한 글 기록)
  (function hookWriteSubmit() {
    if (!/\/write/.test(location.pathname)) return;
    var tries = 0;
    var t = setInterval(function () {
      if (++tries > 40) { clearInterval(t); return; }
      if (typeof window.write_submit !== 'function' || window.write_submit.__dcapp) return;
      clearInterval(t);
      var orig = window.write_submit;
      var wrapped = function () {
        try {
          var s = document.getElementById('subject'), n = document.getElementById('name');
          post('websubmit', { title: s ? s.value : '', nick: n ? n.value : '' });
        } catch (e) {}
        return orig.apply(this, arguments);
      };
      wrapped.__dcapp = true;
      window.write_submit = wrapped;
    }, 250);
  })();

  // 글 등록 전 금지어 검사(/ajax/w_filter)가 막으면 → 금지어 단어를 앱에 넘김 (앱 글쓰기에서 그 위치를 선택하려고)
  // jQuery의 ajaxComplete는 디시가 띄우는 안내창(alert)을 확인한 뒤에 불리므로, 앱은 안내를 닫은 다음에 위치를 잡음
  (function hookBannedWord() {
    if (!/\/write/.test(location.pathname)) return;
    var tries = 0;
    var t = setInterval(function () {
      if (++tries > 40) { clearInterval(t); return; }
      if (!window.jQuery) return;
      clearInterval(t);
      window.jQuery(document).ajaxComplete(function (e, xhr, opts) {
        if (!opts || !/\/ajax\/w_filter/.test(opts.url || '')) return;
        var j = null;
        try { j = JSON.parse(xhr.responseText); } catch (err) { return; }
        if (!j || j.result !== false || !j.word) return;
        post('banword', { word: String(j.word), cause: String(j.cause || '') });
      });
    }, 250);
  })();

  function articleHead() { return document.querySelector('.gallview-tit-box, [class^="gallview-tit-box"]'); }
  function articleBody() { return document.querySelector('.thum-txtin'); }

  // ---------- 스포일러 글 ----------
  // 디시는 스포일러 글(스포일러 말머리, 또는 제목에 '스포)')의 본문 맨 위에 경고 칸(#spoiler: '스포일러 주의' 사진)을 넣음.
  // 그 칸을 누르면 공식 앱처럼 칸을 치우고, 누르기 전까지는 그 아래 본문을 흐리게 함.
  // 경고 칸은 본문 칸(.thum-txtin) 안에 있어야 디시 다크모드(본문 칸 통째로 색 반전)에서도 제대로 보임 → 그대로 두고, 그 뒤의 본문만 흐림 칸 하나로 감쌈
  // (디시 설정에서 '본문에서 경고'를 끄면 경고 칸이 아예 없음 → 흐리게 하지도 않음. '노스포)'처럼 디시가 스포일러로 안 보는 글도 마찬가지)
  function spoilerBox() {
    var s = document.getElementById('spoiler'), body = articleBody();
    return s && body && body.contains(s) ? s : null;
  }
  function spoilerKey() { return 'dcapp-spo:' + location.pathname; }
  function pageNavType() {
    try { var n = performance.getEntriesByType('navigation')[0]; if (n && n.type) return n.type; } catch (e) {}
    try { var t = performance.navigation.type; return t === 2 ? 'back_forward' : (t === 1 ? 'reload' : 'navigate'); } catch (e2) {}
    return 'navigate';
  }
  function moveNode(parent, node, before) {
    // moveBefore가 있으면 옮겨도 동영상·iframe이 다시 로드되지 않음 (없는 버전은 insertBefore)
    try { if (parent.moveBefore) { parent.moveBefore(node, before); return; } } catch (e) {}
    parent.insertBefore(node, before);
  }
  function spoilerUnblur() {
    var body = articleBody(), w = body ? body.querySelector('.dcapp-spo-blur') : null;
    if (!w || !w.parentNode) return;
    while (w.firstChild) moveNode(w.parentNode, w.firstChild, w);   // 감쌌던 본문을 원래 자리로
    w.parentNode.removeChild(w);
  }
  function revealSpoiler() {
    var s = spoilerBox();
    if (s) s.style.display = 'none';
    try { sessionStorage.setItem(spoilerKey(), '1'); } catch (e) {}
    spoilerUnblur();
  }
  var spoilerChecked = false;
  function spoilerGuard() {
    var s = spoilerBox();
    if (!s || getComputedStyle(s).display === 'none') { spoilerUnblur(); return; }   // 경고 칸이 없거나 닫힘
    // 푼 글로 '뒤로'·새로고침으로 돌아온 경우는 푼 채로 (글을 새로 열면 다시 경고부터)
    var seen = false;
    try {
      if (!spoilerChecked) {
        spoilerChecked = true;
        if (pageNavType() === 'navigate') sessionStorage.removeItem(spoilerKey());
      }
      seen = sessionStorage.getItem(spoilerKey()) === '1';
    } catch (e) {}
    if (seen) { revealSpoiler(); return; }
    if (!s.__dcappSpo) {
      s.__dcappSpo = true;
      s.addEventListener('click', function () {});   // iOS는 '누를 수 있는 요소'가 아니면 click을 안 보냄 → 칸 어디를 눌러도 click이 오게 (처리는 아래 문서 click에서)
    }
    var body = articleBody(), top = s;
    while (top.parentNode && top.parentNode !== body) top = top.parentNode;
    var w = body.querySelector('.dcapp-spo-blur');
    if (!w) {
      if (!top.nextSibling) return;
      w = document.createElement('div');
      w.className = 'dcapp-spo-blur';
      w.addEventListener('click', function () {});   // iOS에서 블러 영역 어디를 탭해도 click 이벤트가 발생하도록
      body.insertBefore(w, top.nextSibling);
    }
    while (w.nextSibling) moveNode(w, w.nextSibling, null);   // 경고 칸 뒤의 본문(나중에 붙은 것 포함)을 흐림 칸 안으로
  }

  function findUnits() {
    var list = [];
    var seen = new Set();
    function add(el, kind) {
      if (seen.has(el)) return;
      seen.add(el);
      list.push({ el: el, kind: kind });
      if (el.getAttribute('data-dcapp-unit') !== kind) el.setAttribute('data-dcapp-unit', kind);
    }
    document.querySelectorAll('ul.gall-detail-lst > li:not(.app-info-ban):not(.dcapp-pg-sep)').forEach(function (li) {
      if (/(^|\s)ad/.test(clsOf(li))) return;
      if (!li.querySelector('a')) return;
      add(li, 'post');
    });
    document.querySelectorAll('ul[class*="comment"] > li:not(.app-info-ban), ol[class*="comment"] > li:not(.app-info-ban)').forEach(function (li) {
      if (li.closest('ul.gall-detail-lst')) return;
      if (!txt(li)) return;
      add(li, 'comment');
    });
    var head = articleHead();
    if (head) add(head, 'article');
    return list;
  }

  // ---------- 작성자 정보 ----------
  /// PC 디시의 작성자 칸 (data-nick · data-uid · data-ip). 모바일이면 null
  function pcWriter(el) {
    var w = el.querySelector('.gall_writer[data-nick]');
    return w || null;
  }
  function nickElement(u) {
    var el = u.el;
    var pw = pcWriter(el);
    if (pw) return pw.querySelector('.nickname') || pw;
    var byClass = el.querySelector('[class*="nick"]');
    if (u.kind === 'post') {
      var g = el.querySelector('.ginfo');
      // li만 셈 (닉네임 뒤에 붙인 메모 span 때문에 칸 수가 달라지지 않게)
      var lis = g ? Array.prototype.filter.call(g.children, function (c) { return c.tagName === 'LI'; }) : [];
      if (lis.length) return lis.length >= 5 ? lis[1] : lis[0];
      return byClass;
    }
    if (u.kind === 'comment') return byClass || el.firstElementChild;
    if (u.kind === 'article') {
      if (byClass) return byClass;
      var info = el.children[1];
      return info && info.firstElementChild && (info.firstElementChild.firstElementChild || info.firstElementChild);
    }
    return byClass;
  }

  function identity(u) {
    var r = { nick: '', id: '', ip: '' };
    var el = u.el;
    var pw = pcWriter(el);
    if (pw) return { nick: (pw.getAttribute('data-nick') || '').slice(0, 40), id: pw.getAttribute('data-uid') || '', ip: pw.getAttribute('data-ip') || '' };
    var nickEl = nickElement(u);
    if (nickEl) {
      var raw = txt(nickEl);
      var m = raw.match(IP_RE);
      if (m) r.ip = m[1];
      r.nick = raw.replace(IP_RE, '').trim().slice(0, 40);
      // 목록은 긴 닉네임을 '가나다..'로 줄여 보냄 → 같은 행의 숨은 정보(blockInfo)에 있는 원래 닉네임으로 (작성글 검색·메모가 줄인 이름으로 안 되게)
      if (/\.\.$/.test(r.nick)) {
        var bi0 = el.querySelector('.blockInfo'), dn0 = bi0 ? (bi0.getAttribute('data-name') || '').trim() : '';
        if (!dn0 && u.kind === 'article') { var rn0 = document.getElementById('real_name'); dn0 = rn0 ? (rn0.value || '').trim() : ''; }   // 글 화면: 작성자 닉네임도 줄어 있음 → 숨은 칸에 원래 이름
        if (dn0 && dn0.indexOf(r.nick.replace(/\.+$/, '')) === 0) r.nick = dn0.slice(0, 40);
      }
      if (!r.ip && nickEl.parentElement && nickEl.parentElement !== el.parentElement) {
        var m2 = txt(nickEl.parentElement).match(IP_RE);
        if (m2) r.ip = m2[1];
      }
    }
    var di = el.querySelector('[data-info]');
    if (di) {
      var v = (di.getAttribute('data-info') || '').trim();
      if (/^\d{1,3}\.\d{1,3}$/.test(v)) { if (!r.ip) r.ip = v; } else if (v) r.id = v;
    }
    if (!r.id) {
      var a = el.querySelector('a[href*="gallog"]');
      if (a) {
        var p = (a.getAttribute('href') || '').split(/[?#]/)[0].replace(/\/+$/, '').split('/');
        r.id = p[p.length - 1] || '';
      }
    }
    return r;
  }


  // ---------- 디시콘 ----------
  function mediaSrc(m) {
    var s = m.getAttribute('data-original') || m.getAttribute('data-src') || m.getAttribute('src') || '';
    if (!s && m.tagName === 'VIDEO') {
      var so = m.querySelector('source');
      if (so) s = so.getAttribute('src') || '';
    }
    return s;
  }
  function imgURL(x) {
    // 눌러서 불러온 사진은 src가 data 주소라서, 원래 디시 주소(data-dcapp-deferred-src)를 씀
    var s = x.getAttribute('data-dcapp-deferred-src') || x.getAttribute('data-original') || x.getAttribute('data-src') || x.currentSrc || x.src || '';
    if (!s || /^data:/.test(s)) return '';
    try { return new URL(s, location.href).href; } catch (e) { return ''; }
  }
  /// 글 속 사진·움짤의 원본 주소 (움짤은 자리표시 이미지 대신 data-gif / video의 ori-data)
  function galleryMediaURL(x) {
    var s = '';
    if (x.tagName === 'VIDEO') {
      var srcEl = x.querySelector ? x.querySelector('source[src]') : null;
      s = x.getAttribute('data-dcapp-deferred-src') || x.getAttribute('data-src') || x.getAttribute('ori-data') || x.getAttribute('data-gif') || (srcEl && srcEl.getAttribute('src')) || x.currentSrc || x.src || '';
    }
    else if (x.classList && x.classList.contains('gif-mp4')) s = x.getAttribute('data-gif') || '';
    if (s) { try { return new URL(s, location.href).href; } catch (e) { return ''; } }
    return imgURL(x);
  }
  function dcconKey(m) {
    if (!m || !m.tagName || !/^(IMG|VIDEO)$/.test(m.tagName)) return null;
    // 모바일 움짤의 로딩 그림도 dccon_loading_nobg200.png를 쓴다. 파일 번호가 있는 본문 움짤은 사진으로 센다.
    if (m.matches('img.gif-mp4[data-gif][data-fileno]') && /dccon_loading_nobg200\.png/.test(m.getAttribute('data-original') || '')) return null;
    var s = mediaSrc(m);
    if (!/dccon/i.test(s) && !/dccon/i.test(clsOf(m))) return null;
    var q = s.match(/[?&]no=([^&#]+)/);
    return q ? q[1] : (s.split('#')[0] || null);
  }
  // 차단 목록에 있는 디시콘인지: 앱 키(dcconKey)에 더해, 움직이는 디시콘(video)은 ori-data의 그림 번호로도 확인
  // (video의 앱 키는 영상(mp4) 번호라서, 그림 번호로 된 패키지 목록에는 없음)
  function dcconBlockedIn(m, dset) {
    var k = dcconKey(m);
    if (!k) return false;
    if (dset.has(k)) return true;
    if (m.tagName !== 'VIDEO') return false;
    var o = dcconNoOf(m.getAttribute('ori-data'));
    return !!o && dset.has(o);
  }

  // ---------- 본문 사진 차단 (그 사진만 가림) ----------
  // 키: 사진 주소의 no= 값(소문자), 없으면 호스트+경로+쿼리(소문자). 앱은 키를 직접 만들지 않고 페이지가 준 키만 씀
  function imgBlockKey(src) {
    if (!src) return '';
    var no = src.match(/[?&]no=([^&#]+)/i);
    if (no) return 'n:' + no[1].toLowerCase();
    try {
      var u = new URL(src, location.href);
      return ('p:' + u.host + u.pathname + u.search).toLowerCase();
    } catch (e) { return ''; }
  }
  /// 본문 사진·움짤로서 차단 대상이 될 수 있는지 (디시콘, 스포일러 경고 칸 안은 제외). 로딩 중인지·크기는 따지지 않음
  function imgBlockable(m) {
    if (!m || !m.tagName) return false;
    var body = articleBody();
    if (!body || !body.contains(m) || m.closest('#spoiler, button.btn_img_block, [data-dcapp-mgr-closed]')) return false;
    if (m.tagName === 'VIDEO') return !dcconKey(m) && !!galleryMediaURL(m);
    return m.tagName === 'IMG' && !dcconKey(m);
  }
  /// 차단할 수 있는 본문 사진·움짤 (디시콘, 스포일러 경고 칸 안, 40px 이하 작은 사진은 제외)
  function imgEligible(m) {
    if (!imgBlockable(m)) return false;
    if (m.tagName === 'VIDEO') return true;
    if (!m.complete) return false;      // 아직 안 받은 사진은 크기를 모름 → 받으면(load) 다시 판단
    return (m.naturalWidth || m.width || 0) > 40;
  }
  /// 터치·클릭한 곳의 사진·움짤 (가린 칸 위를 눌렀으면 그 안의 사진)
  function mediaAt(target) {
    if (!target || !target.closest) return null;
    var m = target.closest('img, video');
    if (m) return m;
    var blk = target.closest('.dcapp-imgblk');
    return blk ? blk.querySelector('img, video') : null;
  }
  // ---------- 매니저 차단 이미지 ----------
  // 모바일은 원본을 별도 img로 주지 않고 안내 링크에 담는다. blcok은 실제 디시 클래스 철자.
  function prepareManagerImages() {
    var body = articleBody();
    if (!body) return;
    body.querySelectorAll('a.btn-img-blcok[data-banned="1"][data-original][data-fileno]').forEach(function (a) {
      if (a.closest('.img-comment, .img_comment, #comment_box, form') ||
          !a.querySelector(':scope > img[src$="/block_img.png"]')) return;
      var url;
      try { url = new URL(a.getAttribute('data-original'), location.href); } catch (e) { return; }
      if (url.protocol !== 'https:' || !/^dcimg\d*\.dcinside\.(co\.kr|com)$/.test(url.hostname) ||
          url.pathname !== '/viewimage.php' || !url.searchParams.get('no')) return;
      var btn = document.createElement('button'), wrap = document.createElement('span'), img = document.createElement('img');
      btn.type = 'button'; btn.className = 'btn_img_block';
      btn.setAttribute('aria-label', '매니저가 차단한 이미지 보기');
      wrap.setAttribute('data-dcapp-mgr-closed', '1');
      img.setAttribute('data-block', 'Y');
      img.setAttribute('data-original', url.href);
      ['alt', 'data-fileno', 'data-phash', 'data-nummark', 'zoom-number', 'data-comment'].forEach(function (k) {
        if (a.hasAttribute(k)) img.setAttribute(k, a.getAttribute(k));
      });
      wrap.appendChild(img);
      a.replaceWith(btn, wrap);
    });
  }
  // PC 글은 안내 그림 버튼(.btn_img_block) 바로 뒤에 원본(img·video[data-block])을 숨겨서 같이 줌. 디시 화면에서는 버튼을 눌러야 보임
  function openManagerImage(btn) {
    var next = btn.nextElementSibling;
    var selector = 'img[data-block="Y"], video[data-block="Y"]';
    var m = next && (next.matches(selector) ? next : next.querySelector(selector));
    if (!m || m.closest('button.btn_img_block, .img-comment, .img_comment') ||
        m.closest('.thum-txtin button.btn_img_block + *') !== next) return false;
    for (var p = m.parentElement; p && p !== btn.parentElement; p = p.parentElement) {
      p.removeAttribute('data-dcapp-mgr-closed');
      p.style.display = '';
    }
    m.style.position = ''; m.style.visibility = ''; m.style.display = '';
    m.setAttribute('data-dcapp-open', '1');
    btn.setAttribute('data-dcapp-opened', '1');
    if (cfg.deferImages) deferPostImages();
    var real = m.getAttribute('data-original');
    if (real && (!m.getAttribute('src') || /gallview_loading/.test(m.getAttribute('src')))) m.setAttribute('src', real);
    if (m.tagName === 'VIDEO' && !m.classList.contains('dcapp-defer-img')) m.play().catch(function () {});
    applyImageBlocks(cfg.enabled !== false);
    return true;
  }
  /// 안내 버튼 바로 뒤의 원본 또는 원본을 감싼 칸만 넘겨 보기에서 제외
  function imgHidden(m) {
    if (m && m.closest('[data-dcapp-mgr-closed]')) return true;
    if (m && m.getAttribute('data-block') === 'Y' && !m.hasAttribute('data-dcapp-open') &&
        m.closest('.thum-txtin button.btn_img_block + *')) return true;
    var w = m && m.closest ? m.closest('.dcapp-imgblk') : null;
    return !!w && w.getAttribute('data-dcapp-blocked') === '1' && w.getAttribute('data-dcapp-img-revealed') !== '1';
  }
  /// 본문에 섞여 든 디시 화면 아이콘(고닉·반고닉·실베 B·매니저 배지 등) — 사진이 아니므로 사진 보기 목록에서 뺌
  /// 아직 안 받은 사진은 자리표시 그림 크기로 재어지므로, 크기보다 주소·칸·클래스·글에 적힌 크기를 먼저 봄
  function isUIIcon(x, url) {
    // 댓글 보안 코드 그림·댓글/답글 입력 양식 안의 그림은 사진 보기 대상이 아님
    if (x.closest && x.closest('.code, .code_img, .captcha, .kcaptcha, [id^="code_img"], [id^="kcaptcha"], #dcapp-ts-holder, #bot_capcha, .cmt_write_box, .comment-write, .comment-write-btm, #comment_addDiv, [id^="comment_addDiv"]')) return true;
    if (x.closest && x.closest('form') && x.closest('form').querySelector('textarea, input[type="password"], input[name^="captcha_code"], .code')) return true;
    if (/kcaptcha|captcha\/code|captcha\/|captcha_image/i.test(url)) return true;
    if ((x.getAttribute && /자동입력|보안\s*코드/.test(x.getAttribute('alt') || ''))) return true;
    // 디시 화면 그림 서버(nstatic·wstatic)의 파일은 올린 사진이 아님 (올린 사진은 dcimg·viewimage)
    if (/^https?:\/\/([^\/]*\.)?[nw]?static\.dcinside\.(com|co\.kr)\//i.test(url)) return true;
    // 디시 서버의 아이콘 이름 파일 (바깥 사이트의 사진은 이름에 icon·best가 있어도 그대로)
    if (/^https?:\/\/([^\/]*\.)?dcinside\.(com|co\.kr)\/[^?#]*\/(sp_|ico|icon|[\w-]*nik|[\w-]*gonik|[\w-]*best|[\w-]*manager)[\w-]*\.(png|gif|svg)/i.test(url)) return true;
    // 작성자·닉네임 칸 안의 그림, 아이콘용 클래스
    if (x.closest && x.closest('.ginfo-area, .ginfo2, .ginfo, .nick, .nickname, .gall_writer, .ub-writer, .writer_nikcon')) return true;
    if (/(^|\s)(sp[-_][\w-]*|ico[-_][\w-]*|[\w-]*icon|[\w-]*nikcon)(\s|$)/i.test(clsOf(x))) return true;
    // 글에 적힌 크기가 아이콘 크기 (px 또는 숫자만 적은 것. 가로·세로 중 적힌 것이 모두 40 이하)
    var px = function (v) { var m = /^\s*(\d+(?:\.\d+)?)\s*(px)?\s*$/.exec(v || ''); return m ? parseFloat(m[1]) : 0; };
    var w = px(x.style && x.style.width) || px(x.getAttribute('width')), h = px(x.style && x.style.height) || px(x.getAttribute('height'));
    if ((w || h) && (!w || w <= 40) && (!h || h <= 40)) return true;
    // 화면에 아이콘 크기로 그려진 것 (원본이 커도 24px 이하로 보이면 배지)
    if (x.complete && x.getBoundingClientRect) {
      var r = x.getBoundingClientRect();
      if (r.width > 0 && r.height > 0 && r.width <= 24 && r.height <= 24) return true;
    }
    return false;
  }
  /// 글 속 사진·움짤 전체 (PC 원본 첨부와 순서를 맞추는 기준): 디시콘·스포일러 경고 칸 안·40px 이하 작은 사진·화면 아이콘 제외, 가려진 사진 포함
  /// keep: 사진 보기에서 눌러 연 사진 (작은 사진이라도 보여 주려고 넣음)
  function bodyPhotos(keep) {
    var body = articleBody();
    if (!body) return [];
    return Array.prototype.filter.call(body.querySelectorAll('img, video'), function (x) {
      if (x.closest('button.btn_img_block, a.btn-img-blcok[data-banned="1"]')) return false;
      if (keep && x === keep) return true;
      if (dcconKey(x) || (x.closest && x.closest('#spoiler')) || !galleryMediaURL(x)) return false;
      if (x.tagName === 'VIDEO') return true;
      if (isUIIcon(x, galleryMediaURL(x))) return false;
      var w = x.naturalWidth || parseInt(x.getAttribute('width'), 10) || x.width || 0;
      return w === 0 || w > 40;     // 아직 안 받아서 크기를 모르는 사진은 넣음 (PC 원본 목록에는 있을 가능성이 큼)
    });
  }
  function photoFileno(x) { return parseInt(x.getAttribute('data-fileno'), 10) || 0; }
  // ---------- 본문 사진의 최대 폭 ----------
  // 원본보다 크게 늘리지 않음. 또 아이폰·아이패드는 1pt가 2~3픽셀이라 850px 사진도 넓은 칸(듀오 펼침·아이패드)을 꽉 채우면 뭉개짐
  // → 사진 1픽셀이 화면 1.5픽셀을 넘지 않는 폭까지만. 단 폰 화면 폭(400pt)까지는 예전처럼 채움. 칸보다 크면 CSS max-width:100%대로 줄어듦
  function photoWidthLimit(natural, dpr) {
    return Math.round(Math.min(natural, Math.max(natural * 1.5 / (dpr || 1), 400)));
  }
  function limitPhoto(m) {
    if (!m || !/^(IMG|VIDEO)$/.test(m.tagName) || !m.closest('.thum-txtin')) return;
    if (m.tagName === 'VIDEO' && !m.classList.contains('dc_mv')) return;      // 동영상 카드는 그대로, 움짤만
    if (dcconKey(m) || m.closest('[class*="og-"], .cloned_card, .crosspost-view, .img-comment, #spoiler, button')) return;
    var url = galleryMediaURL(m), natural = m.naturalWidth || m.videoWidth || 0;
    if (!/^https?:\/\/([^\/]*\.)?dcinside\.(com|co\.kr)\//i.test(url) || natural <= 40 || isUIIcon(m, url)) return;      // 디시에 올린 사진만 (유튜브·링크 카드 그림 제외)
    var want = 'min(100%, ' + photoWidthLimit(natural, window.devicePixelRatio) + 'px)';
    if (m.getAttribute('data-dcapp-fit') === want) return;
    m.setAttribute('data-dcapp-fit', want);
    m.style.setProperty('max-width', want, 'important');
  }
  function limitPhotos() {
    var body = articleBody();
    if (body) body.querySelectorAll('img, video.dc_mv').forEach(limitPhoto);
  }
  ['load', 'loadedmetadata'].forEach(function (n) { document.addEventListener(n, function (e) { limitPhoto(e.target); }, true); });
  function wrapImg(m) {
    var w = document.createElement('span');
    w.className = 'dcapp-imgblk';
    var badge = document.createElement('span');
    badge.className = 'dcapp-imgblk-badge';
    badge.textContent = '차단한 이미지 · 탭해서 보기';
    m.parentNode.insertBefore(w, m);
    w.appendChild(m);
    w.appendChild(badge);
    return w;
  }
  function unwrapImg(w) {
    var parent = w.parentNode;
    if (!parent) return;
    Array.prototype.slice.call(w.children).forEach(function (c) {
      if (!c.classList.contains('dcapp-imgblk-badge')) parent.insertBefore(c, w);
    });
    parent.removeChild(w);
  }
  /// 댓글에 올라온 사진 (디시콘·화면 아이콘·작은 그림 제외) — 유사 이미지 차단이 켜졌을 때만 가림 대상
  function commentPhoto(m) {
    if (!m || m.tagName !== 'IMG' || !m.closest || !m.closest('[data-dcapp-unit="comment"]') || dcconKey(m)) return false;
    var body = articleBody();
    if (body && body.contains(m)) return false;
    var url = galleryMediaURL(m);
    return !!url && !isUIIcon(m, url) && m.complete && (m.naturalWidth || m.width || 0) > 40;
  }
  function extractImgDataURL(m) {
    if (!m || m.tagName !== 'IMG' || !m.complete) return '';
    var nw = m.naturalWidth || 0, nh = m.naturalHeight || 0;
    if (nw <= 40 || nh <= 40) return '';
    // 유사 이미지 분석(내부 1024px·얼굴 최소 48px) 정확도를 지키면서 전송량을 최소화
    var maxSide = cfg.imgSimilar ? 768 : 256;
    var scale = Math.min(1, maxSide / Math.max(nw, nh));
    var w = Math.max(1, Math.round(nw * scale)), h = Math.max(1, Math.round(nh * scale));
    var cv = document.createElement('canvas');
    cv.width = w; cv.height = h;
    try {
      var ctx = cv.getContext('2d');
      if (!ctx) return '';
      ctx.drawImage(m, 0, 0, w, h);
      var out = cv.toDataURL('image/jpeg', 0.9);
      return out && out.length <= 360000 ? out : '';
    } catch (e) {
      return '';   // 교차 출처(CORS tainted) 이미지는 즉시 빈 값 → 앱에서 다운로드 폴백
    } finally {
      cv.width = 0; cv.height = 0;
    }
  }
  function imgViewportScore(m) {
    try {
      var r = m.getBoundingClientRect();
      var vh = window.innerHeight || 800;
      if (r.height > 0 && r.bottom >= -120 && r.top <= vh + 200) {
        return { priority: 1, dist: Math.abs((r.top + r.bottom) / 2 - vh / 2) };
      }
      var d = r.top > vh ? (r.top - vh) : (r.bottom < 0 ? -r.bottom : Math.abs(r.top));
      return { priority: 0, dist: d };
    } catch (e) {
      return { priority: 0, dist: 1e9 };
    }
  }
  function startImgCheck(key, url, m, priority) {
    if (imgChecked[key]) return;
    imgChecked[key] = true;
    imgPending[key] = true;
    var payload = { key: key, url: url, priority: priority ? 1 : 0, sample: !!cfg.sampleAnimatedImages };
    // 캔버스 JPEG에는 애니메이션이 남지 않는다. 확실한 정적 사진은 기존 경로를 유지한다.
    var data = cfg.sampleAnimatedImages && !/\.jpe?g(?:[?#]|$)/i.test(url) ? '' : extractImgDataURL(m);
    if (data) payload.data = data;
    post('checkimg', payload);
    setTimeout(function () {
      if (imgPending[key]) { delete imgPending[key]; apply(); }
    }, 6000);
  }
  function flushImgCheckQueue(queue) {
    if (!queue.length) return;
    queue.sort(function (a, b) {
      if (a.priority !== b.priority) return b.priority - a.priority;
      return a.dist - b.dist;
    });
    for (var i = 0; i < queue.length; i++) {
      startImgCheck(queue[i].key, queue[i].url, queue[i].el, queue[i].priority);
    }
  }
  function applyCommentImageBlocks(enabled, listed, style, checkQueue) {
    var on = enabled && !!cfg.imgSimilar;
    Array.prototype.slice.call(document.querySelectorAll('[data-dcapp-unit="comment"] img')).forEach(function (m) {
      var body = articleBody();
      if (body && body.contains(m)) return;
      var wrap = m.parentNode && m.parentNode.classList && m.parentNode.classList.contains('dcapp-imgblk') ? m.parentNode : null;
      if (!on || dcconKey(m)) { if (wrap) unwrapImg(wrap); return; }
      var url = galleryMediaURL(m), key = imgBlockKey(url);
      if (!key || isUIIcon(m, url)) { if (wrap) unwrapImg(wrap); return; }
      if (listed[key] || runtimeImg[key]) {
        if (m.complete && (m.naturalWidth || m.width || 0) <= 40) { if (wrap) unwrapImg(wrap); return; }
        if (!wrap) wrap = wrapImg(m);
        wrap.removeAttribute('data-dcapp-checking');
        wrap.setAttribute('data-dcapp-blocked', '1');
        wrap.setAttribute('data-dcapp-style', style);
        return;
      }
      if (!imgChecked[key]) {
        var sc = imgViewportScore(m);
        checkQueue.push({ key: key, url: url, el: m, priority: sc.priority, dist: sc.dist });
        imgPending[key] = true;
      }
      if (imgPending[key]) {
        if (!wrap) wrap = wrapImg(m);
        wrap.removeAttribute('data-dcapp-blocked');
        wrap.setAttribute('data-dcapp-checking', '1');
        wrap.setAttribute('data-dcapp-style', style);
        return;
      }
      if (wrap) unwrapImg(wrap);
    });
  }
  /// 차단한 사진만 감싸서 가림. 차단이 풀리면 원래대로. 키로 안 걸리는 사진은 (차단한 사진의 생김새 해시가 있거나 유사 이미지 차단이 켜졌을 때) 앱에 한 번 확인 요청
  function applyImageBlocks(enabled) {
    var listed = {};
    (cfg.images || []).forEach(function (k) { listed[k] = true; });
    var style = cfg.imgStyle === 'gray' ? 'gray' : 'blur';
    var checkQueue = [];
    applyCommentImageBlocks(enabled, listed, style, checkQueue);
    var body = articleBody();
    if (!body) { flushImgCheckQueue(checkQueue); return; }
    var needCheck = !!(cfg.imgHashes && cfg.imgHashes.length) || !!cfg.imgSimilar;
    Array.prototype.slice.call(body.querySelectorAll('img, video.dc_mv')).forEach(function (m) {
      var wrap = m.parentNode && m.parentNode.classList && m.parentNode.classList.contains('dcapp-imgblk') ? m.parentNode : null;
      if (!enabled || !imgBlockable(m)) { if (wrap) unwrapImg(wrap); return; }
      var url = galleryMediaURL(m);
      var key = imgBlockKey(url);
      if (!key) return;
      if (listed[key] || runtimeImg[key]) {
        // 다 받은 작은 사진(40px 이하)은 가리지 않음 — 아직 안 받은 사진은 크기를 몰라도 바로 가림 (원본이 잠깐 보이는 것 방지)
        if (m.tagName === 'IMG' && m.complete && (m.naturalWidth || m.width || 0) <= 40) { if (wrap) unwrapImg(wrap); return; }
        if (!wrap) wrap = wrapImg(m);
        wrap.removeAttribute('data-dcapp-checking');
        wrap.setAttribute('data-dcapp-blocked', '1');
        wrap.setAttribute('data-dcapp-style', style);
        return;
      }
      if (needCheck && !isUIIcon(m, url) && !(m.tagName === 'IMG' && m.complete && (m.naturalWidth || m.width || 0) <= 40)) {
        if (!imgChecked[key]) {
          var sc = imgViewportScore(m);
          checkQueue.push({ key: key, url: url, el: m, priority: sc.priority, dist: sc.dist });
          imgPending[key] = true;
        }
        if (imgPending[key]) {
          if (!wrap) wrap = wrapImg(m);
          wrap.removeAttribute('data-dcapp-blocked');
          wrap.setAttribute('data-dcapp-checking', '1');
          wrap.setAttribute('data-dcapp-style', style);
          return;
        }
      }
      if (wrap) unwrapImg(wrap);
    });
    flushImgCheckQueue(checkQueue);
  }

  // ---------- 차단 판정 ----------
  /// 지금 보고 있는 갤러리 아이디 (/board/{id}, /mini/{id}) — 갤러리별 차단·메모용
  function currentGalleryId() {
    if (/^gall\.dcinside\.com$/.test(location.hostname)) return new URLSearchParams(location.search).get('id') || '';
    var p = location.pathname.split('/');
    return (p[1] === 'board' || p[1] === 'mini' || p[1] === 'person') ? (p[2] || '') : '';
  }

  // ---------- 차단 단어 판정 (쉼표로 나눈 단어 조각은 모두 있어야 함 · 특수문자·공백 끼워넣기 무시 옵션) ----------
  // Swift BlockMatch와 같은 규칙: 소문자화는 항상. symbols면 글자·결합 문자·숫자·공백만 남기고, spaces면 공백을 뺌
  function normText(s, symbols, spaces) {
    var t = String(s || '').toLowerCase();
    if (spaces) t = t.replace(/\s+/gu, '');
    if (symbols) t = t.replace(/[^\p{L}\p{M}\p{N}\s]/gu, '');
    return t;
  }
  /// 특수문자가 하나라도 있는지 (글자·결합 문자·숫자·공백이 아닌 문자) — Swift BlockMatch.hasSymbol과 같은 기준
  function hasSymbol(s) { return /[^\p{L}\p{M}\p{N}\s]/u.test(String(s || '')); }
  /// 단어 조각들이 모두 들어 있는지 (text는 소문자). 조각마다 따로 판단 — 원문에 있으면 통과,
  /// 조각에 특수문자가 있으면 그 조각만은 특수문자를 빼지 않고(공백 무시만) 비교 (c++가 c로 넓게 걸리지 않게),
  /// 그 밖의 조각은 켜진 옵션대로. 정규화하면 빈 조각은 원문 비교만
  /// norm: 정규화한 본문 캐시 {full: 특수문자·공백 기준, space: 공백만 기준} — 필요할 때 한 번씩만 만듦
  function termsMatch(terms, text, symbols, spaces, norm) {
    if (!terms || !terms.length) return false;
    for (var i = 0; i < terms.length; i++) {
      var t = terms[i];
      if (!t || text.indexOf(t) >= 0) continue;
      var sym = symbols && !hasSymbol(t);
      if (!sym && !spaces) return false;
      var nt = normText(t, sym, spaces);
      if (!nt) return false;
      var key = sym ? 'full' : 'space';
      if (norm[key] === null) norm[key] = normText(text, sym, spaces);
      if (norm[key].indexOf(nt) < 0) return false;
    }
    return true;
  }
  /// 닉네임이 같은지: 기준은 차단 값(blocked)이 정함 — 차단 값에 특수문자가 있으면 특수문자는 빼지 않고(공백 무시만),
  /// 없으면 켜진 옵션대로. 작성자 닉네임(actual)도 같은 기준으로 정규화해서 비교. 정규화 결과가 비면 원문 비교
  function nickEq(actual, blocked, symbols, spaces) {
    if (!actual || !blocked) return false;
    if (actual === blocked) return true;
    var sym = symbols && !hasSymbol(blocked);
    if (!sym && !spaces) return false;
    var nb = normText(blocked, sym, spaces);
    return !!nb && nb === normText(actual, sym, spaces);
  }

  function blockedReason(u, idn, dset, dpset) {
    // 디시 자체 차단창으로 막은 사람: 디시는 block-disable 표시만 붙여 흐리게 보여줌 → 앱 차단처럼 가림
    if (u.el.classList.contains('block-disable')) return '디시 차단';
    var symbols = !!cfg.ignoreSymbols, spaces = !!cfg.ignoreSpaces;
    var users = cfg.users || [], gid = currentGalleryId();
    for (var i = 0; i < users.length; i++) {
      var b = users[i];
      if (b.g && (',' + b.g + ',').indexOf(',' + gid + ',') < 0) continue;                  // 다른 갤러리 전용 차단 (b.g는 쉼표로 이은 여러 갤러리)
      if ((b.k === 'id' && idn.id && idn.id === b.v) ||
          (b.k === 'ip' && idn.ip && idn.ip === b.v) ||
          (b.k === 'nick' && nickEq(idn.nick, b.v, symbols, spaces))) return '차단한 유저';
    }
    // 칸의 글자 (글이면 본문까지) — 고급 차단·키워드 차단이 같이 쓰고, 필요할 때 한 번만 만듦
    var bodyLower = null, norm = { full: null, space: null };
    function bodyText() {
      if (bodyLower === null) {
        var t = txt(u.el);
        if (u.kind === 'article') t += ' ' + txt(articleBody());
        bodyLower = t.toLowerCase();
      }
      return bodyLower;
    }
    // 고급 차단: 작성자가 맞고 + 글·댓글에 그 규칙의 단어가 모두 들어 있을 때만
    var adv = cfg.advRules || [];
    for (var ai = 0; ai < adv.length; ai++) {
      var ar = adv[ai];
      if (!ar || !(ar.w && ar.w.length)) continue;
      if (ar.g && (',' + ar.g + ',').indexOf(',' + gid + ',') < 0) continue;
      if (!((ar.k === 'id' && idn.id && idn.id === ar.v) ||
            (ar.k === 'ip' && idn.ip && idn.ip === ar.v) ||
            (ar.k === 'nick' && nickEq(idn.nick, ar.v, symbols, spaces)))) continue;
      if (termsMatch(ar.w, bodyText(), symbols, spaces, norm)) return '고급 차단';
    }
    // 차단 키워드: 쉼표로 나눈 단어가 모두 들어 있을 때만 (다른 갤러리 전용 키워드는 건너뜀)
    var kws = cfg.keywords || [];
    for (var j = 0; j < kws.length; j++) {
      var kj = kws[j];
      if (!kj || !(kj.t && kj.t.length) || (kj.g && (',' + kj.g + ',').indexOf(',' + gid + ',') < 0)) continue;
      if (termsMatch(kj.t, bodyText(), symbols, spaces, norm)) return '차단 키워드';
    }
    if (u.kind === 'comment' && (dset.size || dpset.size)) {
      var media = u.el.querySelectorAll('img, video');
      for (var k = 0; k < media.length; k++) {
        var mp = media[k].getAttribute('data-dccon-package') || media[k].getAttribute('package_idx') || '';
        if (dcconBlockedIn(media[k], dset) || (mp && dpset.has(String(mp)))) return '차단한 디시콘';
      }
    }
    return null;
  }

  function mark(el, reason, mode) {
    el.classList.remove('dcapp-hide', 'dcapp-collapsed');
    if (!reason) { el.removeAttribute('data-dcapp-label'); return; }
    if (mode === 'remove') {
      el.classList.add('dcapp-hide');
    } else {
      el.classList.add('dcapp-collapsed');
      el.setAttribute('data-dcapp-label', reason + ' · 탭해서 보기');
    }
  }

  // ---------- 실시간 베스트 알림 숨기기 ----------
  function looksLikeBestNotice(el) {
    var t = txt(el);
    if (!t || t.length > 300) return false;
    return /실시간\s*베스트|실베/.test(t);
  }
  function hideBestNotice() {
    // 1) 알림/토스트/팝업 성격의 클래스나 id를 가진 요소
    document.querySelectorAll('[class],[id]').forEach(function (el) {
      if (el === document.body || el === document.documentElement) return;
      var name = clsOf(el) + ' ' + (el.id || '');
      if (!NOTICE_CLASS_RE.test(name)) return;
      if (el.classList.contains('dcapp-hide')) return;
      if (looksLikeBestNotice(el)) el.classList.add('dcapp-hide');
    });
    // 2) 화면에 고정(fixed/sticky)으로 떠 있는 요소
    var roots = Array.prototype.slice.call(document.body ? document.body.children : []);
    roots.forEach(function (r) { roots = roots.concat(Array.prototype.slice.call(r.children)); });
    roots.forEach(function (el) {
      if (el.classList.contains('dcapp-hide')) return;
      var pos = getComputedStyle(el).position;
      if ((pos === 'fixed' || pos === 'sticky') && looksLikeBestNotice(el)) el.classList.add('dcapp-hide');
    });
  }

  // ---------- 사이트 상단 머리글(디시 로고·통합검색·갤러리/마이너갤/미니갤 메뉴) 숨기기 ----------
  // 앱의 남색 상단바와 하단 바가 같은 역할을 하므로 웹페이지 쪽 머리글은 숨김
  function topAncestor(el, maxH) {
    var best = null;
    for (var cur = el; cur && cur !== document.body && cur !== document.documentElement; cur = cur.parentElement) {
      var r = cur.getBoundingClientRect();
      var top = r.top + window.scrollY;
      if (top > 160 || r.height > maxH) break;
      best = cur;
    }
    return best;
  }
  function hideSiteHeader() {
    if (!/(^|\.)m\.dcinside\.com$/.test(location.hostname)) return;
    var targets = [];
    // 디시가 검색칸 안내 글자에 광고 문구를 넣으면 '통합검색'이 사라짐 → 칸 이름(search_gall)으로도 찾음
    var inp = document.querySelector('input[name="search_gall"], input[placeholder*="통합검색"]');
    if (inp) targets.push(topAncestor(inp, 180));
    var lists = document.querySelectorAll('nav, ul');
    for (var i = 0; i < lists.length; i++) {
      var t = txt(lists[i]);
      if (t.length < 80 && /마이너갤/.test(t) && /미니갤/.test(t) && /인물갤/.test(t)) {
        targets.push(topAncestor(lists[i], 140));
        break;
      }
    }
    // 갤러리 이름 줄 ("아이패드 ⓜ (1,085,094) ☆ | ⓘ 설정 연관 글쓰기", 인물갤은 '연관' 대신 '인맥') — 앱 상단바에 갤러리 이름이 있으므로 숨김
    var rows = document.querySelectorAll('div, section, header');
    var row = null;
    for (var j = 0; j < rows.length; j++) {
      var rt = txt(rows[j]);
      if (rt.length < 80 && /연관|인맥/.test(rt) && /설정/.test(rt) && /글쓰기/.test(rt)) row = rows[j];   // 가장 안쪽 것으로 갱신
    }
    if (row) targets.push(topAncestor(row, 110));
    // 오른쪽 아래에 떠 있는 남색 글쓰기(연필) 버튼 — 앱 하단 바에 글쓰기가 있으므로 숨김
    document.querySelectorAll('#fab, button.fab').forEach(function (el) { targets.push(el); });   // 디시 모바일의 연필 버튼
    var writeBtns = document.querySelectorAll('a[href*="write"], button, [class*="write"], [class*="btn-top"]');
    for (var w = 0; w < writeBtns.length; w++) {
      var cand = writeBtns[w];
      var label = (cand.getAttribute('href') || '') + ' ' + clsOf(cand) + ' ' + txt(cand);
      if (!/write|글쓰기/i.test(label)) continue;
      for (var up = 0, el2 = cand; el2 && el2 !== document.body && up < 4; up++, el2 = el2.parentElement) {
        var pos = getComputedStyle(el2).position;
        if (pos === 'fixed' || pos === 'sticky') {
          var rr = el2.getBoundingClientRect();
          if (rr.width > 0 && rr.width < 130 && rr.height < 130 && rr.left > window.innerWidth / 2) targets.push(el2);
          break;
        }
      }
    }
    targets.forEach(function (el) { if (el) el.classList.add('dcapp-hide', 'dcapp-header-hidden'); });
  }

  // ---------- 홈 순위: 한 페이지에 10칸(5칸 두 줄)이 보이도록 좌우 넘김을 두 칸 단위로 ----------
  function homeRankTwoUp() {
    if (!isHomePage()) return;
    [window.swiper, window.swiper_hot].forEach(function (sw) {
      if (!sw || !sw.params || !sw.el) return;
      // 화면이 넓으면(듀오 펼침) 사이트가 3칸으로 바꾸는 반응형 설정을 없애 항상 2칸(1~10위)만
      var bp = !!sw.params.breakpoints || !!(sw.originalParams && sw.originalParams.breakpoints);
      if (bp) {
        sw.params.breakpoints = undefined;
        if (sw.originalParams) sw.originalParams.breakpoints = undefined;
        sw.currentBreakpoint = undefined;
      }
      if (sw.params.slidesPerView === 2 && sw.params.slidesPerGroup === 2 && !bp) return;
      sw.params.slidesPerView = 2;
      sw.params.slidesPerGroup = 2;
      try { sw.update(); } catch (e) {}
    });
  }
  // 화면 폭이 늦게 바뀌면(듀오 옆 줄 안전 영역 등) 순위 칸 폭을 다시 잼 — 안 그러면 처음 폭 기준으로 3칸이 보임
  var rankResizeBound = false;
  function homeRankRemeasure() {
    if (rankResizeBound || !isHomePage()) return;
    rankResizeBound = true;
    var redo = function () {
      [window.swiper, window.swiper_hot].forEach(function (sw) {
        if (!sw || !sw.el) return;
        try { sw.updateSize(); sw.updateSlides(); sw.update(); } catch (e) {}
      });
    };
    window.addEventListener('resize', redo);
    [300, 1000, 2500].forEach(function (ms) { setTimeout(redo, ms); });
  }
  
  // ---------- 홈 화면 → 실북갤 순위만 (펼친 상태) ----------
  function isHomePage() {
    return /(^|\.)m\.dcinside\.com$/.test(location.hostname) && /^\/(index(\.php)?)?$/.test(location.pathname);
  }
  function rankTab() {
    return document.querySelector('a[href*="rankHotgallChange(\'rank\')"], [onclick*="rankHotgallChange(\'rank\')"]');
  }
  function rankToggles() {
    return Array.prototype.slice.call(document.querySelectorAll('a[href*="rankopen_tap"], [onclick*="rankopen_tap"]'));
  }
  function isShown(el) { return !!(el && el.getClientRects().length && getComputedStyle(el).visibility !== 'hidden'); }
  function rankIsOpen() {
    // 펼쳐지면 목록 아래 '닫기'가 보임
    return rankToggles().some(function (a) { return /닫기/.test(txt(a)) && isShown(a); });
  }
  function commonAncestor(a, b) {
    for (var x = a; x; x = x.parentElement) if (x.contains(b)) return x;
    return null;
  }
  var homeTries = 0, homeOpened = false;
  function clearHomeRank() {
    document.querySelectorAll('.dcapp-home-off').forEach(function (el) { el.classList.remove('dcapp-home-off'); });
    document.querySelectorAll('.dcapp-hc-raw').forEach(function (el) { el.classList.remove('dcapp-hc-raw'); });
    document.querySelectorAll('.dcapp-hc-host').forEach(function (el) { el.classList.remove('dcapp-hc-host'); });
    document.querySelectorAll('section.rank-group > .dcapp-hc').forEach(function (el) { el.parentNode.removeChild(el); });
    homeCardsSig = '';
    document.documentElement.classList.remove('dcapp-home-wait');
  }
  // ---------- 홈 순위 카드: 실북갤·흥한갤 한 블록 + 갤러리·마이너갤·미니갤·인물갤 4칸 (좌우로 밀어 1~50위) ----------
  // 순위는 디시 스크립트가 화면 밖의 원래 칸(rank_title_N·rank_updown_N 등)에 채운 것을 읽어 글자로 다시 그림 (원래 칸은 지우지 않음)
  // 디시는 순위 목록을 슬라이드를 넘길 때만 받아 오므로, 카드가 필요한 목록을 받게 함 (gallery_rank_call / gallery_hot_call)
  // 디시 목록 요청은 같은 콜백 이름을 쓰므로 한 번에 하나씩 차례로 받음 (동시에 부르면 응답이 서로 덮어써서 일부가 안 뜸)
  var HC_CATS = ['갤러리', '마이너갤', '미니갤', '인물갤'];
  var HC_PREFIX = {
    rank: [['rank_link_', 'rank_title_', 'rank_updown_'], ['mrank_link_', 'mrank_title_', 'mrank_updown_'], ['mirank_link_', 'mirank_title_', 'mirank_updown_'], ['prrank_link_', 'prrank_title_', 'prrank_updown_']],
    hot: [['hot_link_', 'hot_title_', 'hot_updown_'], ['mhot_link_', 'mhot_title_', 'mhot_updown_'], ['mihot_link_', 'mihot_title_', 'mihot_updown_'], ['prhot_link_', 'prhot_title_', 'prhot_updown_']]
  };
  var HC_LOAD = { rank: [1, 2, 3, 4], hot: [5, 6, 7, 8] };   // 디시 목록 종류 번호 (갤러리·마이너·미니·인물)
  var HC_TAGS = { rank: ['gall_rank_tag', 'mgall_rank_tag', 'migall_rank_tag', 'prgall_rank_tag'], hot: ['gall_hot_tag', 'mgall_hot_tag', 'migall_hot_tag', 'prgall_hot_tag'] };
  var HC_PAGE = 10, HC_PAGES = 5;   // 10위씩 5쪽 (1~50위)
  var homeCardsSig = '';
  var homeMode = null;
  var homeChainBusy = { rank: false, hot: false };
  var homeChainDone = { rank: false, hot: false };
  function homeHotOn() { return !!document.querySelector('#hot_gall.on'); }
  function homeCurMode() {
    if (homeMode === null) homeMode = homeHotOn() ? 'hot' : 'rank';
    return homeMode;
  }
  // 카드 한 종류(갤러리 등)의 순위 — 제목이 없는 칸(아직 안 받은 칸)은 건너뜀
  function homeCatItems(mode, i) {
    var p = HC_PREFIX[mode][i];
    var items = [];
    for (var n = 1; n <= HC_PAGE * HC_PAGES; n++) {
      var t = document.getElementById(p[1] + n);
      var title = t ? (t.textContent || '').trim() : '';
      if (!title) continue;
      var a = document.getElementById(p[0] + n);
      var ud = document.getElementById(p[2] + n);
      var arrow = ud ? ud.querySelector('.sp-arrow') : null;
      var kind = 'same';
      if (arrow) {
        if (arrow.classList.contains('up')) kind = 'up';
        else if (arrow.classList.contains('down')) kind = 'down';
        else if (arrow.classList.contains('new')) kind = 'new';
      }
      var ch = ud ? ud.querySelector('.ch-txt') : null;
      items.push({ n: n, href: a ? (a.getAttribute('href') || '') : '', title: title, kind: kind, amount: ch ? (ch.textContent || '').trim() : '' });
    }
    return items;
  }
  // 아직 안 받은 종류를 정식 갤러리 → 마이너갤 → 미니갤 → 인물갤 순서로 빠르게 요청 (응답 없거나 덮어써지면 3초 후 다음, 누락된 칸은 즉시 재시도)
  var homeFnRetry = { rank: 0, hot: 0 };
  function homeRequestLists(mode) {
    if (homeChainBusy[mode] || homeChainDone[mode]) return;
    var fn = mode === 'hot' ? window.gallery_hot_call : window.gallery_rank_call;
    if (typeof fn !== 'function') {
      if (homeFnRetry[mode] < 20) {
        homeFnRetry[mode]++;
        setTimeout(function () { homeRequestLists(mode); }, 200);
      }
      return;
    }
    var types = HC_LOAD[mode];
    var queue = [0, 1, 2, 3];
    var retryCount = [0, 0, 0, 0];
    homeChainBusy[mode] = true;
    function next() {
      // 정식 갤러리(0)·마이너갤(1)을 항상 먼저 채우도록 아직 빈 것만 순서대로 선택
      var idx = -1;
      for (var q = 0; q < queue.length; q++) {
        var ci = queue[q];
        if (!homeCatItems(mode, ci).length && retryCount[ci] < 3) { idx = ci; break; }
      }
      if (idx < 0) {
        homeChainBusy[mode] = false;
        homeChainDone[mode] = true;
        try { schedule(); } catch (e) {}
        return;
      }
      retryCount[idx]++;
      var t0 = Date.now();
      var waitLimit = retryCount[idx] === 1 ? 3000 : 4000;
      // 디시 gallery_rank_call / gallery_hot_call은 해당 tag가 true이면 요청을 건너뛰므로 호출 직전에 false로 풀고 요청
      try { window[HC_TAGS[mode][idx]] = false; } catch (e) {}
      try { fn(types[idx]); } catch (e) {}
      (function wait() {
        if (homeCatItems(mode, idx).length || Date.now() - t0 > waitLimit) {
          try { schedule(); } catch (e) {}
          setTimeout(next, 80);
          return;
        }
        setTimeout(wait, 100);
      })();
    }
    next();
  }
  // 실북갤/흥한갤 전환: 보여 줄 종류를 바꾸고 목록을 받아 다음 화면 갱신 때 다시 그림
  function homeCardsMode(m) {
    if (m !== 'hot' && m !== 'rank') return;
    homeMode = m;
    homeBusySince = 0;      // 다른 순위를 새로 받으므로 링의 시간도 새로 셈
    homeCardsSig = '';
    homeChainDone[m] = false;
    homeRequestLists(m);
    setTimeout(schedule, 50);
    setTimeout(schedule, 800);
    setTimeout(schedule, 2000);
  }
  function homeCardsBuild(sec) {
    if (!sec || !isHomePage()) return;
    var mode = homeCurMode();
    sec.classList.add('dcapp-hc-host');
    Array.prototype.forEach.call(sec.children, function (ch) {
      if (!/dcapp-hc/.test(clsOf(ch))) ch.classList.add('dcapp-hc-raw');
    });
    homeRequestLists(mode);
    var cats = HC_CATS.map(function (name, i) { return { name: name, items: homeCatItems(mode, i) }; });
    var sig = mode + '|' + cats.map(function (c) {
      return c.items.map(function (it) { return it.n + '~' + it.kind + '~' + it.amount + '~' + it.title + '~' + it.href; }).join(';');
    }).join('/');
    var root = sec.querySelector(':scope > .dcapp-hc');
    if (root && sig === homeCardsSig) return;
    homeCardsSig = sig;
    // 다시 그릴 때 각 카드의 좌우 위치를 유지 (같은 모드일 때만)
    var keep = [];
    if (!root) {
      root = document.createElement('div');
      root.className = 'dcapp-hc';
      sec.appendChild(root);
    } else if (root.getAttribute('data-mode') === mode) {
      root.querySelectorAll('.dcapp-hc-track').forEach(function (t) { keep.push(t.scrollLeft); });
    }
    root.setAttribute('data-mode', mode);
    if (!root.__dcappBound) {
      root.__dcappBound = true;
      root.addEventListener('click', function (e) {
        var b = e.target && e.target.closest ? e.target.closest('button[data-m]') : null;
        if (!b) return;
        e.preventDefault();
        homeCardsMode(b.getAttribute('data-m'));
      });
    }
    root.innerHTML = '';
    var top = document.createElement('div');
    top.className = 'dcapp-hc-card dcapp-hc-top';
    var seg = document.createElement('div');
    seg.className = 'dcapp-hc-seg';
    [['rank', '실북갤'], ['hot', '흥한갤']].forEach(function (pair) {
      var b = document.createElement('button');
      b.type = 'button';
      b.setAttribute('data-m', pair[0]);
      if (mode === pair[0]) b.className = 'on';
      b.textContent = pair[1];
      seg.appendChild(b);
    });
    top.appendChild(seg);
    root.appendChild(top);
    var grid = document.createElement('div');
    grid.className = 'dcapp-hc-grid';
    cats.forEach(function (c) {
      var card = document.createElement('section');
      card.className = 'dcapp-hc-card';
      var h = document.createElement('h3');
      h.className = 'dcapp-hc-title';
      h.textContent = c.name;
      card.appendChild(h);
      var track = document.createElement('div');
      track.className = 'dcapp-hc-track';
      var dots = document.createElement('div');
      dots.className = 'dcapp-hc-dots';
      var made = 0;
      for (var pg = 0; pg < HC_PAGES; pg++) {
        var pageItems = c.items.filter(function (it) { return Math.floor((it.n - 1) / HC_PAGE) === pg; });
        if (!pageItems.length) continue;
        var ol = document.createElement('ol');
        ol.className = 'dcapp-hc-list dcapp-hc-page';
        pageItems.forEach(function (it) {
          var li = document.createElement('li');
          var a = document.createElement('a');
          a.className = 'dcapp-hc-link';
          if (it.href) a.setAttribute('href', it.href);
          var no = document.createElement('span');
          no.className = 'dcapp-hc-no';
          no.textContent = String(it.n);
          var tt = document.createElement('span');
          tt.className = 'dcapp-hc-tt';
          tt.textContent = it.title;
          var ch = document.createElement('span');
          var amt = it.amount ? ' ' + it.amount : '';
          ch.className = 'dcapp-hc-ch dcapp-hc-' + it.kind;
          ch.textContent = it.kind === 'up' ? '▲' + amt : it.kind === 'down' ? '▼' + amt : it.kind === 'new' ? 'NEW' : '–';
          a.appendChild(no);
          a.appendChild(tt);
          a.appendChild(ch);
          li.appendChild(a);
          ol.appendChild(li);
        });
        track.appendChild(ol);
        made++;
      }
      if (!made) {
        var wait = document.createElement('ol');
        wait.className = 'dcapp-hc-list dcapp-hc-page';
        var waiting = document.createElement('li');
        waiting.className = 'dcapp-hc-empty';
        waiting.textContent = '불러오는 중…';
        wait.appendChild(waiting);
        track.appendChild(wait);
        made = 1;
      }
      for (var k = 0; k < made && made > 1; k++) {
        var dot = document.createElement('span');
        dot.className = 'dcapp-hc-dot' + (k === 0 ? ' on' : '');
        dots.appendChild(dot);
      }
      track.addEventListener('scroll', function () {
        var w = track.clientWidth || 1;
        var cur = Math.round(track.scrollLeft / w);
        Array.prototype.forEach.call(dots.children, function (dt, j) { dt.classList.toggle('on', j === cur); });
      }, { passive: true });
      card.appendChild(track);
      if (made > 1) card.appendChild(dots);
      grid.appendChild(card);
    });
    root.appendChild(grid);
    root.querySelectorAll('.dcapp-hc-track').forEach(function (t, i) { if (keep[i]) t.scrollLeft = keep[i]; });
    // 홈 4블록 중 아직 '불러오는 중…' 상태인 블록이 있으면 자동으로 재요청(필요 시 1회 새로고침)
    if (root.querySelector('.dcapp-hc-empty')) {
      if (!window.__dcappHomeWatch) {
        window.__dcappHomeWatchTries = (window.__dcappHomeWatchTries || 0);
        window.__dcappHomeWatch = setTimeout(function () {
          window.__dcappHomeWatch = null;
          if (!isHomePage()) return;
          if (!document.querySelector('.dcapp-hc-empty')) {
            try { sessionStorage.removeItem('dcapp_home_reloaded'); } catch (e) {}
            return;
          }
          window.__dcappHomeWatchTries = (window.__dcappHomeWatchTries || 0) + 1;
          if (window.__dcappHomeWatchTries <= 2) {
            try { homeRequestLists(homeMode); } catch (e) {}
          } else {
            try {
              if (!sessionStorage.getItem('dcapp_home_reloaded')) {
                sessionStorage.setItem('dcapp_home_reloaded', '1');
                location.reload();
              }
            } catch (e) {}
          }
        }, 2000);
      }
    } else {
      window.__dcappHomeWatchTries = 0;
      try { sessionStorage.removeItem('dcapp_home_reloaded'); } catch (e) {}
    }
  }
  // ---------- 홈 순위를 받는 중인지 앱에 알림 (제목 옆의 불러오는 링) ----------
  var homeBusySent = false, homeBusySince = 0, homeBusyTimer = null, HOME_BUSY_MAX = 20000;
  function reportHomeBusy() {
    var busy = false;
    // 순위 카드를 아직 못 그렸거나 '불러오는 중…' 칸이 남아 있으면 받는 중
    if (isHomePage() && cfg.homeRank !== false) busy = !document.querySelector('.dcapp-hc') || !!document.querySelector('.dcapp-hc-empty');
    if (!busy) homeBusySince = 0;
    else if (!homeBusySince) {
      homeBusySince = Date.now();
      clearTimeout(homeBusyTimer);
      homeBusyTimer = setTimeout(reportHomeBusy, HOME_BUSY_MAX + 100);
    } else if (Date.now() - homeBusySince >= HOME_BUSY_MAX) busy = false;     // 끝내 안 오는 칸이 있어도 링을 계속 돌리지 않음
    if (busy === homeBusySent) return;
    homeBusySent = busy;
    post('homebusy', { on: busy });
  }
  window.addEventListener('pageshow', function (e) {
    if (!e.persisted) return;
    homeBusySent = false; homeBusySince = 0;      // 뒤로 가기로 되살아난 페이지: 다시 알림
    try { reportHomeBusy(); } catch (x) {}
  });
  function homeRankOnly() {
    if (!isHomePage() || cfg.homeRank === false) { clearHomeRank(); return; }
    var tab = rankTab();
    if (!tab) return;
    if (!homeOpened && rankIsOpen()) homeOpened = true;
    if (!homeOpened) {
      if (homeTries < 6 && typeof window.rankopen_tap === 'function') {
        homeTries++;
        try { window.rankopen_tap(); } catch (e) {}
        setTimeout(schedule, 350);
      }
      if (!rankIsOpen()) return;
      homeOpened = true;
    }
    var close = rankToggles().filter(function (a) { return /닫기/.test(txt(a)) && (isShown(a) || a.classList.contains('dcapp-home-off')); })[0];
    var panel = commonAncestor(tab, close) || tab;
    // 순위 판에 들어 있는 것만 남기고 홈의 나머지(실베, 개념글, 신설갤, 디시미디어 …)는 숨김
    for (var node = panel; node && node.parentElement && node !== document.body; node = node.parentElement) {
      var sibs = node.parentElement.children;
      for (var i = 0; i < sibs.length; i++) {
        var sib = sibs[i];
        if (sib === node) continue;
        var tag = sib.tagName;
        if (tag === 'SCRIPT' || tag === 'STYLE' || tag === 'LINK' || tag === 'META') continue;
        if (/dcapp/.test(clsOf(sib) + ' ' + (sib.id || ''))) continue;
        sib.classList.add('dcapp-home-off');
      }
    }
    // 펼침 상태를 유지하도록 '닫기' / '더보기' 버튼은 숨김
    rankToggles().forEach(function (a) {
      if (panel.contains(a) || /더보기|닫기/.test(txt(a))) a.classList.add('dcapp-home-off');
    });
    document.documentElement.classList.remove('dcapp-home-wait');
    try { homeCardsBuild(document.querySelector('section.rank-group') || panel); } catch (e) {}
  }
  if (isHomePage() && cfg.homeRank !== false) {
    document.documentElement.classList.add('dcapp-home-wait');
    setTimeout(function () { document.documentElement.classList.remove('dcapp-home-wait'); }, 1500);   // 못 찾아도 화면은 보이게
  }

  // ---------- 전체 적용 ----------
  // ---------- 로그인 후 '비밀번호 변경 안내' 건너뛰기 ----------
  var PW_SKIP_RE = /^(다음에|나중에)|(다음에|나중에|\d+(일|개월)(후|뒤)에?)변경|^(변경하지않기|건너뛰기|다음에하기|그냥계속)/;
  function pwSkipButtons() {
    return Array.prototype.filter.call(document.querySelectorAll('button, a, input[type="button"], input[type="submit"], [role="button"]'), function (b) {
      return PW_SKIP_RE.test((txt(b) || b.value || '').replace(/\s/g, ''));
    });
  }
  /// 버튼 주변(가까운 조상 5단계 안)에 '비밀번호 … 변경' 문구가 있어야 진짜 안내창으로 봄
  /// (글 화면에 숨어 있는 부매니저 임명 팝업의 '다음에 다시 확인' 같은 버튼을 잘못 누르지 않도록)
  function pwNagButton() {
    return pwSkipButtons().filter(function (b) {
      if (!visible(b)) return false;
      if (b.closest && b.closest('[id*="appoint"]')) return false;
      for (var el = b.parentElement, up = 0; el && el !== document.body && up < 5; el = el.parentElement, up++) {
        var t = txt(el);
        if (t.length > 600) break;
        if (/비밀번호/.test(t) && /변경/.test(t)) return true;
      }
      return false;
    })[0] || null;
  }
  function skipPwChange() {
    if (cfg.skipPwChange === false || !/(^|\.)dcinside\.com$/.test(location.hostname)) return;
    var b = pwNagButton();
    if (!b) return;
    var key = 'dcapp-pwskip', last = 0;
    try { last = +(sessionStorage.getItem(key) || 0); } catch (e) {}
    if (Date.now() - last < 5000) return;               // 연속 클릭 방지
    try { sessionStorage.setItem(key, String(Date.now())); } catch (e) {}
    b.click();
    post('pwskip', { label: txt(b) || b.value || '' });
  }

  // ---------- 댓글돌이 (뉴스 링크를 다는 자동 댓글 봇) ----------
  // 만두 모양 아이콘(디시 모바일은 span.sp-icon.dori-icon)으로만 구분 → 그 댓글 칸(li)을 숨김
  // (닉네임만 '댓글돌이'인 사람은 숨기지 않음)
  function doryItems() {
    var out = [];
    function add(el) {
      var li = el && el.closest ? el.closest('li') : null;
      if (li && out.indexOf(li) < 0) out.push(li);
    }
    document.querySelectorAll('.dori-icon, [class*="dory"], img[src*="dory"]').forEach(add);
    return out;
  }
  function hideDory() {
    var on = cfg.hideDory !== false;
    document.querySelectorAll('.dcapp-dory').forEach(function (el) { if (!on) el.classList.remove('dcapp-dory'); });
    if (on) doryItems().forEach(function (li) { li.classList.add('dcapp-dory'); });
  }

  // ---------- 대댓글 입력칸을 일반 댓글칸과 같은 높이로 ----------
  var mainCommentH = 0;
  function sizeReplyBoxes() {
    if (/\/write/.test(location.pathname)) return;
    var main = document.getElementById('comment_memo') || document.querySelector('textarea.comment-caption');
    var h = main ? main.getBoundingClientRect().height : 0;
    if (h >= 60) mainCommentH = h;                        // 보이는 동안 재 둔 높이를 기억 (붙여 둔 동안 등 0일 때 대비)
    var target = Math.round(mainCommentH || 100);
    document.querySelectorAll('textarea').forEach(function (t) {
      if (t === main || !isCommentField(t)) return;
      if (t.getAttribute('data-dcapp-tall') === String(target)) return;
      t.setAttribute('data-dcapp-tall', String(target));
      t.style.setProperty('min-height', target + 'px', 'important');
    });
  }

  /// 페이지에 보이는 로그인/로그아웃 링크로 지금 로그인 상태 추정 ('in' / 'out' / 'unknown')
  function loginState() {
    if (document.querySelector('a[href*="logout"], a[onclick*="logout"], .btn_top_loginout[href*="logout"]')) return 'in';
    var links = Array.prototype.slice.call(document.querySelectorAll('a, button'));
    function has(re) { return links.some(function (a) { return re.test(txt(a)); }); }
    if (has(/^로그아웃$/)) return 'in';
    if (document.querySelector('a[href*="sign.dcinside.com/login"], a[href*="msign.dcinside.com/login"]')) return 'out';
    if (links.some(function (a) { return /^로그인$/.test(txt(a)) && /m?sign\.dcinside\.com|login/i.test(a.getAttribute('href') || a.getAttribute('onclick') || ''); })) return 'out';
    return 'unknown';
  }

  /// 내 댓글이 아닌 보통 댓글 칸의 배경색 (없으면 페이지 배경색, 그것도 투명이면 흰색)
  function normalCommentBg() {
    var others = document.querySelectorAll('li.comment:not(.on):not(.dcapp-mine)');
    for (var i = 0; i < others.length; i++) {
      var c = getComputedStyle(others[i]).backgroundColor;
      if (c && c !== 'rgba(0, 0, 0, 0)' && c !== 'transparent') return c;
    }
    var b = getComputedStyle(document.body).backgroundColor;
    return (b && b !== 'rgba(0, 0, 0, 0)' && b !== 'transparent') ? b : '#fff';
  }

  // ---------- 테마: 웹페이지 속 디시 파란색 계열을 앱 테마 색으로 ----------
  // 파란색 계열(색상각 200~262°, 채도 있는 색)만 골라 색상각을 테마 색으로 돌림. 밝기는 그대로라 연한 배경은 연하게 유지
  // 글 본문(사용자가 쓴 내용)은 건드리지 않음
  var tintKey = '', tintN = 0, tintTimer = null, tintFirstDone = false;
  function parseRGB(c) {
    var m = /rgba?\(([\d.]+),\s*([\d.]+),\s*([\d.]+)(?:,\s*([\d.]+))?\)/.exec(c || '');
    if (!m) return null;
    var a = m[4] === undefined ? 1 : +m[4];
    return a === 0 ? null : [+m[1], +m[2], +m[3], a];
  }
  function rgb2hsl(r, g, b) {
    r /= 255; g /= 255; b /= 255;
    var mx = Math.max(r, g, b), mn = Math.min(r, g, b), h = 0, s = 0, l = (mx + mn) / 2;
    if (mx !== mn) {
      var d = mx - mn;
      s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
      h = mx === r ? (g - b) / d + (g < b ? 6 : 0) : mx === g ? (b - r) / d + 2 : (r - g) / d + 4;
      h *= 60;
    }
    return [h, s, l];
  }
  function hsl2rgb(h, s, l) {
    if (s === 0) return [l * 255, l * 255, l * 255];
    h /= 360;
    function f(p, q, t) {
      if (t < 0) t += 1; if (t > 1) t -= 1;
      if (t < 1 / 6) return p + (q - p) * 6 * t;
      if (t < 1 / 2) return q;
      if (t < 2 / 3) return p + (q - p) * (2 / 3 - t) * 6;
      return p;
    }
    var q = l < 0.5 ? l * (1 + s) : l + s - l * s, p = 2 * l - q;
    return [f(p, q, h + 1 / 3) * 255, f(p, q, h) * 255, f(p, q, h - 1 / 3) * 255];
  }
  function tintColor(c, t) {
    var v = parseRGB(c);
    if (!v) return null;
    var hsl = rgb2hsl(v[0], v[1], v[2]);
    if (hsl[0] < 200 || hsl[0] > 262 || hsl[1] < 0.12) return null;
    var o = hsl2rgb(t.h, Math.min(1, hsl[1] * t.s), hsl[2]);
    return 'rgba(' + Math.round(o[0]) + ',' + Math.round(o[1]) + ',' + Math.round(o[2]) + ',' + v[3] + ')';
  }
  var TINT_PROPS = [['color', 'color'], ['backgroundColor', 'background-color'],
    ['borderTopColor', 'border-top-color'], ['borderBottomColor', 'border-bottom-color'],
    ['borderLeftColor', 'border-left-color'], ['borderRightColor', 'border-right-color']];
  function untintAll() {
    document.querySelectorAll('[data-dcapp-tint]').forEach(function (el) {
      el.getAttribute('data-dcapp-tint').split(',').forEach(function (p) { if (p) el.style.removeProperty(p); });
      el.removeAttribute('data-dcapp-tint');
    });
    document.querySelectorAll('[data-dcapp-pc]').forEach(function (el) { el.removeAttribute('data-dcapp-pc'); });
    var st = document.getElementById('dcapp-tint-pseudo');
    if (st) st.textContent = '';
  }
  function tintPage() {
    var t = cfg.tint;
    var key = t ? t.h + '/' + t.s : '';
    if (key !== tintKey) { untintAll(); tintKey = key; }
    if (!t || !document.body) return;
    var st = document.getElementById('dcapp-tint-pseudo');
    if (!st) {
      st = document.createElement('style');
      st.id = 'dcapp-tint-pseudo';
      (document.head || document.documentElement).appendChild(st);
    }
    var body = articleBody(), rules = [];
    var all = document.body.getElementsByTagName('*');
    for (var i = 0; i < all.length; i++) {
      var el = all[i];
      // 글 본문은 그대로 (이미지 숨김 버튼·사진 번호·사진 댓글 버튼/카드는 본문 안에 있어도 앱 UI라 테마 색 연동)
      if (body && body.contains(el) && !el.classList.contains('dcapp-defer-btn') && !el.classList.contains('dcapp-defer-all') &&
          !el.closest('.img-comment, .imgwrap > .num, .imgwrap > .btn-imgcomment')) continue;
      if (el.closest('.dcapp-mine-name')) continue;                // 내 닉네임 표시 색은 테마와 상관없이 유지
      if (/^(IMG|VIDEO|SVG|PATH|SCRIPT|STYLE|IFRAME)$/i.test(el.tagName)) continue;
      var cs = getComputedStyle(el), done = el.getAttribute('data-dcapp-tint') || '';
      TINT_PROPS.forEach(function (p) {
        var nc = tintColor(cs[p[0]], t);
        if (!nc) return;
        el.style.setProperty(p[1], nc, 'important');
        if (done.indexOf(p[1]) < 0) done += (done ? ',' : '') + p[1];
      });
      if (done) el.setAttribute('data-dcapp-tint', done);
      // ::before / ::after (선택된 탭 밑줄 등)
      if (el.hasAttribute('data-dcapp-pc')) continue;
      ['before', 'after'].forEach(function (ps) {
        var pcs = getComputedStyle(el, '::' + ps);
        if (!pcs || pcs.content === 'none' || pcs.content === 'normal') return;
        var decl = '';
        TINT_PROPS.forEach(function (p) {
          var nc = tintColor(pcs[p[0]], t);
          if (nc) decl += p[1] + ':' + nc + '!important;';
        });
        if (!decl) return;
        if (!el.hasAttribute('data-dcapp-pc')) el.setAttribute('data-dcapp-pc', String(++tintN));
        rules.push('[data-dcapp-pc="' + el.getAttribute('data-dcapp-pc') + '"]::' + ps + '{' + decl + '}');
      });
    }
    if (rules.length) st.textContent += rules.join('\n') + '\n';
  }
  function scheduleTint() {
    if (tintTimer) return;
    tintTimer = setTimeout(function () { tintTimer = null; try { tintPage(); } catch (e) {} }, 40);
  }
  window.addEventListener('load', function () { if (cfg.tint) { try { tintPage(); } catch (e) {} } }, { passive: true });
  // 영상·소리가 시작되면 앱에 알림 → 배경 음악 유지 설정이 켜져 있으면 앱이 오디오 세션을 다시 맞춤 (WebKit이 세션을 바꾸는 것 대응)
  (function () {
    if (window.__dcappMediaPlay) return;
    window.__dcappMediaPlay = true;
    document.addEventListener('play', function (e) {
      var t = e.target;
      if (t && (t.tagName === 'VIDEO' || t.tagName === 'AUDIO')) post('mediaPlay', {});
    }, true);
  })();
  // 투표 iframe의 '공유하기'가 보낸 소스 문자열을 앱으로 전달 → 앱이 클립보드에 복사 (공유 팝업은 띄우지 않음)
  function ensureVoteCopyListener() {
    if (window.__dcappVoteMsg) return;
    window.__dcappVoteMsg = true;
    window.addEventListener('message', function (ev) {
      if (ev.origin !== location.origin || !ev.data) return;
      if (typeof ev.data.__dcappVoteCopy === 'string') { post('voteCopy', { text: ev.data.__dcappVoteCopy }); return; }
      if (typeof ev.data.__dcappVoteImage === 'string') { post('voteImage', { url: ev.data.__dcappVoteImage, ref: ev.data.__dcappVoteRef || '' }); }
    });
    // 투표 iframe의 onclick=parent.showVoteImg("id=...&no=...") 호출을 메인 창에서 직접 가로채 원본 팝업 주소 전달
    if (!window.showVoteImg || !window.showVoteImg.__dcapp) {
      var origShowVoteImg = window.showVoteImg;
      var wrappedShowVoteImg = function (arg) {
        var q = String(arg || '').replace(/&amp;/g, '&').trim();
        if (q) {
          var query = /(^|&)no=/.test(q) ? q : ('no=' + q);
          var photo = 'https://image.dcinside.com/viewimagePop.php?' + query;
          try { post('voteImage', { url: photo, ref: location.href }); return; } catch (e) {}
        }
        if (typeof origShowVoteImg === 'function') return origShowVoteImg.apply(this, arguments);
      };
      wrappedShowVoteImg.__dcapp = true;
      window.showVoteImg = wrappedShowVoteImg;
    }
  }
  // 투표 칸이 늦게 로드되거나(결과 보기 등으로) 다시 로드되면 바로 다시 꾸밈
  var voteLoadHooked = false;
  function styleVoteIframes() {
    ensureVoteCopyListener();
    if (!voteLoadHooked) {
      voteLoadHooked = true;
      document.addEventListener('load', function (e) {
        if (e.target && e.target.tagName === 'IFRAME' && /vote|poll/.test(e.target.src || '')) setTimeout(styleVoteIframes, 0);
      }, true);
    }
    var dark = document.documentElement.classList.contains('darkmode');
    document.querySelectorAll('iframe[id^="vote_iframe"], iframe[src*="vote"], iframe[src*="poll"]').forEach(function (fr) {
      function inject() {
        try {
          var doc = fr.contentDocument;
          if (!doc || !doc.head) return;
          doc.documentElement.classList.toggle('darkmode', dark);
          // 공유하기 버튼: 디시 공유 팝업보다 먼저 가로채서 <iframe src="…"></iframe> 소스만 앱으로 보냄 (한 번만 붙임)
          if (!doc.__dcappShare) {
            doc.__dcappShare = true;
            doc.addEventListener('click', function (e) {
              var t = e.target && e.target.nodeType === 1 ? e.target : (e.target && e.target.parentElement);
              var b = t && t.closest ? t.closest('.sp-sharesns, .btn-vote-sns, button[class*="share"], a[class*="share"], button[class*="sns"], a[class*="sns"]') : null;
              if (!b) return;
              e.preventDefault(); e.stopPropagation();
              if (e.stopImmediatePropagation) e.stopImmediatePropagation();
              var src = fr.src || fr.getAttribute('src') || '';
              if (!src) return;
              var code = '<iframe src="' + src.replace(/&/g, '&amp;').replace(/"/g, '&quot;') + '"></iframe>';
              try { window.parent.postMessage({ __dcappVoteCopy: code }, location.origin); } catch (err) {}
            }, true);
          }
          // 투표 보기 썸네일: 썸네일 버튼/이미지 자체를 누를 때만 앱 미리보기 창으로 (항목 텍스트 .vote-txt 등을 누르면 정상 투표 선택)
          if (!doc.__dcappVoteImg) {
            doc.__dcappVoteImg = true;
            doc.addEventListener('click', function (e) {
              var t = e.target && e.target.nodeType === 1 ? e.target : (e.target && e.target.parentElement);
              if (!t || !t.closest) return;
              if (t.closest('.vote-txt, .vote-gp-bar, .vote-btn-box, input, label')) return;
              var oc = t.closest('[onclick*="showVoteImg"]');
              var thum = t.closest('.vote-thum, .vote-thum-img');
              if (!oc && !thum) return;
              var num = '';
              if (!oc && thum) oc = thum.closest('[onclick*="showVoteImg"]');
              if (oc) {
                var m1 = /showVoteImg\(\s*['"]?([^'"\s),]+)/.exec(oc.getAttribute('onclick') || '');
                if (m1) num = m1[1];
              }
              if (!num && thum) {
                var im = t.tagName === 'IMG' ? t : (thum.querySelector ? thum.querySelector('img') : null);
                var src0 = im ? (im.getAttribute('src') || im.getAttribute('data-original') || '') : '';
                var m2 = /viewimage\.php\?([^"'\s]+)/.exec(src0);
                if (m2) num = m2[1];
              }
              if (!num) return;
              e.preventDefault(); e.stopPropagation();
              if (e.stopImmediatePropagation) e.stopImmediatePropagation();
              // 사진 주소: 썸네일 onclick 인자는 "id=…&no=…" 전체. 디시 팝업 주소(viewimagePop.php)를 그대로 넘김 (큰 원본 사진을 여는 주소)
              num = String(num).replace(/&amp;/g, '&');
              var query = /(^|&)no=/.test(num) ? num : ('no=' + num);
              var photo = 'https://image.dcinside.com/viewimagePop.php?' + query;
              // Referer는 글 주소가 아니라 이 투표 iframe의 src (사진 서버가 투표 주소의 Referer만 받음)
              try { window.parent.postMessage({ __dcappVoteImage: photo, __dcappVoteRef: fr.src || '' }, location.origin); } catch (err) {}
            }, true);
          }
          // PC 투표(보기 상자 + label): 디시는 label(글자 폭만큼)을 눌러야 선택(chk_vote → .sel)돼서, 상자의 빈 곳을 누르면 label을 대신 누름
          if (!doc.__dcappVotePick) {
            doc.__dcappVotePick = true;
            doc.addEventListener('click', function (e) {
              var t = e.target && e.target.nodeType === 1 ? e.target : (e.target && e.target.parentElement);
              var box = t && t.closest ? t.closest('.voteingbox .vote_categorybox') : null;
              if (!box) return;
              // 눌러서 해제하면 label 기본 동작이 체크박스를 다시 켜 선택 표시(.sel)와 어긋남(다음 해제가 안 됨) → 표시에 맞춤
              setTimeout(function () {
                doc.querySelectorAll('.voteingbox .vote_categorybox').forEach(function (b) {
                  var c = b.querySelector('input.item_chk'); if (c) c.checked = b.classList.contains('sel');
                });
              }, 0);
              var own = t.closest('label, a, button, input, img, [onclick]');
              if (own && box.contains(own)) return;       // 글자·사진 등은 디시 동작 그대로
              var label = box.querySelector('label[onclick*="chk_vote"]');
              if (label) label.click();
            });
          }
          var st = doc.getElementById('dcapp-vote-style');
          if (!st) {
            st = doc.createElement('style');
            st.id = 'dcapp-vote-style';
            doc.head.appendChild(st);
          }
          var mainSt = document.getElementById('dcapp-style');
          // 투표 iframe 안: 배경은 투명(바깥 글 배경이 보이게), .vote-view-inner를 iframe 경계에서 2px 안쪽으로 넣어 둥근 모서리 4곳이 잘리지 않게 함
          var extra = '\nhtml,body{background:transparent!important;margin:0!important}.vote-view-scope{margin:0!important;background:transparent!important}.vote-view-inner{margin:2px!important;width:calc(100% - 4px)!important;box-sizing:border-box!important}';
          // PC 투표 화면은 폭이 457px로 고정돼 좁은 글에서 오른쪽이 잘림 → 글 폭에 맞춤
          if (location.hostname === 'gall.dcinside.com') {
            extra += '.vote{width:auto!important}.vote_wrap.voteingbox{width:calc(100% - 4px)!important;max-width:457px!important;margin:2px auto!important;box-sizing:border-box!important}' +
              '.voteingbox .vote_categorybox,.voteingbox .vote_categorybox.output,.voteingbox .vote_categorybox.output.sel::after,.voteingbox .vote_categorybox label,.vote_content .result_box{width:100%!important;max-width:100%!important;box-sizing:border-box!important}' +
              '.vote_catelist,.vote_catelist li{width:auto!important;max-width:100%!important}.vote_categorybox .inner{min-width:0!important;max-width:100%!important;box-sizing:border-box!important}' +
              // 결과 화면: 사진 옆 이름·비율·막대가 남는 폭을 다 쓰게
              '.vote_content ul,.vote_content li{width:100%!important;float:none!important;box-sizing:border-box!important}.vote_content .result_box{display:flex!important;align-items:center!important;gap:10px!important}' +
              '.vote_content .result_box .vote_img{position:relative!important;left:auto!important;top:auto!important;width:50px!important;height:50px!important;overflow:hidden!important;flex:none!important;float:none!important;margin:0!important}.vote_content .result_box .vote_img img{position:static!important;width:50px!important;height:50px!important;object-fit:cover!important}.vote_content .result_box .inner{flex:1 1 0%!important;width:auto!important;min-width:0!important;float:none!important;margin:0!important;padding-left:0!important}' +
              '.vote_content .result_box .result_txt{display:flex!important;justify-content:space-between!important;gap:8px!important}.vote_content .result_box .result_txt>.txt{width:auto!important;float:none!important;min-width:0!important}.vote_content .result_box .result_txt>.num{float:none!important;flex:none!important}';
          }
          if (location.hostname === 'gall.dcinside.com') {
            var acc = (cfg.tint && tintColor(dark ? 'rgb(157,176,255)' : 'rgb(59,72,144)', cfg.tint)) || (dark ? '#9db0ff' : '#3b4890');
            extra += '.voteingbox .vote_categorybox{cursor:pointer;border-radius:10px!important}.voteingbox .vote_categorybox .item_chk{pointer-events:none!important}' +
              '.voteingbox .vote_categorybox.sel{border-color:' + acc + '!important;box-shadow:inset 0 0 0 2px ' + acc + '!important;background:#eef0fa!important;background:color-mix(in srgb,' + acc + ' 14%,#fff)!important}' +
              '.voteingbox .vote_categorybox.sel .inner{background:transparent!important}.voteingbox .vote_categorybox.sel label{font-weight:700!important;color:' + (dark ? '#2b3566' : acc) + '!important}';
          }
          if (mainSt && st.textContent !== mainSt.textContent + extra) st.textContent = mainSt.textContent + extra;
          var inner = doc.querySelector('.vote-view-inner');
          var wrap = !inner && doc.querySelector('.vote_wrap.voteingbox');
          var h = inner ? inner.offsetHeight : (wrap ? wrap.offsetHeight : (doc.documentElement ? doc.documentElement.scrollHeight : 0));
          // 비밀번호 확인 같은 안쪽 창이 떠 있으면 잘리지 않게 그 높이까지
          if (wrap) doc.querySelectorAll('.pop_wrap').forEach(function (p) { if (p.offsetHeight) h = Math.max(h, p.offsetTop + p.offsetHeight); });
          if (h > 40) fr.style.setProperty('height', (h + 6) + 'px', 'important');
        } catch (e) {}
      }
      inject();
      if (!fr.__dcappVoteHook) { fr.__dcappVoteHook = true; fr.addEventListener('load', inject); }
    });
  }
  // PC 디시 동영상(movie_view)은 플레이어 높이가 500px쯤으로 고정돼, 좁은 글에서는 검은 여백과 영상 윗부분만 보임
  // → 플레이어를 칸에 꽉 채우고, 칸 높이는 영상의 실제 비율로 (세로 영상은 화면의 75%까지)
  var movieLoadHooked = false;
  function styleMovieIframes() {
    if (location.hostname !== 'gall.dcinside.com') return;
    if (!movieLoadHooked) {
      movieLoadHooked = true;
      document.addEventListener('load', function (e) {
        if (e.target && e.target.tagName === 'IFRAME' && /movie_view/.test(e.target.src || '')) setTimeout(styleMovieIframes, 0);
      }, true);
      window.addEventListener('resize', function () { setTimeout(styleMovieIframes, 200); });
    }
    document.querySelectorAll('iframe[src*="/board/movie/movie_view"]').forEach(function (fr) {
      try {
        var doc = fr.contentDocument;
        if (!doc || !doc.head || !doc.querySelector('video')) return;
        if (!doc.getElementById('dcapp-movie-style')) {
          var st = doc.createElement('style');
          st.id = 'dcapp-movie-style';
          st.textContent = 'html,body{margin:0!important;padding:0!important;width:100%!important;height:100%!important;overflow:hidden!important;background:#000!important}' +
            '.dcmv-wrap,.dcmv-module,.dcmv-stage{width:100%!important;height:100%!important;min-height:0!important;max-height:none!important;margin:0!important;box-sizing:border-box!important}' +
            '.dcmv-stage video{width:100%!important;height:100%!important;max-height:none!important;object-fit:contain!important}';
          doc.head.appendChild(st);
        }
        var v = doc.querySelector('video');
        if (!v.__dcappMeta) { v.__dcappMeta = true; v.addEventListener('loadedmetadata', styleMovieIframes); }
        var w = fr.clientWidth;
        if (!w) return;
        var ratio = v.videoWidth ? v.videoHeight / v.videoWidth : 9 / 16;
        var h = Math.round(Math.min(w * ratio, window.innerHeight * 0.75)) + 'px';
        if (fr.style.getPropertyValue('height') !== h || fr.style.getPropertyPriority('height') !== 'important') fr.style.setProperty('height', h, 'important');
      } catch (e) {}
    });
  }
  var voiceLoadHooked = false;
  function styleVoiceIframes() {
    var dark = document.documentElement.classList.contains('darkmode');
    if (!voiceLoadHooked) {
      voiceLoadHooked = true;
      document.addEventListener('load', function (e) {
        if (e.target && e.target.tagName === 'IFRAME' && /\/voice\//.test(e.target.src || '')) setTimeout(styleVoiceIframes, 0);
      }, true);
    }
    document.querySelectorAll('iframe[src*="/voice/"]').forEach(function (fr) {
      function inject() {
        try {
          var doc = fr.contentDocument;
          if (!doc || !doc.head || !doc.body) return;
          doc.documentElement.classList.toggle('darkmode', dark);
          var st = doc.getElementById('dcapp-voice-style');
          if (!st) {
            st = doc.createElement('style');
            st.id = 'dcapp-voice-style';
            doc.head.appendChild(st);
          }
          var mainSt = document.getElementById('dcapp-style');
          // 흰 상자 없이 댓글 바탕이 비치게, 재생 아이콘이 보이게
          var extra = '\nhtml:root,html:root body{background:transparent!important;background-color:transparent!important;margin:0!important;padding:0!important}' +
            'html:root body .voice-box{margin:2px 0 6px!important}' +
            // 그림(mask) 아이콘이 이 칸에서는 안 그려짐 → 삼각형을 직접
            'html:root body .voice-box .btn-voice .sp-voice.sp-splay{color:inherit!important;-webkit-mask:none!important;mask:none!important;background:none!important;width:0!important;height:0!important;border-style:solid!important;border-color:transparent transparent transparent currentColor!important;border-width:5px 0 5px 9px!important}' +
            'html:root body .voice-lnk{display:block!important;margin:0!important;line-height:18px!important}';
          if (mainSt && st.textContent !== mainSt.textContent + extra) st.textContent = mainSt.textContent + extra;
          // 칸 높이가 54px로 고정돼 아래 '원본링크'가 잘림 → 내용 높이에 맞춤
          var last = doc.body.querySelector('.voice-lnk') || doc.body.querySelector('.voice-box');
          var h = last ? Math.ceil(last.getBoundingClientRect().bottom) + 4 : 0;
          if (h > 30) {
            fr.style.setProperty('height', h + 'px', 'important');
            fr.style.setProperty('width', '100%', 'important');
            fr.style.setProperty('max-width', '340px', 'important');
          }
        } catch (e) {}
      }
      inject();
      if (!fr.__dcappVoiceHook) { fr.__dcappVoiceHook = true; fr.addEventListener('load', inject); }
    });
  }
  function suppressGallInfoPop(ms) {
    try { sessionStorage.setItem('dcapp_suppress_gall_info', String(Date.now() + (ms || 4000))); } catch (e) {}
  }
  function isGallInfoSuppressed() {
    try {
      var until = Number(sessionStorage.getItem('dcapp_suppress_gall_info') || '0');
      if (until > Date.now()) return true;
      if (until) sessionStorage.removeItem('dcapp_suppress_gall_info');
    } catch (e) {}
    return false;
  }
  function closeMinorInfoPopNow() {
    try { if (typeof window.mgall_popClose === 'function') window.mgall_popClose(); } catch (e) {}
    document.querySelectorAll('#minor_info_pop, #major_info_pop, .layer-center-popup[id*="info_pop"]').forEach(function (el) {
      el.style.setProperty('display', 'none', 'important');
    });
  }
  /// 관리 내역 화면에서 바로 그 갤러리 글목록으로 나가는 버튼 (아래 가운데에 떠 있음)
  function addManageListButton() {
    var m = location.pathname.match(/^\/managehistory\/(minor|mini|person)\/([A-Za-z0-9_]+)/);
    if (!m || !document.body || document.getElementById('dcapp-mh-list')) return;
    var sec = m[1] === 'minor' ? 'mgallery' : m[1];
    var a = document.createElement('a');
    a.id = 'dcapp-mh-list';
    a.textContent = '글목록';
    a.href = 'https://gall.dcinside.com/' + sec + '/board/lists/?id=' + m[2];
    a.style.cssText = 'position:fixed;left:50%;transform:translateX(-50%);bottom:calc(20px + env(safe-area-inset-bottom));z-index:2147483000;' +
      'padding:13px 34px;border-radius:24px;background:#3b4890;color:#fff;font-size:15px;font-weight:700;text-decoration:none;box-shadow:0 4px 14px rgba(0,0,0,.28);white-space:nowrap';
    document.body.appendChild(a);
    document.body.style.paddingBottom = '90px';      // 마지막 내역이 버튼에 가리지 않게
  }
  function hideGallogListBtn() {
    if (/^\/managehistory\//.test(location.pathname)) {
      document.documentElement.classList.add('dcapp-managehistory');
      suppressGallInfoPop(5000);
      addManageListButton();
    }
    if (/^\/board\/dcbest(?:\/|$)/i.test(location.pathname)) {
      document.documentElement.classList.add('dcapp-dcbest');
      // dcbest의 ul.gall-detail-lst.thum에서 thum 클래스를 제거해 일반 갤러리 목록(댓글 배지·행 레이아웃)과 100% 동일하게 적용
      document.querySelectorAll('ul.gall-detail-lst.thum').forEach(function (ul) { ul.classList.remove('thum'); });
      // [X갤] 굵은 접두사의 대괄호를 벗겨 깔끔한 알약 배지로 표시 + 썸네일 지연 로딩 보강
      document.querySelectorAll('ul.gall-detail-lst .subjectin > b:first-child').forEach(function (b) {
        if (!b.getAttribute('data-dcapp-pill')) {
          b.setAttribute('data-dcapp-pill', '1');
          b.textContent = (b.textContent || '').replace(/^\s*\[|\]\s*$/g, '');
        }
      });
      document.querySelectorAll('ul.gall-detail-lst .thum-img img[data-original]').forEach(function (im) {
        var orig = im.getAttribute('data-original');
        if (orig && !im.getAttribute('src')) im.setAttribute('src', orig);
      });
    }
    // 삭제/숨김 처리된 게시물 안내 페이지 → 앱 카드 UI 표시 후 자동으로 글 목록 이동
    if (!window.__dcappDeletedHandled && document.querySelector('.penalty-box')) {
      var bodyTxt = (document.body && document.body.innerText) || '';
      if (/숨김\s*또는\s*삭제|삭제된\s*게시물|존재하지\s*않는\s*게시물/.test(bodyTxt)) {
        window.__dcappDeletedHandled = true;
        document.documentElement.classList.add('dcapp-deleted-post');
        var goList = function () {
          var m = /^\/(board|mini|person)\/([^\/]+)\/\d+/i.exec(location.pathname);
          if (m) { location.replace('/' + m[1] + '/' + m[2]); return; }
          if (history.length > 1) { history.back(); return; }
          location.replace('https://m.dcinside.com/');
        };
        if (!document.getElementById('dcapp-deleted-card')) {
          var card = document.createElement('div');
          card.id = 'dcapp-deleted-card';
          card.innerHTML = '<div class="dcapp-del-box">' +
            '<div class="dcapp-del-ico">🗑️</div>' +
            '<p class="dcapp-del-tit">삭제되거나 숨김 처리된 게시물입니다.</p>' +
            '<p class="dcapp-del-sub">잠시 후 글 목록으로 이동합니다.</p>' +
            '<button type="button" class="dcapp-del-btn">글 목록으로 이동</button>' +
            '</div>';
          card.querySelector('.dcapp-del-btn').addEventListener('click', goList);
          (document.body || document.documentElement).appendChild(card);
        }
        setTimeout(goList, 1500);
      }
    }
    if (isGallInfoSuppressed()) closeMinorInfoPopNow();
    if (!window.__dcappMinorPopHook) {
      window.__dcappMinorPopHook = true;
      var closeMinorInfoPop = closeMinorInfoPopNow;
      window.addEventListener('pagehide', closeMinorInfoPop);
      window.addEventListener('popstate', function () {
        closeMinorInfoPop();
        setTimeout(closeMinorInfoPop, 0);
        setTimeout(closeMinorInfoPop, 180);
      });
      window.addEventListener('pageshow', function () {
        closeMinorInfoPop();
        setTimeout(closeMinorInfoPop, 0);
        setTimeout(closeMinorInfoPop, 180);
      });
      document.addEventListener('click', function (ev) {
        var t = ev.target && ev.target.closest ? ev.target.closest('.gall_history_btn, [onclick*="managehistory"], a[href*="managehistory"]') : null;
        if (t) {
          suppressGallInfoPop(5000);
          closeMinorInfoPop();
          setTimeout(closeMinorInfoPop, 100);
          setTimeout(closeMinorInfoPop, 500);
        }
      }, true);
    }
    if (!/\/gallog\//.test(location.pathname)) return;
    var root = document.querySelector('.gallog-wrapping') || document.body;
    if (!root) return;
    root.querySelectorAll('button, a, select, div, span, p, li').forEach(function (el) {
      if (el.classList.contains('dcapp-gallog-hide')) return;
      var matched = false;
      if (el.tagName === 'SELECT') {
        var opt = el.options && el.options[el.selectedIndex];
        var ot = (opt ? opt.textContent : el.textContent || '').replace(/\s+/g, ' ').trim();
        if (ot.indexOf('글 목록') >= 0 || ot.indexOf('글목록') >= 0) matched = true;
      } else {
        var direct = '';
        for (var i = 0; i < el.childNodes.length; i++) {
          if (el.childNodes[i].nodeType === 3) direct += el.childNodes[i].nodeValue || '';
        }
        direct = direct.replace(/\s+/g, ' ').trim();
        var full = (el.textContent || '').replace(/\s+/g, ' ').trim();
        if (direct === '글 목록' || direct === '▼ 글 목록' || direct === '▲ 글 목록' || direct === '▾ 글 목록' || direct === '글목록' ||
            (full.length <= 16 && (full.indexOf('글 목록') >= 0 || full.indexOf('글목록') >= 0))) {
          matched = true;
        }
      }
      if (!matched) return;
      var box = el;
      while (box.parentElement && box.parentElement !== root && box.parentElement !== document.body) {
        var p = box.parentElement;
        if (p.querySelector('ul.all-comment-lst, ul.gall-detail-lst, #guest_write, .menu-box')) break;
        var h = p.getBoundingClientRect ? p.getBoundingClientRect().height : 0;
        if (h > 90) break;
        box = p;
      }
      box.classList.add('dcapp-gallog-hide');
    });
  }

  /// 유저 메모를 닉네임 바로 뒤에 표시 (아이디 > IP > 닉네임 순으로 찾음).
  /// 닉네임 칸 '안'이 아니라 '뒤'에 붙여서, 작성자 판별(닉네임 글자 읽기)에 섞이지 않게 함
  function showMemo(u, nk) {
    if (u.kind === 'article' && !nk.parentNode) return;
    var gid = currentGalleryId(), idn = identity(u), m = null;
    // 같은 대상에 메모가 여러 개면 ' · '로 이어서 (이 갤러리 전용 메모 먼저)
    var memos = (cfg.memos || []).filter(function (x) { return !x.g || x.g === gid; })
      .sort(function (a, b) { return (b.g ? 1 : 0) - (a.g ? 1 : 0); });
    // 아이디·IP·닉네임 메모를 전부 모음 (한 종류만 보면 다른 종류로 단 메모가 가려짐 — 유동은 IP·닉네임이 섞여 있음)
    // 닉네임은 공백·(IP) 꼬리표를 떼고 비교 (글 화면과 목록에서 닉네임 칸 글자가 조금씩 달라도 같은 사람으로)
    var texts = [], seenText = {};
    var normNick = function (v) { return String(v || '').replace(/\([^)]*\)/g, '').replace(/\s+/g, ''); };
    // 목록은 긴 닉네임을 '가나다..'처럼 줄여 씀 → 줄인 닉네임은 앞부분이 같으면 같은 사람으로
    var nickSame = function (memoNick, rowNick) {
      var a = normNick(memoNick), b = normNick(rowNick);
      if (/\.\.$/.test(b)) { b = b.replace(/\.+$/, ''); return b.length >= 2 && a.indexOf(b) === 0; }
      return a === b;
    };
    [['id', idn.id], ['ip', idn.ip], ['nick', idn.nick]].forEach(function (p) {
      if (!p[1]) return;
      memos.forEach(function (x) {
        var same = p[0] === 'nick' ? (x.k === 'nick' && nickSame(x.v, p[1])) : (x.k === p[0] && x.v === p[1]);
        if (same && !seenText[x.t]) { seenText[x.t] = true; texts.push(x.t); }
      });
    });
    if (texts.length) m = { t: texts.join(' · ') };
    // 고닉 식별코드 보기: 메모가 없는 고닉(아이디 있음, 유동 아님)의 메모 자리에 아이디를 '보여주기만' 함 (메모로 저장 안 함, 자동메모와는 같이 못 씀)
    if (!texts.length && cfg.showIdCode !== false && !cfg.autoMemo && idn.id && !idn.ip) m = { t: idn.id };
    // 자동메모: 글 목록의 로그인 계정(아이디 있음, 유동 아님)에 보이는 메모가 하나도 없으면 아이디로 메모
    if (!texts.length && cfg.autoMemo && (u.kind === 'post' || u.kind === 'comment') && idn.id && !idn.ip) {
      var okGallery = cfg.autoMemo === 'all' || (cfg.autoMemo === 'gallery' && gid) ||
        (cfg.autoMemo === 'selected' && gid && (cfg.autoMemoGalleries || []).indexOf(gid) >= 0);
      if (okGallery) queueAutoMemo(idn.id, cfg.autoMemo === 'all' ? '' : gid);
    }
    var host = nk.parentNode;
    // 닉네임 칸(ginfo-area) 안에서는 닉네임·IP·갤로그 아이콘 뒤에 메모를 둠
    var kids = Array.prototype.filter.call(host.children, function (c) { return !c.classList.contains('dcapp-memo'); });
    var anchor = host.classList.contains('ginfo-area') && kids.length ? kids[kids.length - 1] : nk;
    var tag = host.querySelector(':scope > .dcapp-memo');
    if (m) {
      if (!tag) {
        tag = document.createElement('span');
        tag.className = 'dcapp-memo';
      }
      if (tag.parentNode !== host || tag.previousElementSibling !== anchor) host.insertBefore(tag, anchor.nextSibling);
      if (tag.textContent !== m.t) tag.textContent = m.t;
    } else if (tag) {
      tag.parentNode.removeChild(tag);
    }
  }

  /// 닉네임 글자(첫 텍스트)만 span으로 감싸 표시 / 해제
  function markMineNick(nk, mine) {
    var sp = null;
    for (var c = nk.firstChild; c; c = c.nextSibling) {
      if (c.nodeType === 1 && c.classList.contains('dcapp-mine-name')) { sp = c; break; }
    }
    if (mine && !sp) {
      for (var n = nk.firstChild; n; n = n.nextSibling) {
        if (n.nodeType === 3 && n.nodeValue.trim()) {
          var name = n.nodeValue.trim();
          sp = document.createElement('span');
          sp.className = 'dcapp-mine-name';
          sp.textContent = name;
          nk.replaceChild(sp, n);
          break;
        }
      }
    } else if (!mine && sp) {
      nk.replaceChild(document.createTextNode(sp.textContent), sp);
    }
  }

  // ---------- 유동 닉네임/비밀번호 기억 (로그인했다 풀면 사이트가 지워버려서 앱이 기억했다가 채움) ----------
  function anonFields() {
    if (isLoginPage()) return [];
    var out = [];
    document.querySelectorAll('input').forEach(function (i) {
      if (i.type === 'hidden' || i.id === 'commentDel_pw') return;
      if (i.closest('form#password_confirm, form#board_pw_form') && isModifyPasswordPage()) return;
      // PC의 갤닉네임 칸(gall_nick_name, 읽기 전용)은 닉네임 칸이 아님. 내 닉네임으로 덮으면 조작된 폼이 되어 디시가 등록을 거절함
      if (location.hostname === 'gall.dcinside.com' && /gall_nick/.test((i.name || '') + ' ' + (i.id || ''))) return;
      if ((i.disabled || i.readOnly) && i.type === 'password') return; // 닉네임 칸은 잠겨('ㅇㅇ' 고정) 있어도 포함
      if (i.closest && i.closest('#pw_layer, .layer-center-popup')) return;   // 댓글 삭제 비번 등 팝업 칸 제외
      var lab = ((i.name || '') + ' ' + (i.id || '') + ' ' + (i.getAttribute('placeholder') || '')).toLowerCase();
      var kind = null;
      if (i.type === 'password' && /pass|pw|비밀번호/.test(lab)) kind = 'pw';
      else if ((i.type === 'text' || i.type === '') && /nick|name|닉네임/.test(lab) && !/search|subject|title|제목|검색/.test(lab)) kind = 'nick';
      if (kind) out.push({ el: i, kind: kind });
    });
    return out;
  }
  // 디시가 늦게 만드는 입력 칸도 다시 확인한다. 지정 닉네임과 직접 입력한 값은 보존한다.
  function anonGalleryId() {
    // PC: /…/board/delete/?id=갤ID
    if (location.hostname === 'gall.dcinside.com') return (new URLSearchParams(location.search).get('id') || '').replace(/^(mi|pr)\$/, '');
    var parts = location.pathname.split('/').filter(Boolean);
    if (parts.length < 2) return '';
    var id = parts[1];
    if ((id === 'write' || id === 'modify' || id === 'delete') && parts.length >= 3) id = parts[2];
    return id.replace(/^(mi|pr)\$/, '');
  }
  function mobileGalleryNick() {
    if (location.hostname !== 'm.dcinside.com' || !document.getElementById('use_gall_nickname') ||
        (document.getElementById('anonymous') || {}).value) return '';
    return (document.getElementById('gall_nickname') || {}).value || '';
  }
  // 모바일은 닉네임 칸을 잠그는 것과 use_gall_nickname을 함께 바꿔야 한다.
  function applyMobileNick(el, p, writing) {
    var nick = mobileGalleryNick();
    if (!nick || !el || p.nick == null) return false;
    var use = p.useGalleryNick === true || !String(p.nick).trim();
    el.setAttribute('data-dcapp-user', '1');
    if (writing && typeof window.writeNicknameSetting === 'function') window.writeNicknameSetting(use ? 'use' : 'off');
    if (!writing && typeof window.gallNicknameSetting === 'function') window.gallNicknameSetting(el, use ? 'use' : 'off');
    document.getElementById('use_gall_nickname').value = use ? '1' : '0';
    el.disabled = use;
    setField(el, use ? nick : p.nick);
    return true;
  }
  function anonHistoryKey(gid) {
    var section = location.pathname.split('/')[1];
    return (/^(mini|writemini)$/.test(section) ? 'mi$' : /^(person|writepr)$/.test(section) ? 'pr$' : '') + gid;
  }
  // 웹 댓글창에서 등록한 뒤 같은 페이지에 새로 열리는 답글 칸도 최신 값을 쓴다.
  function rememberWebNick(value) {
    if (nativeCmtOn() || typeof value !== 'string' || loginState() === 'in') return;
    var gid = anonGalleryId();
    if (!gid) return;
    var key = anonHistoryKey(gid), byGallery = cfg.anonG || (cfg.anonG = {});
    var nick = value.trim();
    if (nick && (byGallery[gid] || {}).nick) return;
    byGallery[key] = Object.assign({}, byGallery[key], { lastNick: nick });
    post('anon', { kind: 'postedNick', value: nick });
  }
  function fillAnon() {
    if (loginState() === 'in') return;     // 로그인 상태면 유동 닉네임을 채우지 않음 (채우면 로그인 댓글인데도 코드 입력이 뜸)
    var allF = anonFields();
    var a = cfg.anon || {};
    var gid = anonGalleryId(), byGallery = cfg.anonG || {}, ag = byGallery[gid] || {};
    var preferred = ag.nick || (byGallery[anonHistoryKey(gid)] || {}).lastNick;
    a = { nick: preferred || a.nick, pw: ag.pw || a.pw };
    allF.forEach(function (f) {
      // 비밀번호 칸이 없는 폼 = 로그인 상태(갤닉 'ㅇㅇ' 포함). 여기에 유동 닉네임을 채우면 갤닉이 꺼져 코드 입력이 뜸
      if (f.kind === 'nick') {
        var scope = f.el.closest('form') || document;
        var hasPw = allF.some(function (g) { return g.kind === 'pw' && scope.contains(g.el); });
        if (!hasPw) return;
        if (mobileGalleryNick() && /^(name|comment_nick.*)$/.test(f.el.id || f.el.name)) {
          if (preferred && !nativeCmtOn() && /^comment_nick/.test(f.el.id || f.el.name) &&
              f.el.getAttribute('data-dcapp-user') !== '1') {
            applyMobileNick(f.el, { nick: preferred, useGalleryNick: false }, false);
          }
          return;
        }
        if (scope.dataset && scope.dataset.galleryNick) {
          if (!preferred || nativeCmtOn()) return;
          scope.dataset.useGalleryNick = 'N';
        }
      }
      if (f.el.getAttribute('data-dcapp-user') === '1') return;     // 직접 입력한 칸
      if (f.el.getAttribute('data-dcapp-unlocking') === '1') return; // 지금 푸는 중
      var tries = +(f.el.getAttribute('data-dcapp-anon-tries') || 0);
      if (tries >= 4) return;
      var saved = f.kind === 'pw' ? a.pw : a.nick;
      if (!saved) return;
      var locked = f.el.disabled || f.el.readOnly;
      // PC: 디시가 숨기거나(갤닉 사용 중의 닉네임 칸) 잠근 칸은 건드리지 않음 — 등록할 때 앱이 디시 함수로 갤닉을 끄고 넣음
      if (location.hostname === 'gall.dcinside.com' && (locked || f.el.style.display === 'none')) return;
      var cur = f.el.value;
      if (!locked && cur === saved) return;
      // 잠기지 않은 칸에 이미 있는 값(디시가 기억해 둔 이전 닉네임·비밀번호)은 앱 설정으로 바꿈. 사람이 직접 친 칸은 위에서 이미 제외
      f.el.setAttribute('data-dcapp-anon-tries', String(tries + 1));
      if (locked) { unlockAndFill(f.el, saved); return; }
      setVal(f.el, saved);
      anonLog.push(f.kind + ' 빈 칸 채움');
    });
  }
  [500, 1500, 3000, 6000].forEach(function (ms) { setTimeout(function () { try { fillAnon(); } catch (e) {} }, ms); });

  /// 잠긴 유동 닉네임 칸 풀고 채우기: 디시 버튼(닉네임 지우기 → 닉네임 사용)을 차례로 눌러 보고,
  /// 그래도 잠겨 있으면 직접 잠금을 풂. 디시 처리가 늦을 수 있어서 잠깐씩 기다리며 확인
  var anonLog = [];
  function unlockAndFill(el, value) {
    var steps = [
      // 디시는 버튼 안쪽 span에 onclick(gallNicknameSetting(this,'off'))을 달아 둬서, 버튼이 아니라 그 span을 눌러야 함
      function () { var b = document.getElementById('delete_nickname_btn'); if (b) { (b.querySelector('[onclick]') || b).click(); return '갤닉 끄기'; } return null; },
      function () { el.disabled = false; el.readOnly = false; el.removeAttribute('disabled'); el.removeAttribute('readonly'); return '직접 해제'; }
    ];
    var i = 0, waited = 0;
    el.setAttribute('data-dcapp-unlocking', '1');
    function tick() {
      if (!el.disabled && !el.readOnly) {
        el.removeAttribute('data-dcapp-unlocking');
        setVal(el, value);
        anonLog.push('채움(' + (i ? '단계 ' + i : '바로') + ') → 값=' + (el.value === value ? '내 닉' : el.value));
        // 디시가 곧바로 다시 덮어쓰는지 확인
        setTimeout(function () { anonLog.push('0.5초 뒤 값=' + (el.value === value ? '내 닉' : el.value) + (el.disabled ? ' 비활성' : '')); }, 500);
        return;
      }
      if (waited >= 300 || waited === 0) {
        if (i >= steps.length) { el.removeAttribute('data-dcapp-unlocking'); anonLog.push('실패: 계속 잠김'); return; }
        var r = steps[i++]();
        anonLog.push('시도 ' + i + ': ' + (r || '버튼 없음'));
        waited = 0;
      }
      waited += 50;
      setTimeout(tick, 50);
    }
    tick();
  }

  var lastCmtPw = '';
  function savedAnonPw() {
    if (lastCmtPw) return lastCmtPw;
    var a = cfg.anon || {};
    var ag = (cfg.anonG || {})[anonGalleryId()];
    return (ag && ag.pw) || a.pw || '';
  }
  function isVisibleInput(el) {
    if (!el || !el.isConnected) return false;
    var cs = getComputedStyle(el);
    if (cs.display === 'none' || cs.visibility === 'hidden') return false;
    var r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0;
  }
  function fillCommentDeletePw() {
    var pw = savedAnonPw();
    if (!pw) return;
    document.querySelectorAll('#commentDel_pw, #pw_layer input[type="password"], .layer-center-popup input[type="password"]').forEach(function (el) {
      if (!isVisibleInput(el)) {
        el.removeAttribute('data-dcapp-del-filled');
        el.removeAttribute('data-dcapp-user');
        return;
      }
      if (el.getAttribute('data-dcapp-user') === '1') return;
      if (el.getAttribute('data-dcapp-del-filled') === '1' && el.value) return;
      setVal(el, pw);
      el.setAttribute('data-dcapp-del-filled', '1');
    });
  }
  document.addEventListener('click', function () {
    [100, 300, 700].forEach(function (ms) { setTimeout(function () { try { fillCommentDeletePw(); } catch (e) {} }, ms); });
  }, true);
  setInterval(function () { try { fillCommentDeletePw(); } catch (e) {} }, 600);

  var anonTimer = null;
  function onAnonInput(e) {
    if (!e.isTrusted) return;          // 사람이 직접 입력한 것만 기억 (사이트·앱이 채운 값은 저장 안 함)
    var t = e.target;
    if (!t || t.tagName !== 'INPUT') return;
    if (t.id === 'commentDel_pw' || (t.type === 'password' && t.closest && t.closest('#pw_layer, .layer-center-popup'))) {
      t.setAttribute('data-dcapp-user', '1');
      return;
    }
    var f = anonFields().filter(function (x) { return x.el === t; })[0];
    if (!f) return;
    f.el.setAttribute('data-dcapp-user', '1');
    if (f.kind !== 'pw') {
      // 직접 쓴 닉네임은 지정 닉네임과 글자가 같아도 일반 유동이다. 등록 성공 때만 기억한다.
      if (t.form && t.form.dataset.galleryNick) t.form.dataset.useGalleryNick = t.value.trim() ? 'N' : 'Y';
      return;
    }
    clearTimeout(anonTimer);
    anonTimer = setTimeout(function () { post('anon', { kind: f.kind, value: t.value }); }, 400);
  }
  document.addEventListener('input', onAnonInput, true);
  document.addEventListener('change', onAnonInput, true);

  // ---------- 갤러리 관리 내역 (사이트 상단을 숨겨서 'ⓘ 갤러리 정보' 창의 링크를 못 누르므로 대신 열기) ----------
  function manageLogLink() {
    return Array.prototype.filter.call(document.querySelectorAll('a, button'), function (x) {
      return /관리\s*내역/.test(txt(x));
    })[0] || null;
  }
  /// PC 화면: 디시의 소개 칸은 숨겨 둔 화면 안에 있어 눌러도 안 보임 → 내용을 읽어 앱 창으로 보여 줌 (글 화면에서는 목록을 받아 읽음)
  function pcGalleryInfo() {
    var id = new URL(location.href).searchParams.get('id');
    if (!id) return 'none';
    var sec = (location.pathname.match(/^\/(mgallery|mini|person)\//) || [])[1];
    var list = (sec ? '/' + sec : '') + '/board/lists/?id=' + encodeURIComponent(id);
    var here = document.querySelector('.minor_intro_box');
    var got = here ? Promise.resolve(document) : fetch(list, { credentials: 'include' })
      .then(function (r) { return r.text(); }).then(function (h) { return new DOMParser().parseFromString(h, 'text/html'); });
    return got.then(function (d) {
      var box = d.querySelector('.minor_intro_box');
      if (!box) return 'none';
      var clean = function (s) { return String(s || '').replace(/\s+/g, ' ').trim(); };
      var el = function (tag, cls, text) { var e = document.createElement(tag); if (cls) e.className = cls; if (text) e.textContent = text; return e; };
      var old = document.getElementById('dcapp-ginfo'); if (old) old.remove();
      var wrap = el('div'); wrap.id = 'dcapp-ginfo';
      var card = el('div', 'gi-card');
      var cover = box.querySelector('.mintro_imgbox .cover'), m = cover && /url\(["']?([^"')]+)/.exec(cover.getAttribute('style') || '');
      if (m) { var img = el('img'); img.src = m[1]; img.alt = ''; card.appendChild(img); }
      var head = d.querySelector('.page_head h2');
      card.appendChild(el('h3', '', clean(head && head.firstChild && head.firstChild.textContent).replace(/\s*(마이너|미니|인물)$/, '') || '갤러리 정보'));
      var intro = box.querySelector('.mintro_txt'); if (intro) card.appendChild(el('p', 'gi-intro', clean(intro.textContent)));
      var report = false;
      Array.prototype.forEach.call(box.querySelectorAll('.info_cont'), function (row) {
        if (row.querySelector('.btn_mngadmin_report')) { report = true; return; }
        var tit = row.querySelector('.tit'), cont = row.querySelector('.cont');
        if (!tit || !cont) return;
        var names = Array.prototype.map.call(cont.querySelectorAll('.mng_nick'), function (n) {
          var own = Array.prototype.filter.call(n.childNodes, function (x) { return x.nodeType === 3; }).map(function (x) { return x.textContent; }).join('');
          var uid = Array.prototype.filter.call(n.children, function (x) { return x.title; })[0];
          return clean(uid ? clean(own).replace(/[()\s]+$/, '').replace(/\($/, '') + '(' + uid.title + ')' : own);
        }).filter(Boolean);
        var line = el('div', 'gi-row');
        line.appendChild(el('b', '', clean(tit.textContent)));
        line.appendChild(el('span', '', names.length ? names.join(', ') : clean(cont.textContent)));
        card.appendChild(line);
      });
      if (report) {
        var mng = el('button', 'gi-btn', '갤러리 관리 내역'); mng.type = 'button';
        mng.addEventListener('click', function () { if (openManageLog() === 'open') wrap.remove(); });
        card.appendChild(mng);
      }
      var close = el('button', 'gi-btn', '닫기'); close.type = 'button';
      close.addEventListener('click', function () { wrap.remove(); });
      card.appendChild(close);
      wrap.appendChild(card);
      wrap.addEventListener('click', function (e) { if (e.target === wrap) wrap.remove(); });
      if (!document.getElementById('dcapp-ginfo-style')) {
        var st = el('style'); st.id = 'dcapp-ginfo-style';
        st.textContent = '#dcapp-ginfo{position:fixed;inset:0;z-index:2147483600;background:rgba(0,0,0,.4);display:flex;align-items:center;justify-content:center;padding:24px;box-sizing:border-box}' +
          '#dcapp-ginfo .gi-card{width:100%;max-width:420px;max-height:80vh;overflow-y:auto;background:#fff;color:#222;border-radius:16px;padding:18px;box-sizing:border-box;font-size:14px;line-height:1.5;text-align:left}' +
          '#dcapp-ginfo img{display:block;max-width:100%;max-height:160px;margin:0 auto 12px;border-radius:10px}' +
          '#dcapp-ginfo h3{margin:0 0 6px;font-size:17px}#dcapp-ginfo .gi-intro{margin:0 0 12px;color:#666}' +
          '#dcapp-ginfo .gi-row{display:flex;gap:12px;padding:8px 0;border-top:1px solid rgba(128,128,128,.2)}#dcapp-ginfo .gi-row b{flex:0 0 52px}#dcapp-ginfo .gi-row span{flex:1;word-break:break-all}' +
          '#dcapp-ginfo .gi-btn{display:block;width:100%;margin-top:10px;padding:12px;border:0;border-radius:12px;background:rgba(120,120,128,.14);color:#3b4890;font-size:15px;font-weight:600}' +
          'html.darkmode #dcapp-ginfo .gi-card{background:#1c1c1e;color:#f2f2f7}html.darkmode #dcapp-ginfo .gi-intro{color:#aeaeb2}html.darkmode #dcapp-ginfo .gi-btn{color:#a9b4f0}';
        document.head.appendChild(st);
      }
      document.body.appendChild(wrap);
      return 'ok';
    }).catch(function () { return 'none'; });
  }
  function openGalleryInfo() {
    if (location.hostname === 'gall.dcinside.com') return pcGalleryInfo();
    try { sessionStorage.removeItem('dcapp_suppress_gall_info'); } catch (e) {}
    var btn = document.querySelector('a.sp-mgallinfo, [onclick*="Mgallinfo"], [onclick*="gallinfo"], .btn-gall-info, .sp-info');
    if (btn) { try { btn.click(); return 'ok'; } catch (e) {} }
    if (typeof window.Mgallinfo === 'function') { try { window.Mgallinfo(); return 'ok'; } catch (e) {} }
    if (typeof window.mgall_popOpen === 'function') { try { window.mgall_popOpen(); return 'ok'; } catch (e) {} }
    return 'none';
  }
  function openManageLog() {
    if (location.hostname === 'gall.dcinside.com') {
      return window.__dcappOpenManageReport ? window.__dcappOpenManageReport() : 'none';
    }
    suppressGallInfoPop(5000);
    var a = manageLogLink();
    if (!a) return 'none';
    var closePop = function () {
      try { if (typeof window.mgall_popClose === 'function') window.mgall_popClose(); } catch (e) {}
      document.querySelectorAll('#minor_info_pop, #major_info_pop, .layer-center-popup[id*="info_pop"]').forEach(function (el) {
        el.style.setProperty('display', 'none', 'important');
      });
    };
    closePop();
    setTimeout(closePop, 100);
    setTimeout(closePop, 500);
    var h = a.getAttribute('href') || '';
    if (h && !/^\s*(#|javascript:)/i.test(h)) { location.href = a.href; return 'nav'; }
    var inner = a.querySelector('[onclick]');
    (inner || a).click();
    return 'clicked';
  }

  // ---------- 오른쪽 세로 버튼 막대가 댓글 '등록' 버튼을 가리지 않도록 등록 버튼을 왼쪽으로 비켜 둠 ----------
  function avoidFloatBar() {
    var on = false;   // 등록 버튼은 원래 자리(오른쪽)에 두기로 함 — 예전에 비켜 둔 것만 되돌림
    var form = document.getElementById('comment_write') || (document.getElementById('comment_memo') || {}).form;
    if (!form) return;
    Array.prototype.forEach.call(form.querySelectorAll('button, a, input[type="submit"], input[type="button"]'), function (b) {
      var isSubmit = b.type === 'submit' || /^\s*(등록|작성)\s*$/.test(txt(b) || b.value || '');
      if (!isSubmit) return;
      if (on && !b.hasAttribute('data-dcapp-avoid')) {
        b.setAttribute('data-dcapp-avoid', '1');
        b.style.setProperty('margin-right', '64px', 'important');
      } else if (!on && b.hasAttribute('data-dcapp-avoid')) {
        b.removeAttribute('data-dcapp-avoid');
        b.style.removeProperty('margin-right');
      }
    });
  }

  // ---------- 갤닉네임 안내 말풍선 숨기기 ("'해갤러'는 갤러리에서 권장하는 비회원 전용 갤닉네임입니다") ----------
  // 유동 닉네임을 채우려고 갤닉네임을 끌 때 디시가 띄우는 초록 말풍선
  function hideGallNickTip() {
    var RE = /비회원\s*전용\s*갤닉/;
    Array.prototype.forEach.call(document.querySelectorAll('div, p, span, section, aside'), function (el) {
      if (el.classList.contains('dcapp-hide') || !RE.test(txt(el)) || txt(el).length > 160) return;
      if (Array.prototype.some.call(el.children, function (c) { return RE.test(txt(c)); })) return;   // 가장 안쪽 것만
      // 말풍선 상자(닫기 X 포함)까지 넓히되, 입력칸이 든 댓글 폼 전체는 넘지 않게
      var box = el;
      while (box.parentElement && box.parentElement !== document.body &&
             RE.test(txt(box.parentElement)) && txt(box.parentElement).length <= 160 &&
             !box.parentElement.querySelector('input, textarea')) {
        box = box.parentElement;
      }
      box.classList.add('dcapp-hide');
    });
  }

  function clearSelection() {
    try {
      var sel = window.getSelection();
      if (sel && sel.rangeCount) sel.removeAllRanges();
    } catch (e) {}
  }

  // ---------- 광고 자리 숨기기 (광고 서버 요청은 앱이 따로 막음 → 남은 빈 칸·광고 틀을 가림) ----------
  var AD_SELECTORS = [
    'ins.adsbygoogle', '[id^="div-gpt-ad"]', '[id^="google_ads"]', 'iframe[src*="doubleclick"]', 'iframe[src*="googlesyndication"]',
    '[class^="dable"]', '[class*=" dable"]', '[id^="dable"]', '[id^="mobon"]', '[class*="mobon"]', '[id*="adfit"]', '[class*="adfit"]',
    "li:has(> a[href*='ads.dcinside.com'])", "a[href*='addc.dcinside.com']", "a[href*='ads.dcinside.com']",
    '.ad-view', '.adv-area', '.ad_box', '.ad-box', '.adbox', '.banner_m', '.powerlink', '[class*="power-link"]',
    // 디시 모바일에서 확인한 것: 파워링크 광고 줄, 글 목록 맨 위 설문·AD 줄, 하단 '앱 다운로드' 배너, 상단 빈 검색 칸
    'li.adv-inner', '.adv-group', '.pwlink', 'li:not(.notice):has(> .detail-top-lnk)', '#app_down_pop', '.layer-bottom-popup',
    '.outside-search-box',
    // 글 본문 아래 'AD | 더 알아보기' 광고 칸 (회색 띠째로)
    '[class*="adv-group"]', '[id^="rtbx-ad"]', '[id*="rtbx"]', '[class*="rtbx"]'
  ];
  /// 글 목록 맨 위의 'AD' / '설문' 줄 (선택자로 못 잡는 경우 글자로)
  function hideListPromos() {
    if (cfg.adBlock === false) return;
    document.querySelectorAll('ul.gall-detail-lst > li:not(.app-info-ban):not(.dcapp-pg-sep)').forEach(function (li) {
      if (/^(AD|설문)\s/.test(txt(li))) li.classList.add('dcapp-pinned-off');
    });
    // 광고 칸을 감싼 회색 띠: 광고 말고 다른 내용이 없을 때만 같이 숨김
    document.querySelectorAll('.adv-groupin, [id^="rtbx-ad"]').forEach(function (ad) {
      var box = ad.parentElement;
      for (var i = 0; i < 3 && box && box !== document.body; i++) {
        // 글 본문 칸·글 영역은 절대 숨기지 않음 (사진만 있는 글은 글자가 없어서 빈 칸처럼 보임)
        if (box.matches('.thum-txt, .thum-txtin, .gall-thum-btm, .gall-thum-btm-inner, section, article') ||
            box.querySelector('.thum-txtin, .thum-txt')) break;
        var other = Array.prototype.some.call(box.children, function (c) {
          return !c.contains(ad) && c.offsetHeight > 0 && (txt(c) !== '' || !!c.querySelector('img, video, iframe') || /^(IMG|VIDEO|IFRAME)$/.test(c.tagName));
        });
        if (other || box.querySelector('textarea, .comment, .gallview-tit-box, .btn-list, .gall-detail-lst')) break;
        box.classList.add('dcapp-hide');
        box = box.parentElement;
      }
    });
  }
  /// 글 목록: 오른쪽 회색 칸의 댓글 수를 없애고 제목 옆에 파란 [댓글수]로
  /// 댓글 수 아이콘(말풍선, 선 모양). 행 오른쪽 캡슐의 .ct 앞에 한 번만 넣음
  var CMT_ICON = '<svg class="dcapp-cmt-ico" viewBox="0 0 24 24" aria-hidden="true"><path d="M4 4h16a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H9l-5 4v-4H4a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2z" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round"/></svg>';
  /// 보이스 댓글 아이콘(마이크, 선 모양). 행 오른쪽 캡슐의 .vo 앞에 한 번만 넣음 (디시 스프라이트 대신)
  var VOC_ICON = '<svg class="dcapp-voc-ico" viewBox="0 0 24 24" aria-hidden="true"><rect x="9" y="2" width="6" height="11" rx="3" fill="none" stroke="currentColor" stroke-width="2"/><path d="M5 10v1a7 7 0 0 0 14 0v-1M12 18v4M8 22h8" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  function listCommentCount() {
    document.querySelectorAll('ul.gall-detail-lst > li:not(.app-info-ban):not(.dcapp-pg-sep)').forEach(function (li) {
      var ct = li.querySelector('.ct');
      if (!ct) return;
      var box = ct.closest('a.rt') || ct.closest('.rt') || ct;
      var title = li.querySelector('.subjectin') || li.querySelector('.subject-add') || li.querySelector('.subject');
      if (!title) return;
      var n = (ct.textContent || '').replace(/[^0-9]/g, '');
      // 썸네일 목록·댓글 검색 목록·글 아래 목록은 예전처럼 제목 뒤 [n]으로 표시
      if (li.closest('ul.gall-detail-lst.thum, ul.gall-detail-lst.sch-comment, #view_next')) {
        var tag0 = li.querySelector('.dcapp-cmt');
        if (n && n !== '0') {
          if (!tag0) { tag0 = document.createElement('span'); tag0.className = 'dcapp-cmt'; title.parentNode.insertBefore(tag0, title.nextSibling); }
          if (tag0.textContent !== '[' + n + ']') tag0.textContent = '[' + n + ']';
        } else if (tag0) tag0.parentNode.removeChild(tag0);
        box.classList.add('dcapp-hide');
        return;
      }
      // 일반 글 목록: 행 오른쪽 캡슐(아이콘 + 숫자). 제목 뒤 [n]은 두지 않음
      var oldTag = li.querySelector('.dcapp-cmt');
      if (oldTag) oldTag.parentNode.removeChild(oldTag);
      box.classList.remove('dcapp-hide');
      box.classList.add('dcapp-cmtbadge');
      box.classList.toggle('dcapp-cmt-zero', !n || n === '0');
      if (!ct.querySelector('svg.dcapp-cmt-ico')) ct.insertAdjacentHTML('afterbegin', CMT_ICON);
      var vo = box.querySelector(':scope > .vo');
      if (vo && !vo.querySelector('svg.dcapp-voc-ico')) vo.insertAdjacentHTML('afterbegin', VOC_ICON);
    });
  }
  function adBlockCSS() {
    var st = document.getElementById('dcapp-adblock');
    if (cfg.adBlock === false) { if (st) st.parentNode.removeChild(st); return; }
    if (st) return;
    st = document.createElement('style');
    st.id = 'dcapp-adblock';
    st.textContent = AD_SELECTORS.map(function (s) { return s + '{display:none!important}'; }).join('\n');
    (document.head || document.documentElement).appendChild(st);
  }
  // 원격 필터(애드가드 디시 필터)의 숨김 규칙: 앱이 골라 보낸 cfg.adFilterCSS (한 줄에 규칙 하나). 광고차단이 꺼지면 뺌
  // 글·목록·댓글·입력 영역을 잡는 규칙은 지금 페이지에서 확인해 빼고 넣음 (새 필터가 와도 글이 가려지지 않게)
  var AD_FILTER_KEEP = 'ul.gall-detail-lst,#comment_box,.thum-txt,.gallview-tit-box,#pagination_div,#textbox,.note-editable,#subject,#view_btn_area,.btm-btns-both,.reco-icon-lst,#dcapp-headbar,#dcapp-pgwrap,#dcapp-pgbar,form,textarea,input,article';
  function adFilterCSS() {
    var css = cfg.adBlock === false ? '' : String(cfg.adFilterCSS || '');
    var st = document.getElementById('dcapp-adfilter');
    if (!css) { if (st) st.parentNode.removeChild(st); return; }
    if (!document.body || (st && st.__dcappSrc === css)) return;
    var keep = [];
    css.split('\n').forEach(function (rule) {
      if (!rule) return;
      var sel = rule.replace(/\{display:none!important\}$/, '');
      try {
        var hit = false;
        document.querySelectorAll(sel).forEach(function (el) {
          if (el.matches(AD_FILTER_KEEP) || el.querySelector(AD_FILTER_KEEP)) hit = true;
        });
        if (!hit) keep.push(rule);
      } catch (e) {}
    });
    if (!st) {
      st = document.createElement('style');
      st.id = 'dcapp-adfilter';
      (document.head || document.documentElement).appendChild(st);
    }
    st.textContent = keep.join('\n');
    st.__dcappSrc = css;
  }

  // ---------- 글 아래 수정·삭제 버튼 (본인 글 / 유동 글에만 디시가 보여 줌) → 개추/비추 줄에 앱 버튼으로 ----------
  function postActionButton(kind) {
    // PC 화면을 옮긴 버튼(PCMirror)은 onclick 대신 data-post-act 표시
    return document.querySelector('#view_btn_area button[onclick*="' + (kind === 'delete' ? 'board_delete' : 'board_modify') + '"], #view_btn_area button[data-post-act="' + kind + '"]');
  }
  function reportPost() {
    var b = document.querySelector('.reco-icon-lst .sp-report');
    if (!b) return 'none';
    b.click();
    return 'clicked';
  }
  // ---------- 댓글 입력 칸: 줄이 늘면 같이 커지고, 10줄을 넘으면 스크롤 ----------
  function fitCommentBox(el) {
    if (!el || el.id !== 'comment_memo') return;
    var cs = getComputedStyle(el);
    var lh = parseFloat(cs.lineHeight) || 20;
    var pad = (parseFloat(cs.paddingTop) || 0) + (parseFloat(cs.paddingBottom) || 0);
    var maxH = lh * 10 + pad;
    el.style.height = 'auto';
    var h = Math.max(parseFloat(cs.minHeight) || 0, Math.min(el.scrollHeight, maxH));
    el.style.height = h + 'px';
    el.style.overflowY = el.scrollHeight > maxH + 1 ? 'auto' : 'hidden';
  }
  document.addEventListener('input', function (e) { try { fitCommentBox(e.target); } catch (err) {} }, true);

  // ---------- 댓글 헤더: '댓글 입력' 버튼 (누르면 댓글 입력창으로) ----------
  // 댓글 입력 버튼은 document에서 한 번만 받음 (헤더가 다시 그려져도 계속 동작)
  var cmtInputBound = false;
  function focusCommentInput() {
    var ta = document.getElementById('comment_memo');
    if (!ta) return;
    if (nativeCmtOn()) { composeFor(ta); return; }
    // 댓글창이 아래 고정(dock)돼 있으면 위치 이동 없이 포커스만
    if (!ta.closest('.dcapp-docked')) ta.scrollIntoView({ block: 'center' });
    ta.focus();
    if (document.activeElement !== ta) { ta.blur(); ta.focus(); }
  }
  // 화면에 보이는 댓글 머리글 (디시가 다시 그리면 옛 머리글이 남아 있을 수 있어서 보이는 것을 고름)
  function commentHeader() {
    var hs = document.querySelectorAll('#comment_box .all-comment-tit');
    if (!hs.length) hs = Array.prototype.filter.call(document.querySelectorAll('.all-comment-tit'), function (h) { return !h.closest('[id^="img_comment_div"]'); });
    for (var i = 0; i < hs.length; i++) {
      if (hs[i].querySelector('.tit-box') && hs[i].getBoundingClientRect().height > 0) return hs[i];
    }
    return hs.length ? hs[0] : null;
  }
  function buildCommentInputBtn() {
    if (!cmtInputBound) {
      cmtInputBound = true;
      document.addEventListener('click', function (e) {
        var btn = e.target && e.target.closest ? e.target.closest('.dcapp-cmtin') : null;
        if (!btn) return;
        e.preventDefault();
        e.stopPropagation();
        focusCommentInput();
      }, true);
    }
    var hdr = commentHeader();
    var tb = hdr && hdr.querySelector('.tit-box');
    if (!tb) return;
    document.querySelectorAll('.dcapp-cmtin').forEach(function (x) { if (!hdr.contains(x)) x.parentNode.removeChild(x); });
    if (hdr.querySelector('.dcapp-cmtin')) return;
    var b = document.createElement('button');
    b.type = 'button';
    b.className = 'dcapp-cmtin';
    b.textContent = '댓글 입력';
    tb.parentNode.insertBefore(b, tb.nextSibling);
  }

  // ---------- 댓글 정렬: 등록순 / 최신순 / 답글순을 체크 버튼으로 (기본 등록순, 선택은 파란색) ----------
  var SORT_ITEMS = [['default', '등록순'], ['new', '최신순'], ['reply', '답글순']];
  var SORT_CHECK = '<svg viewBox="0 0 16 16"><path d="M3 8.4l3.2 3.2L13 4.6" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  function rebuildCommentHeader() {
    try { buildCommentSort(); buildCommentInputBtn(); } catch (e) {}
  }
  // 듀오 안전 영역 막이 정렬 버튼 위에 있으면, 탭이 막(html 요소)에 떨어져 click의 대상이 html이 됨.
  // 그때 좌표가 정렬 버튼 안이면 그 버튼을 눌러 줌. 버튼을 직접 누른 경우(대상이 버튼)에는 아무것도 하지 않아 중복 호출이 없음
  function installSortTapGuard() {
    if (window.__dcappSortGuard) return;
    window.__dcappSortGuard = true;
    document.addEventListener('click', function (e) {
      var de = document.documentElement;
      if (e.target !== de && e.target !== document) return;
      if (!/(^|\s)dcapp-duo(col|flip)(\s|$)/.test(de.className || '')) return;
      var btns = document.querySelectorAll('.dcapp-sort button');
      for (var i = 0; i < btns.length; i++) {
        var r = btns[i].getBoundingClientRect();
        if (e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom) {
          e.preventDefault();
          e.stopPropagation();
          btns[i].click();
          return;
        }
      }
    }, true);
  }
  function buildCommentSort() {
    installSortTapGuard();
    var hdr = commentHeader();
    var sel = hdr && hdr.querySelector('select.sel');
    var rt = hdr && hdr.querySelector('.rt');
    if (!sel || !rt) return;
    document.querySelectorAll('.dcapp-sort').forEach(function (x) { if (!rt.contains(x)) x.parentNode.removeChild(x); });
    var box = rt.querySelector('.dcapp-sort');
    if (!box) {
      box = document.createElement('div');
      box.className = 'dcapp-sort';
      SORT_ITEMS.forEach(function (it) {
        var b = document.createElement('button');
        b.type = 'button';
        b.setAttribute('data-v', it[0]);
        b.innerHTML = '<span class="dcapp-sort-ic"></span>' + it[1];
        b.addEventListener('click', function () {
          // 머리글이 다시 그려졌을 수 있으니 누른 순간의 정렬 select를 찾아서 바꿈 (만들 때의 select는 옛것일 수 있음)
          var cur = commentHeader();
          var live = cur && cur.querySelector('select.sel');
          if (!live) return;
          live.value = it[0];
          live.dispatchEvent(new Event('change', { bubbles: true }));
          // 디시가 댓글 머리글을 새로 그린 뒤에도 버튼이 남도록, 조금 뒤에 몇 번 더 다시 만듦
          [0, 300, 1000].forEach(function (ms) { setTimeout(rebuildCommentHeader, ms); });
        });
        box.appendChild(b);
      });
      rt.appendChild(box);
    }
    box.querySelectorAll('button').forEach(function (b) {
      var on = sel.value === b.getAttribute('data-v');
      b.classList.toggle('on', on);
      var ic = b.querySelector('.dcapp-sort-ic');
      if (ic.getAttribute('data-k') !== SORT_CHECK) { ic.setAttribute('data-k', SORT_CHECK); ic.innerHTML = SORT_CHECK; }
    });
  }

  // ---------- 글 아래 목록: 다음글 1개 · 이전글 1개만 보이고 나머지는 '글목록 더보기'로 접기 ----------
  var POST_RE = /\/(board|mini|person)\/([^\/]+)\/(\d+)/;
  function listCacheKey(gid) { return 'dcapp-list:' + gid; }
  // 글목록 화면을 볼 때 그 갤러리의 글번호·제목을 기억 (다음글 찾기용)
  function cacheListIds() {
    if (POST_RE.test(location.pathname)) return;
    var gid = currentGalleryId();
    if (!gid) return;
    var items = [];
    document.querySelectorAll('ul.gall-detail-lst:not(#view_next) > li a.lt').forEach(function (a) {
      var m = (a.getAttribute('href') || '').match(POST_RE);
      if (m && m[2] === gid) items.push({ no: parseInt(m[3], 10), t: txt(a.querySelector('.subjectin') || a) });
    });
    if (!items.length) return;
    var json = JSON.stringify(items.slice(0, 60));
    try { if (sessionStorage.getItem(listCacheKey(gid)) !== json) sessionStorage.setItem(listCacheKey(gid), json); } catch (e) {}
  }
  function buildNextPrev() {
    var vn = document.getElementById('view_next');
    var m = location.pathname.match(POST_RE);
    if (!vn || !m) return;
    var kind = m[1], gid = m[2], no = parseInt(m[3], 10);
    var lis = vn.querySelectorAll(':scope > li:not(.dcapp-more-li)');
    // 원본 '더보기'로 뒤늦게 추가된 행도 접기와 분할 전환을 따라간다.
    lis.forEach(function (li, i) { li.classList.toggle('dcapp-fold', i > 0); });
    if (lis.length && (lis.length > 1 || document.getElementById('viewlistMore')) && !vn.querySelector('.dcapp-more-li')) {
      var more = document.createElement('li');
      more.className = 'dcapp-more-li';
      var btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'dcapp-more-btn';
      btn.textContent = '글목록 더보기';
      btn.addEventListener('click', function (e) {
        e.preventDefault();
        var open = vn.classList.toggle('dcapp-more-open');
        btn.textContent = open ? '접기' : '글목록 더보기';
      });
      more.appendChild(btn);
      lis[0].parentNode.insertBefore(more, lis[1] || null);
    }
    var row = document.getElementById('dcapp-nextrow');
    if (!row) {
      row = document.createElement('div');
      row.id = 'dcapp-nextrow';
      vn.parentNode.insertBefore(row, vn);
    }
    var cached = null;
    try { cached = JSON.parse(sessionStorage.getItem(listCacheKey(gid)) || 'null'); } catch (e) {}
    var newer = null;
    if (cached) cached.forEach(function (x) { if (x.no > no && (!newer || x.no < newer.no)) newer = x; });
    // 내용이 같으면 DOM을 건드리지 않음 — 매번 다시 그리면 변화 감지(MutationObserver)가 apply를 또 불러서 무한 반복되고, 그 사이 댓글 탭이 씹힘
    var key = !cached ? '' : kind + '/' + gid + '/' + (newer ? newer.no + ':' + newer.t : '-');
    if (row.getAttribute('data-k') === key) return;
    row.setAttribute('data-k', key);
    if (!cached) { row.style.display = 'none'; return; }   // 목록을 본 기록이 없으면 숨김
    row.style.display = '';
    row.textContent = '';
    var label = document.createElement('span');
    label.className = 'dcapp-nlabel';
    label.textContent = '다음글';
    row.appendChild(label);
    if (newer) {
      var a = document.createElement('a');
      a.href = 'https://m.dcinside.com/' + kind + '/' + gid + '/' + newer.no;
      a.textContent = newer.t;
      row.appendChild(a);
    } else {
      var none = document.createElement('span');
      none.className = 'dcapp-none';
      none.textContent = '다음 글 없음';
      row.appendChild(none);
    }
  }

  // 디시가 글 아래에 두는 '목록보기' 버튼
  function listButton() {
    var area = document.querySelector('.gall-thum-btm') || document;
    var c = area.querySelectorAll('button, a');
    for (var i = 0; i < c.length; i++) if (txt(c[i]) === '목록보기') return c[i];
    return null;
  }
  function postAction(kind) {
    if (kind === 'list' && cfg.splitDetail) { post('gotolist', {}); return true; }   // 분할 화면 오른쪽: 이 화면이 아니라 왼쪽 목록을 이 갤러리 목록으로
    if (kind === 'list') { var lb = listButton(); if (!lb) return false; lb.click(); return true; }
    var b = postActionButton(kind);
    if (!b) return false;
    b.click();
    return true;
  }

  // ---------- 자동메모: 글 목록에서 메모가 없는 로그인 계정을 아이디로 메모 요청 (유동은 제외) ----------
  var autoMemoSeen = {}, autoMemoQueue = [], autoMemoTimer = null;
  function queueAutoMemo(id, gid) {
    var key = gid + '|' + id;
    if (autoMemoSeen[key]) return;
    autoMemoSeen[key] = true;
    autoMemoQueue.push({ id: id, g: gid });
    if (autoMemoTimer) return;
    autoMemoTimer = setTimeout(function () {
      autoMemoTimer = null;
      var items = autoMemoQueue; autoMemoQueue = [];
      if (items.length) post('automemo', { items: items });
    }, 300);
  }

  // ---------- 글 제목 블록 · 개념/비추 버튼 개편 (글 화면) ----------
  function icon24(inner) {
    return '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round">' + inner + '</svg>';
  }
  var ICON_STAR = icon24('<path d="M12 3.6l2.6 5.4 5.9.8-4.3 4.1 1.1 5.9L12 16.9l-5.3 2.8 1.1-5.9-4.3-4.1 5.9-.8z"/>');
  var ICON_X = icon24('<path d="M5 5l14 14M19 5L5 19"/>');
  var ICON_CMT = icon24('<path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/>');
  var ICON_BEST = icon24('<circle cx="12" cy="12" r="9.2"/><path d="M10 7.6h2.7a2 2 0 0 1 0 4H10zM10 11.6h3.2a2.2 2.2 0 0 1 0 4.4H10z"/>');
  var ICON_PUM = icon24('<path d="M17 2l4 4-4 4M3 11V9a3 3 0 0 1 3-3h15M7 22l-4-4 4-4M21 13v2a3 3 0 0 1-3 3H3"/>');
  var ICON_REPORT = icon24('<path d="M5 21V4M5 4h13l-2.5 4.5L18 13H5"/>');
  function textOf(sel) { var el = document.querySelector(sel); return el ? el.textContent.trim() : ''; }

  function buildArticleHead() {
    var h = articleHead();
    if (!h) return;
    var btm = h.querySelector('.btm'), stat = document.querySelector('.gall-thum-btm-inner > ul.ginfo2');
    if (!btm || !stat) return;
    var ul = btm.querySelector('ul.ginfo2'), rt = btm.querySelector('.rt');
    if (!ul) return;
    if (!rt) { rt = document.createElement('div'); rt.className = 'rt'; btm.appendChild(rt); }
    // 닉네임 아래 한 줄: 조회수 | 추천 | 작성일
    var lis = Array.prototype.filter.call(ul.children, function (c) { return c.tagName === 'LI' && !c.classList.contains('dcapp-meta'); });
    var dateLi = lis[1];
    if (dateLi && !dateLi.classList.contains('dcapp-datehide')) dateLi.classList.add('dcapp-datehide');
    var parts = [];
    for (var i = 0; i < 2; i++) { if (stat.children[i]) parts.push(txt(stat.children[i])); }
    if (dateLi) parts.push(txt(dateLi));
    var key = parts.join('\n');
    var meta = ul.querySelector('.dcapp-meta');
    if (!meta) { meta = document.createElement('li'); meta.className = 'dcapp-meta'; ul.appendChild(meta); }
    if (meta.getAttribute('data-k') !== key) {
      meta.setAttribute('data-k', key);
      meta.textContent = '';
      parts.forEach(function (p, n) {
        if (n) meta.appendChild(document.createElement('i'));
        meta.appendChild(document.createTextNode(p));
      });
    }
    // 오른쪽: 댓글 수 칸 (누르면 댓글창 맨 위로)
    var cnt = textOf('.btn-commentgo .point-red') || '0';
    var cb = rt.querySelector('.dcapp-cmtbox');
    if (!cb) {
      cb = document.createElement('button');
      cb.type = 'button';
      cb.className = 'dcapp-cmtbox';
      cb.addEventListener('click', function (e) { e.preventDefault(); e.stopPropagation(); scrollToComments(); });
      rt.appendChild(cb);
    }
    if (cb.getAttribute('data-k') !== cnt) {
      cb.setAttribute('data-k', cnt);
      cb.innerHTML = ICON_CMT + '<span>' + cnt + '</span>';
    }
    // 모바일/PC 표시 아이콘: 제목 옆 대신 댓글 수 버튼 왼쪽으로 옮김
    h.querySelectorAll('.tit .sp-icon').forEach(function (ic) {
      ic.classList.add('dcapp-titicon');
      if (ic.parentNode !== rt) rt.insertBefore(ic, cb);
    });
  }

  /// 추천·비추천 누르기 (디시 버튼을 대신 누름). 코드 칸이 있는데 비어 있으면 누르지 않고 코드 상자를 펼쳐 입력칸에 포커스
  /// (빈 코드로 누르면 디시가 코드를 또 요구해 상자가 쌓임). 코드를 넣었거나 코드가 필요 없으면 디시 버튼을 누름
  /// 코드 확인 버튼 문구: 마지막으로 누른 추천·비추천에 맞춤
  function setVoteOkText() {
    var ok = document.querySelector('.dcapp-vcode-ok');
    var t = '입력한 코드로 ' + (voteLast === 'down' ? '비추천' : '추천');
    if (ok && ok.textContent !== t) ok.textContent = t;
  }

  /// 추천·비추천이 '다시 시도' 안내로 실패하면(디시가 429면 "잠시 후 다시 시도해 주세요.", 그 밖의 오류는 "다시 시도해 주세요.",
  /// 서버가 주는 "잠시 뒤/다음에 다시 시도…" 등) 알림창 없이 자동으로 다시 누름. 점점 길어지는 간격(백오프)으로 최대 RECOM_MAX회.
  ///  - 429류("잠시 후/뒤"): 페이지는 그대로 두고 간격을 두었다가 같은 버튼을 다시 누름 (새로고침은 요청만 더 늘려 제한을 키움)
  ///  - 그 밖: 간격 뒤 새로고침해서 토큰·쿠키를 새로 받은 뒤 다시 누름
  /// 멈추는 경우: 숫자가 바뀌어 성공 · 보안문자 상자가 필요 · 이미 추천 등 다른 안내 · 다른 글로 이동 · 최대 횟수. 진행 중에는 화면 아래에 상태를 띄움
  /// 상태는 세션 저장소에 두어 새로고침을 넘김. 알림은 페이지 안에서 가로채므로 앱 쪽 알림 처리는 바뀌지 않음
  var RECOM_KEY = 'dcapp-recom-retry', RECOM_MAX = 12, RECOM_TTL = 30000;
  var recomKindNow = null, recomKindTimer = null, recomRetryScheduled = false, recomTimer = null;
  function markRecomAttempt(kind) {
    recomKindNow = kind;
    clearTimeout(recomKindTimer);
    // 디시 요청은 동기라 알림은 누른 직후에 오지만, 느린 망에서도 놓치지 않게 넉넉히
    recomKindTimer = setTimeout(function () { recomKindNow = null; }, 20000);
  }
  var origAlert = window.alert;
  window.alert = function (msg) {
    // jQuery를 아직 못 붙인 시점에도 등록 안내창이 뜨면 원본 화면 전환을 취소한다.
    if (pcRevealTimer) pcDismissRejectedSubmit(msg);
    var m = typeof msg === 'string' ? msg : '';
    if (recomKindNow && /다시\s*시도/.test(m) && !/로그인|코드|비밀번호|등록/.test(m)) {
      var k = recomKindNow;
      recomKindNow = null;
      clearTimeout(recomKindTimer);
      scheduleRecomRetry(k, /잠시\s*(후|뒤)/.test(m) || /429|Too Many/i.test(m));
      return;
    }
    if (typeof autoMoreState !== 'undefined' && autoMoreState.calling) autoMoreState.stopped = true;
    return origAlert.apply(window, arguments);
  };
  function recomState() {
    try { return JSON.parse(sessionStorage.getItem(RECOM_KEY) || 'null'); } catch (e) { return null; }
  }
  function recomClear() {
    try { sessionStorage.removeItem(RECOM_KEY); } catch (e) {}
    clearTimeout(recomTimer);
    var st = document.getElementById('dcapp-recom-st');
    if (st && st.parentNode) st.parentNode.removeChild(st);
  }
  /// 재시도 상태 알림 (화면 아래 가운데, 터치는 통과). text가 없으면 지움
  function recomStatus(text) {
    var st = document.getElementById('dcapp-recom-st');
    if (!text) { if (st && st.parentNode) st.parentNode.removeChild(st); return; }
    if (!st) {
      st = document.createElement('div');
      st.id = 'dcapp-recom-st';
      st.style.cssText = 'position:fixed;left:50%;bottom:96px;transform:translateX(-50%);z-index:2147483000;max-width:80vw;padding:8px 16px;border-radius:999px;background:rgba(40,44,70,.92);color:#fff;font-size:13px;font-weight:600;line-height:1.3;white-space:nowrap;pointer-events:none;box-shadow:0 2px 8px rgba(0,0,0,.25)';
      (document.body || document.documentElement).appendChild(st);
    }
    if (st.textContent !== text) st.textContent = text;
  }
  /// n번째 재시도까지 기다릴 시간(ms): 0.6초에서 시작해 1.6배씩 늘다 8초에서 멈추고, 요청이 몰리지 않게 0~0.4초를 더함
  function recomDelay(n) { return Math.min(8000, Math.round(600 * Math.pow(1.6, Math.max(0, n - 1)))) + Math.round(Math.random() * 400); }
  function scheduleRecomRetry(kind, soft) {
    recomRetryScheduled = true;
    var st = recomState();
    var n = st && st.url === location.href ? (st.n || 0) : 0;
    if (n >= RECOM_MAX) {
      recomClear();
      recomRetryScheduled = false;
      origAlert.call(window, '요청이 몰려 추천이 계속 실패해 자동 재시도를 멈췄어요 (' + RECOM_MAX + '회). 잠시 뒤 다시 눌러 주세요.');
      return;
    }
    n += 1;
    try { sessionStorage.setItem(RECOM_KEY, JSON.stringify({ kind: kind, n: n, url: location.href, t: Date.now() })); } catch (e) {}
    var wait = recomDelay(n);
    recomStatus((kind === 'down' ? '비추천' : '추천') + ' 다시 시도 중… (' + n + '/' + RECOM_MAX + ')');
    clearTimeout(recomTimer);
    recomTimer = setTimeout(function () {
      if (soft) recomPress(kind); else location.reload();
    }, wait);
  }
  /// 같은 버튼을 다시 누름. 누른 뒤 알림이 안 와서 다시 예약되지 않으면 성공으로 보고 상태를 지움
  function recomPress(kind) {
    var down = kind === 'down';
    var btn = document.getElementById(down ? 'nonrecommend_join' : 'recommend_join');
    if (!btn || document.getElementById('recom_join_box') || document.getElementById('captcha_codeF') || document.getElementById('captcha_codeR')) { recomClear(); return; }
    recomRetryScheduled = false;
    markRecomAttempt(kind);
    btn.click();
    setTimeout(function () { if (!recomRetryScheduled) recomClear(); }, 1500);
  }
  function runRecomRetry() {
    var st = recomState();
    if (!st) return;
    if (st.url !== location.href || Date.now() - (st.t || 0) > RECOM_TTL) { recomClear(); return; }
    recomStatus((st.kind === 'down' ? '비추천' : '추천') + ' 다시 시도 중… (' + (st.n || 1) + '/' + RECOM_MAX + ')');
    recomPress(st.kind === 'down' ? 'down' : 'up');
  }
  if (document.readyState === 'complete') setTimeout(runRecomRetry, 200);
  else window.addEventListener('load', function () { setTimeout(runRecomRetry, 200); });

  var lastVotePress = 0;
  function voteAction(key) {
    var map = { up: '#recommend_join', down: '#nonrecommend_join', best: '.reco-icon-lst .sp-bestchucon', pum: '.reco-icon-lst .sp-crosspost', report: '.reco-icon-lst .sp-report' };
    var area = document.querySelector('.reco-area');
    if (key === 'up' || key === 'down') {
      // 자동 재시도 대기 중이거나 방금 눌렀으면 무시 (연타·중복 요청이 디시의 요청 제한(429)을 부름)
      if (recomRetryScheduled || Date.now() - lastVotePress < 900) return 'busy';
      lastVotePress = Date.now();
      voteLast = key;
      setVoteOkText();
      var input = document.getElementById('captcha_codeF') || document.getElementById('captcha_codeR');
      if (input && !input.value.trim()) {
        if (area) area.classList.add('dcapp-codeopen');
        try { input.focus(); input.scrollIntoView({ block: 'center' }); } catch (e) {}
        return 'code';
      }
      voteWait = { key: key, before: textOf(key === 'up' ? '#recomm_btn' : '#nonrecomm_btn') };
      if (input && area) area.classList.add('dcapp-codeopen');     // 제출하는 동안 상자를 보여 줌 (성공하면 접힘)
    }
    // 앱이 대신 보냄: 글을 옮기거나 목록으로 나가도 끝까지 시도 (429·'다시 시도'는 앱이 간격을 늘려 재시도)
    if ((key === 'up' || key === 'down') && cfg.bgVote === true && !isPCPage()) {
      var capEl = document.getElementById('captcha_codeR') || document.getElementById('captcha_codeF');
      var ranEl = document.getElementById('rand_codeR') || document.getElementById('rand_codeF');
      var bodyParts = ['type=' + (key === 'down' ? 'nonrecommend_join' : 'recommend_join'),
        'id=' + encodeURIComponent((document.getElementById('id') || {}).value || ''),
        'no=' + encodeURIComponent((document.getElementById('no') || {}).value || '')];
      if (capEl) bodyParts.push('captcha_code=' + encodeURIComponent(capEl.value || ''));
      if (ranEl) bodyParts.push('rand_code=' + encodeURIComponent(ranEl.value || ''));
      var meta = document.querySelector('meta[name="csrf-token"]');
      post('vote', { kind: key === 'down' ? 'nonrecommend_join' : 'recommend_join', body: bodyParts.join('&'),
                     csrf: meta ? meta.getAttribute('content') || '' : '', page: location.href, ua: navigator.userAgent });
      return 'sent';
    }
    var el = map[key] ? document.querySelector(map[key]) : null;
    if (el) { if (key === 'up' || key === 'down') markRecomAttempt(key); el.click(); }
    if (key === 'up' || key === 'down') syncVoteCode();
    return el ? 'clicked' : 'none';
  }

  /// 앱이 보낸 추천·비추천의 결과를 화면에 반영 (디시 페이지 스크립트가 성공했을 때 하는 일과 같게). 이 페이지가 그 글이 아니면 false
  function nativeVoteDone(p) {
    if (!p || p.page !== location.href) return false;
    var down = p.kind === 'nonrecommend_join';
    var j = null;
    try { j = JSON.parse(p.text); } catch (e) {}
    function bump(sel) {
      var el = document.querySelector(sel);
      if (!el) return;
      var n = parseInt((el.textContent || '0').replace(/,/g, ''), 10) || 0;
      el.textContent = String(n + 1).replace(/\B(?=(\d{3})+(?!\d))/g, ',');
    }
    if (p.fallback) {   // 앱이 못 보냈으면 디시 버튼을 직접 누름 (기존 재시도 로직이 이어받음)
      var b0 = document.getElementById(down ? 'nonrecommend_join' : 'recommend_join');
      if (b0) { markRecomAttempt(down ? 'down' : 'up'); b0.click(); }
      return true;
    }
    if (p.status === 200 && j && (j.result === 1 || j.result === '1')) {
      if (down) bump('#nonrecomm_btn');
      else { bump('#recomm_btn'); if (j.member) bump('#recomm_btn_member'); }
      var rb = document.getElementById('recommend_join');
      if (rb) { if (j.add === 'Y') rb.setAttribute('class', 'sp-icon sp-rega on'); else if (j.add === 'N') rb.classList.remove('on'); }
      var rbox = document.getElementById('recom_join_box');
      if (rbox && rbox.parentNode) rbox.parentNode.removeChild(rbox);
      ['R', 'F'].forEach(function (s) {
        var ci = document.getElementById('captcha_code' + s), im = document.getElementById('code_img' + s);
        if (ci) ci.value = '';
        if (im) { var u = (im.getAttribute('src') || '').split('&v=')[0]; im.setAttribute('src', u + '&v=' + Date.now()); }
      });
      try { syncVoteCode(); buildVote(); } catch (e) {}
      return true;
    }
    if (j && j.cause === 'captcha' && !down) {   // 코드가 필요: 디시 버튼을 눌러 디시가 코드 칸을 만들게 함 (코드 없이 보내 코드 칸만 받음)
      var b1 = document.getElementById('recommend_join');
      if (b1) { markRecomAttempt('up'); b1.click(); }
      return true;
    }
    return true;
  }

  /// 디시가 붙인 추천 코드 상자(#recom_join_box)를 추천 영역 안으로 옮기고 펼침. 추천·비추천 숫자가 바뀌면(성공) 접음
  function syncVoteCode() {
    var area = document.querySelector('.reco-area');
    if (!area) return;
    var box = document.getElementById('recom_join_box');
    if (box && !area.contains(box)) area.insertBefore(box, area.firstChild);
    var done = false;
    if (voteWait) {
      var now = textOf(voteWait.key === 'up' ? '#recomm_btn' : '#nonrecomm_btn');
      if (now !== voteWait.before) { voteWait = null; done = true; }
    }
    if (done) {
      area.classList.remove('dcapp-codeopen');
      if (box && box.parentNode) box.parentNode.removeChild(box);
      area.querySelectorAll('.capcha-code-box input[type="text"]').forEach(function (i) { i.value = ''; });
    } else if (box) {
      area.classList.add('dcapp-codeopen');
    }
  }

  /// 코드 칸 이벤트 (추천 영역마다 한 번만): 입력칸에서 Enter → 확인 버튼과 같게 마지막 추천·비추천 누르기,
  /// 새로고침 링크 → 코드 그림을 새로 받고 입력칸 비우기 (디시 추천 상자에는 이 동작이 없어서 앱이 함)
  function attachCodeEvents(area) {
    if (area.getAttribute('data-dcapp-codeev') === '1') return;
    area.setAttribute('data-dcapp-codeev', '1');
    area.addEventListener('keydown', function (e) {
      var t = e.target;
      if ((e.key === 'Enter' || e.keyCode === 13) && t && t.tagName === 'INPUT' && t.closest && t.closest('.capcha-code-box')) {
        e.preventDefault();
        voteAction(voteLast);
      }
    });
    area.addEventListener('click', function (e) {
      var r = e.target && e.target.closest ? e.target.closest('.capcha-code-box .sp-reload') : null;
      if (!r) return;
      e.preventDefault();
      var box = r.closest('.capcha-code-box');
      var img = box ? box.querySelector('img') : null;
      if (img) img.setAttribute('src', (img.getAttribute('src') || '').split('&v=')[0] + '&v=' + Date.now());
      var input = box ? box.querySelector('input[type="text"]') : null;
      if (input) input.value = '';
    });
  }

  function buildVote() {
    // 디시가 코드를 또 요구하면 추천 코드 상자가 앞에 새로 붙음 → 가장 새 것 하나만 남기고 지움 (같은 id가 여럿이면 입력 칸이 엇갈림)
    var codeBoxes = document.querySelectorAll('#recom_join_box');
    for (var ci = 1; ci < codeBoxes.length; ci++) if (codeBoxes[ci].parentNode) codeBoxes[ci].parentNode.removeChild(codeBoxes[ci]);
    var area = document.querySelector('.reco-area');
    if (!area || !area.parentNode) return;
    attachCodeEvents(area);
    syncVoteCode();
    var v = document.querySelector('.dcapp-vote');
    if (!v) {
      var hasMem = !!area.querySelector('.go-ct'), hasDown = !!document.getElementById('nonrecommend_join');
      var picks = [['best', '.sp-bestchucon', ICON_BEST], ['pum', '.sp-crosspost', ICON_PUM]]
        .filter(function (p) { return area.querySelector(p[1]); });
      v = document.createElement('div');
      v.className = 'dcapp-vote';
      v.innerHTML = '<div class="dcapp-vmain">' +
        '<div class="dcapp-vbox up"><button type="button" class="dcapp-vcell" data-a="up">' + ICON_STAR + '</button><span class="dcapp-vnum"></span>' +
        (hasMem ? '<span class="dcapp-vmem"><svg viewBox="0 0 16 16"><rect width="16" height="16" rx="3" fill="#9a9aa0"/><text x="8" y="8" dominant-baseline="central" font-size="11" font-weight="700" text-anchor="middle" fill="#fff" font-family="Arial,sans-serif">g</text></svg><b></b></span>' : '') + '</div>' +
        (hasDown ? '<div class="dcapp-vbox down"><button type="button" class="dcapp-vcell" data-a="down">' + ICON_X + '</button><span class="dcapp-vnum"></span></div>' : '') +
        '<div class="dcapp-vicons">' + picks.map(function (p) { return '<button type="button" data-a="' + p[0] + '">' + p[2] + '</button>'; }).join('') + '</div>' +
        '</div>';
      area.parentNode.insertBefore(v, area);
      v.addEventListener('click', function (e) {
        var pa = e.target.closest ? e.target.closest('[data-p]') : null;
        if (pa) { postAction(pa.getAttribute('data-p')); return; }
        var b = e.target.closest ? e.target.closest('button[data-a], .dcapp-vnum') : null;
        if (!b) return;
        // 별·X 버튼뿐 아니라 숫자 칸을 눌러도 같은 동작 (숫자 칸에는 data-a가 없으니 상자 종류로 찾음)
        var key = b.getAttribute('data-a') || (b.closest('.dcapp-vbox').classList.contains('up') ? 'up' : 'down');
        voteAction(key);
      });
    }
    // 코드 칸(디시 추천 영역) 아래 확인 버튼: 입력한 코드로 마지막에 누른 추천·비추천을 다시 누름
    var okBtn = area.querySelector('.dcapp-vcode-ok');
    if (!okBtn) {
      okBtn = document.createElement('button');
      okBtn.type = 'button';
      okBtn.className = 'dcapp-vcode-ok';
      okBtn.addEventListener('click', function (e) { e.preventDefault(); voteAction(voteLast); });
      area.appendChild(okBtn);
    } else if (okBtn !== area.lastElementChild) {
      area.appendChild(okBtn);
    }
    setVoteOkText();
    // 수정·삭제: 본인 글 / 유동 글에서만 (오른쪽 끝)
    var editable = !!(postActionButton('modify') && postActionButton('delete'));
    var hasList = !!listButton();
    var pa = v.querySelector('.dcapp-postact');
    var want = (editable ? 'e' : '') + (hasList ? 'l' : '');
    if (pa && pa.getAttribute('data-k') !== want) { pa.parentNode.removeChild(pa); pa = null; }
    if (want && !pa) {
      pa = document.createElement('div');
      pa.className = 'dcapp-postact';
      pa.setAttribute('data-k', want);
      pa.innerHTML = (hasList ? '<button type="button" data-p="list">글목록</button>' : '') +
        (editable ? '<span class="grp"><button type="button" data-p="modify">수정</button><button type="button" data-p="delete" class="del">삭제</button></span>' : '');
      v.appendChild(pa);
    }
    function setText(el, t) { if (el && el.textContent !== t) el.textContent = t; }
    setText(v.querySelector('.up .dcapp-vnum'), textOf('#recomm_btn') || '0');
    setText(v.querySelector('.up .dcapp-vmem b'), textOf('#recomm_btn_member') || '0');
    setText(v.querySelector('.down .dcapp-vnum'), textOf('#nonrecomm_btn') || '0');
    var rj = document.getElementById('recommend_join'), cell = v.querySelector('.up .dcapp-vcell');
    if (rj && cell) cell.classList.toggle('on', rj.classList.contains('on'));
  }

  // ---------- 본문 이미지 숨기기 (눌러서 불러오기) — 셀룰러 데이터 절약 ----------
  // 설정이 켜져 있으면 앱이 글 페이지의 디시 사진 요청(dcimg)을 막아 둠 (DeferredImages.swift).
  // 여기서는 막힌 사진의 주소를 옮겨 두고 자리에 '이미지 불러오기' 버튼을 둔다. 누르면 앱이 받아 data 주소로 돌려준다.
  // 디시 사진 서버 주소(dcimg)인 것만 대상이다. 디시 아이콘·경고 그림 등 다른 주소의 그림은 건드리지 않는다.
  // 스포일러 경고 칸(#spoiler) 안의 사진은 버튼 없이 바로 받아 보여 준다 (요청이 막혀 있어서 앱이 받아야 보인다).
  var deferSeq = 0;
  var deferMap = {};      // id -> img 요소
  var deferTimers = {};   // id -> 응답 기다림 시간 제한 (응답이 끝내 안 오면 버튼을 다시 누를 수 있게 푼다)
  var DEFER_WAIT_MS = 60000;
  // 움짤(<video class="dc_mv">)은 mp4를 source에 두므로 그 주소를 본다. 사진은 src·data-original 등을 본다
  function deferCandidate(el) {
    var vals;
    if (el.tagName === 'VIDEO') {
      vals = [el.getAttribute('src') || ''].concat(Array.prototype.map.call(el.querySelectorAll('source'), function (so) {
        return so.getAttribute('src') || '';
      }));
    } else {
      vals = ['src', 'data-original', 'data-src'].map(function (a) { return el.getAttribute(a) || ''; });
    }
    vals = vals.map(function (v) {
      v = v.trim();
      return v.indexOf('//') === 0 ? 'https:' + v : v;
    });
    return vals.filter(function (v) { return /^https?:\/\/dcimg/i.test(v); })[0] || '';
  }
  function deferButton(id, label) {
    var btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'dcapp-defer-btn';
    btn.setAttribute('data-dcapp-defer-id', id);
    btn.textContent = label || '이미지 불러오기';
    return btn;
  }
  function deferReset(b, label) {
    b.disabled = false;
    b.textContent = label || '이미지 불러오기';
  }
  function deferClearTimer(id) {
    if (deferTimers[id]) { clearTimeout(deferTimers[id]); delete deferTimers[id]; }
  }
  // 앱에 사진을 요청하고, 응답이 오지 않으면 시간이 지난 뒤 버튼을 다시 누를 수 있게 푼다
  function deferRequest(id, im) {
    deferClearTimer(id);
    deferTimers[id] = setTimeout(function () {
      delete deferTimers[id];
      deferredImage(id, null);
    }, DEFER_WAIT_MS);
    // 사진을 받을 때 쓰는 값: 글 주소(Referer)와 이 웹뷰의 브라우저 정보(User-Agent)
    post('deferimg', { id: id, src: im.getAttribute('data-dcapp-deferred-src') || '', page: location.href, ua: navigator.userAgent });
  }
  function deferPostImages() {
    if (!cfg.deferImages) return;
    document.querySelectorAll('.thum-txtin img, .thum-txtin video').forEach(function (im) {
      if (im.getAttribute('data-dcapp-defer-id') || !im.parentNode) return;
      if (im.closest('#spoiler, button.btn_img_block, [data-dcapp-mgr-closed]')) return;
      var s = deferCandidate(im);
      if (!s) return;   // 디시 사진·움짤 서버 주소가 아니면 그대로 둠
      var id = 'd' + (++deferSeq);
      var isVideo = im.tagName === 'VIDEO';
      im.setAttribute('data-dcapp-defer-id', id);
      im.setAttribute('data-dcapp-deferred-src', s);
      im.removeAttribute('src');
      if (isVideo) {
        Array.prototype.forEach.call(im.querySelectorAll('source'), function (so) { so.removeAttribute('src'); });
      } else {
        im.removeAttribute('data-original');
        im.removeAttribute('data-src');
      }
      deferMap[id] = im;
      im.classList.add('dcapp-defer-img');
      im.parentNode.insertBefore(deferButton(id, isVideo ? '움짤 불러오기' : '이미지 불러오기'), im.nextSibling);
    });
    syncDeferAll();
  }
  // 글 본문 맨 위 '한번에 불러오기' 버튼: 아직 숨겨진 사진이 있을 때만, 남은 장수 표시 (다 불러오면 사라짐)
  function syncDeferAll() {
    document.querySelectorAll('.thum-txtin').forEach(function (box) {
      var n = box.querySelectorAll('.dcapp-defer-img').length;
      var all = box.querySelector(':scope > .dcapp-defer-all');
      if (n === 0) {
        if (all) all.parentNode.removeChild(all);
        return;
      }
      if (!all) {
        all = document.createElement('button');
        all.type = 'button';
        all.className = 'dcapp-defer-all';
        box.insertBefore(all, box.firstChild);
      }
      var busy = !!box.querySelector('.dcapp-defer-btn:disabled');
      all.disabled = busy;
      all.textContent = busy ? '불러오는 중…' : '이미지 한번에 불러오기 (' + n + '장)';
    });
  }
  // 버튼 누름: 기본 동작(사진 보기 등)은 막고, 앱에 사진을 요청
  document.addEventListener('click', function (e) {
    var all = e.target && e.target.closest ? e.target.closest('.dcapp-defer-all') : null;
    if (all) {
      e.preventDefault();
      e.stopPropagation();
      all.parentNode.querySelectorAll('.dcapp-defer-btn').forEach(function (x) {
        if (!x.disabled) x.click();
      });
      syncDeferAll();
      return;
    }
    var b = e.target && e.target.closest ? e.target.closest('.dcapp-defer-btn') : null;
    if (!b) return;
    e.preventDefault();
    e.stopPropagation();
    var id = b.getAttribute('data-dcapp-defer-id');
    var im = deferMap[id];
    if (!im || b.disabled) return;
    b.disabled = true;
    b.textContent = '불러오는 중…';
    deferRequest(id, im);
    syncDeferAll();
  }, true);
  // 앱이 받은 결과: url이 있으면 사진을 넣고, 없으면(실패·시간 초과) 버튼을 다시 누를 수 있게 함
  // 불러온 사진에 디시 '댓글' 버튼(button.btn-imgcomment)이 없으면 디시 함수로 다시 만든다
  // (디시는 사진을 처음 볼 때 한 번만 버튼을 만들어서, 그때 숨겨져 있던 사진은 버튼이 빠짐)
  function ensureImgCommentButton(im) {
    var fno = im.getAttribute('data-fileno');
    var flag = im.getAttribute('data-comment');
    var wrap = im.closest ? im.closest('.imgwrap') : null;
    if (!fno || !/^\d+$/.test(fno) || flag !== '1' || !wrap || !wrap.parentNode) return;   // 댓글 기능이 없는 사진
    if (localStorage.getItem('show_img_comment') === 'hide') return;                         // 디시 설정: 사진 댓글 숨김
    if (document.getElementById('img_comment_open_btn' + fno)) return;
    if (document.getElementById('img_comment_div' + fno)) {
      // 패널은 이미 있고 버튼만 빠진 경우: 버튼만 붙이고 디시 함수로 열게 함
      var b = document.createElement('button');
      b.type = 'button';
      b.className = 'btn-imgcomment';
      b.id = 'img_comment_open_btn' + fno;
      b.textContent = '댓글';
      b.addEventListener('click', function (ev) {
        ev.preventDefault();
        if (typeof window.imgCommentOpen === 'function') window.imgCommentOpen(fno);
      });
      wrap.parentNode.insertBefore(b, wrap.nextSibling);
      return;
    }
    // 패널도 없으면 디시가 쓰는 방식 그대로 (패널과 버튼을 함께 만듦)
    if (typeof window.imgCommentLoad === 'function' && window.jQuery) {
      try { window.imgCommentLoad(window.jQuery(im), fno, flag); } catch (e) {}
    }
  }
  // 불러온 사진을 디시가 사진을 처음 볼 때와 같게 처리한다.
  // 디시는 사진이 로드된 뒤의 lazy 로딩 load 콜백(dccon_replace)에서 사진을 .imgwrap으로 감싸고 댓글 버튼·패널을 만든다.
  // 숨긴 사진은 원본 주소를 떼어 뒀으므로 그 콜백이 돌지 않는다 → 로드가 끝나면 같은 함수를 여기서 직접 부른다.
  function afterDeferredPhoto(im, url) {
    im.addEventListener('load', function onLoaded() {
      im.removeEventListener('load', onLoaded);
      if (im.closest && im.closest('.imgwrap')) {
        try { ensureImgCommentButton(im); } catch (e) {}
        return;
      }
      if (typeof window.dccon_replace === 'function' && window.jQuery) {
        try { window.dccon_replace(im); } catch (e) {}
      }
    });
    im.setAttribute('src', url);
  }
  // 불러온 움짤(동영상): 주소를 채워 넣고 다시 읽어 재생 (음소거·자동재생 속성은 디시 마크업 그대로)
  function restoreVideo(v, url) {
    var so = v.querySelector('source');
    (so || v).setAttribute('src', url);
    try { v.load(); } catch (e) {}
    try {
      var p = v.play();
      if (p && p.catch) p.catch(function () {});
    } catch (e) {}
  }
  function deferredImage(id, url) {
    var im = deferMap[id];
    var b = document.querySelector('.dcapp-defer-btn[data-dcapp-defer-id="' + id + '"]');
    deferClearTimer(id);
    if (!im) {
      if (b) deferReset(b, '불러오지 못했어요 · 다시 누르기');
      syncDeferAll();
      return false;
    }
    if (url) {
      im.classList.remove('dcapp-defer-img');
      if (b) b.parentNode.removeChild(b);
      if (im.tagName === 'VIDEO') restoreVideo(im, url);
      else afterDeferredPhoto(im, url);
    } else if (b) {
      deferReset(b, '불러오지 못했어요 · 다시 누르기');
    }
    syncDeferAll();
    return true;
  }

  // 이미지 댓글 머리글의 댓글 수: 디시는 '[N]'으로 적으므로 대괄호를 떼고 배지 모양으로 (디시가 다시 쓰면 다음 적용 때 또 뗌)
  function tidyImgCommentCount() {
    document.querySelectorAll('.img-comment .all-comment-tit .tit .ct').forEach(function (c) {
      var m = (c.textContent || '').match(/^\s*\[\s*(\d+)\s*\]\s*$/);
      if (m) c.textContent = m[1];
      c.classList.add('dcapp-ct');
    });
  }
  // 이미지 댓글 미리보기가 떠 있는 사진: 디시는 이때 '댓글' 버튼을 만들지 않으므로 사진 위 우하단에 버튼을 붙인다.
  // 누르면 디시 함수 imgCommentOpen이 미리보기를 접고 전체 댓글을 연다 (닫으면 디시가 버튼을 다시 보여 줌)
  function ensureImgOpenButtons() {
    if (cfg.hideImgComment) return;   // 사진 댓글 버튼 숨김 설정이면 만들지 않음
    document.querySelectorAll('div.img-comment[id^="img_comment_div"]').forEach(function (panel) {
      var fno = panel.id.slice('img_comment_div'.length);
      if (!/^\d+$/.test(fno) || document.getElementById('img_comment_open_btn' + fno)) return;
      if (!panel.querySelector('.all-comment.preview') || getComputedStyle(panel).display === 'none') return;   // 미리보기가 보일 때만
      var list = panel.querySelector('.all-comment.list');
      if (list && getComputedStyle(list).display !== 'none') return;   // 전체 목록이 열려 있으면 디시가 관리
      // 사진 칸(.imgwrap): 패널 바로 앞 (사이에 .num이 끼어 있을 수 있음)
      var wrap = null;
      for (var p = panel.previousElementSibling, i = 0; p && !wrap && i < 3; p = p.previousElementSibling, i++) {
        if (p.classList && p.classList.contains('imgwrap')) wrap = p;
      }
      if (!wrap) return;
      var media = wrap.querySelector('img, video');
      if (!media) return;
      var b = document.createElement('button');
      b.type = 'button';
      b.className = 'btn-imgcomment';
      b.id = 'img_comment_open_btn' + fno;
      b.setAttribute('onclick', 'imgCommentOpen(' + fno + ')');
      b.textContent = '댓글';
      media.insertAdjacentElement('afterend', b);   // 사진 안(우하단 겹침)에 — 디시 기본 위치
    });
  }
  // 사진 댓글 버튼 누르기: 댓글창이 열려 있으면 닫고, 닫혀 있으면 연다 (디시 함수 imgCommentClose / imgCommentOpen 사용)
  document.addEventListener('click', function (e) {
    var ob = e.target && e.target.closest ? e.target.closest('button.btn-imgcomment') : null;
    if (!ob || !/^img_comment_open_btn\d+$/.test(ob.id) || cfg.hideImgComment) return;
    e.preventDefault();
    e.stopPropagation();   // 디시 인라인 onclick(imgCommentOpen)은 따로 실행하지 않음
    var fno = ob.id.slice('img_comment_open_btn'.length);
    var panel = document.getElementById('img_comment_div' + fno);
    var list = panel ? panel.querySelector('.all-comment.list') : null;
    var opened = !!list && getComputedStyle(list).display !== 'none';
    if (opened) {
      if (typeof window.imgCommentClose === 'function') window.imgCommentClose(fno);
    } else if (typeof window.imgCommentOpen === 'function') {
      window.imgCommentOpen(fno);
    }
  }, true);
  // 글 속 유튜브 영상은 추적·맞춤 광고가 적은 youtube-nocookie.com 주소로 (광고 차단이 켜져 있을 때). 영상·시작 시각 등 나머지 주소는 그대로.
  // 글쓰기·수정 화면의 편집기는 건드리지 않음 (바꾸면 올리는 글의 내용이 달라짐)
  function calmYouTube() {
    if (cfg.adBlock === false || /\/(write|modify)/.test(location.pathname)) return;
    document.querySelectorAll('iframe[src*="youtube.com/embed/"]').forEach(function (f) {
      var src = f.getAttribute('src') || '', to = src.replace(/^(https?:)?\/\/(www\.|m\.)?youtube\.com\/embed\//, 'https://www.youtube-nocookie.com/embed/');
      if (to !== src && !f.isContentEditable) f.setAttribute('src', to);
    });
  }
  function apply() {
    try { calmYouTube(); } catch (e) {}
    try { if (typeof watchIpPopup === 'function') watchIpPopup(); } catch (e) {}
    try { installCmtCapture(); } catch (e) {}
    try { installVpnGate(); } catch (e) {}
    ensureStyle();
    try { prepareManagerImages(); } catch (e) {}
    try { tidyImgCommentCount(); } catch (e) {}
    try { ensureImgOpenButtons(); } catch (e) {}
    try { presentModifyPassword(); } catch (e) {}
    // 테마 색을 쓰는 페이지는 첫 적용 때 색을 바로 입히고 나서 보여 줌 (그 전에 디시 파란색이 잠깐 비치던 것 방지). 이후 바뀜은 뒤에서 처리
    if (cfg.tint && !tintFirstDone) { tintFirstDone = true; try { tintPage(); } catch (e) {} }
    try { spoilerGuard(); } catch (e) {}
    try { buildArticleHead(); buildVote(); styleVoteIframes(); styleMovieIframes(); styleVoiceIframes(); hideGallogListBtn(); } catch (e) {}
    try { homeRankTwoUp(); } catch (e) {}
    try { homeRankRemeasure(); } catch (e) {}
    try { fitCommentBox(document.getElementById('comment_memo')); } catch (e) {}
    try { buildCommentSort(); buildCommentInputBtn(); } catch (e) {}
    try { cacheListIds(); buildNextPrev(); } catch (e) {}
    try { adBlockCSS(); adFilterCSS(); hideListPromos(); } catch (e) {}
    try { listCommentCount(); } catch (e) {}
    try { markReadRows(); } catch (e) {}
    try { expandListNicks(); } catch (e) {}
    try { expandArticleNick(); } catch (e) {}
    try { markViewButtons(); } catch (e) {}
    try { listRowLayout(); } catch (e) {}
    try { applyListFilter(); } catch (e) {}
    try { pageSeparators(); } catch (e) {}
    try { pageStickyBar(); } catch (e) {}
    try { buildPager(); } catch (e) {}
    try { hideBelowPaging(); } catch (e) {}
    try { hideListTypeTabs(); } catch (e) {}
    try { buildHeadBar(); } catch (e) {}
    Promise.resolve().then(flushHead);      // 이번 화면 정리가 모두 끝난 직후에 실행
    try { hideGallNickTip(); } catch (e) {}
    try { avoidFloatBar(); } catch (e) {}
    try { fillAnon(); } catch (e) {}
    if (cfg.tint) { try { tintPage(); } catch (e) {} requestAnimationFrame(function () { if (cfg.tint) { try { tintPage(); } catch (e) {} } }); }
    try { document.documentElement.classList.remove('dcapp-pending'); } catch (e) {}   // 앱 스타일·테마 색이 붙었으니 문서 시작 때 가린 본문을 보여 줌
    if (cfg.tint || tintKey) scheduleTint();
    try { sizeReplyBoxes(); } catch (e) {}
    try { markCommentFieldsReadonly(); } catch (e) {}
    try { hideDory(); } catch (e) {}
    try { skipPwChange(); } catch (e) {}
    var enabled = cfg.enabled !== false;
    var mode = cfg.mode || 'collapse';
    var dset = new Set(cfg.dccons || []);
    var dpset = new Set((cfg.dcconPkgs || []).map(String));
    findUnits().forEach(function (u) {
      var reason = null;
      if (enabled && u.el.getAttribute('data-dcapp-revealed') !== '1') reason = blockedReason(u, identity(u), dset, dpset);
      mark(u.el, reason, mode);
      // 로그인한 내 아이디와 작성자 아이디가 같으면 내 글·댓글
      var mine = !!cfg.myId && u.kind !== 'article' && identity(u).id === cfg.myId;
      u.el.classList.toggle('dcapp-mine', mine);
      // 칸 자체의 배경은 인라인 !important로 (어떤 사이트 규칙보다도 우선)
      if (u.kind === 'comment') {
        if (mine) {
          // 투명하게 하면 뒤의 댓글 영역(연한 파란색)이 비쳐 보임 → 다른 댓글 칸과 같은 색으로 칠함
          u.el.style.setProperty('background', normalCommentBg(), 'important');
          u.el.style.setProperty('box-shadow', 'none', 'important');
          u.el.setAttribute('data-dcapp-mine-bg', '1');
        } else if (u.el.hasAttribute('data-dcapp-mine-bg')) {
          u.el.style.removeProperty('background');
          u.el.style.removeProperty('box-shadow');
          u.el.removeAttribute('data-dcapp-mine-bg');
        }
      }
      var nk = nickElement(u);
      if (nk) { markMineNick(nk, mine); nk.classList.add('dcapp-lp-nick'); }
      if (nk) showMemo(u, nk);
      if (u.kind === 'article') {
        var body = articleBody();
        if (body) body.classList.toggle('dcapp-hide', !!reason);
      }
    });
    // 차단한 디시콘: '차단됨 표시'면 그 자리에 회색 안내 칸(누르면 원본 디시콘 표시), '완전히 숨김'이면 흔적 없이
    document.querySelectorAll('img, video').forEach(function (m) {
      var k = dcconKey(m);
      if (!k) return;
      var mp = m.getAttribute('data-dccon-package') || m.getAttribute('package_idx') || '';
      var revealed = m.getAttribute('data-dcapp-dccon-reveal') === '1';
      var off = enabled && !revealed && (dcconBlockedIn(m, dset) || (mp && dpset.has(String(mp))));
      m.classList.toggle('dcapp-dccon-off', off);
      var prev = m.previousElementSibling;
      var lab = prev && prev.classList.contains('dcapp-dccon-label') ? prev : null;
      var wantLabel = off && mode !== 'remove';
      if (wantLabel && !lab && m.parentNode) {
        lab = document.createElement('span');
        lab.className = 'dcapp-dccon-label';
        lab.textContent = '차단한 디시콘';
        lab.style.cursor = 'pointer';
        lab.addEventListener('click', function (ev) {
          ev.preventDefault();
          ev.stopPropagation();
          m.setAttribute('data-dcapp-dccon-reveal', '1');
          m.classList.remove('dcapp-dccon-off');
          if (lab && lab.parentNode) lab.parentNode.removeChild(lab);
        });
        m.parentNode.insertBefore(lab, m);
      } else if (!wantLabel && lab) {
        lab.parentNode.removeChild(lab);
      }
    });
    try { applyImageBlocks(enabled); } catch (e) {}
    try { deferPostImages(); } catch (e) {}
    try { limitPhotos(); } catch (e) {}
    if (enabled && cfg.hideBest) hideBestNotice();
    try { homeRankOnly(); } catch (e) {}
    try { reportHomeBusy(); } catch (e) {}
    if (cfg.hideHeader !== false) hideSiteHeader();
    else document.querySelectorAll('.dcapp-header-hidden').forEach(function (el) { el.classList.remove('dcapp-hide', 'dcapp-header-hidden'); });
  }

  // ---------- 길게 누르기 → 차단 메뉴 ----------
  function describe(unitEl, target, allowImage) {
    var d = { kind: 'dccon', nick: '', userId: '', ip: '', snippet: '', dcconKey: '', dcconSrc: '', imgKey: '', imgSrc: '', imgIndex: -1, imgCount: 0, imgFilenos: [] };
    if (unitEl) {
      var u = { el: unitEl, kind: unitEl.getAttribute('data-dcapp-unit') };
      var idn = identity(u);
      d.kind = u.kind; d.nick = idn.nick; d.userId = idn.id; d.ip = idn.ip;
      // 본문 위 작성자 칸은 칸 전체 글자에 날짜·'스크랩 갤로그 가기'까지 섞임 → 글 제목만
      var tit = u.kind === 'article' ? unitEl.querySelector('.tit') : null;
      d.snippet = txt(tit || unitEl).slice(0, 80);
    }
    var m = mediaAt(target);
    var key = dcconKey(m);
    // 유사 이미지로 가려진 댓글 사진(눌러서 보여 준 것 포함) → 길게 눌러 차단 해제
    var blockedComment = allowImage && commentPhoto(m) && !!m.parentNode.classList && m.parentNode.classList.contains('dcapp-imgblk');
    if (!key && unitEl && !(allowImage && imgEligible(m)) && !blockedComment) {
      var all = Array.prototype.filter.call(unitEl.querySelectorAll('img, video'), dcconKey);
      if (all.length === 1) { m = all[0]; key = dcconKey(m); }
    }
    if (key) { d.dcconKey = key; d.dcconSrc = mediaSrc(m); }
    else if (blockedComment) { d.imgSrc = galleryMediaURL(m); d.imgKey = imgBlockKey(d.imgSrc); }
    else if (allowImage && imgEligible(m)) {
      var url = galleryMediaURL(m), ik = imgBlockKey(url);
      if (ik) {
        d.imgKey = ik; d.imgSrc = url;
        // 원본 저장: 가린 사진을 포함한 글 속 전체 사진에서 몇 번째인지 (PC 원본 첨부 목록과 짝짓는 데 씀)
        var photos = bodyPhotos(null);
        d.imgIndex = photos.indexOf(m);
        d.imgCount = photos.length;
        d.imgFilenos = photos.map(photoFileno);
      }
    }
    return d;
  }

  /// 닉네임 옆 IP 등 작성자 칸(.ginfo-area — 닉네임·IP·고닉 아이콘이 함께 있는 칸)을 눌렀는지
  function nickArea(target) {
    var area = target.closest('.ginfo-area');
    if (!area || !area.querySelector('.dcapp-lp-nick')) return null;
    if (target.closest('a[href]') && !/^\s*(#|javascript:)/i.test(target.closest('a[href]').getAttribute('href') || '')) return null;   // 갤로그 링크 등은 그대로
    return area;
  }
  var lp = null;
  var suppressClickUntil = 0;
  var lpHeld = false;
  function clearLP() { if (lp) { clearTimeout(lp.timer); lp = null; } }

  document.addEventListener('touchstart', function (e) {
    if (pick.on || blockPick || e.touches.length !== 1) return;
    var target = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (!target || !target.closest) return;
    if (target.closest('input, textarea, select, [contenteditable="true"], [contenteditable=""]')) return;   // 입력 중인 칸은 그대로
    var unitEl = target.closest('[data-dcapp-unit]');
    var media = mediaAt(target);
    var bodyImg = imgEligible(media);     // 본문 사진·움짤: 길게 누르면 이미지 차단 메뉴
    if (!unitEl && !dcconKey(media) && !bodyImg) return;
    if (unitEl && unitEl.classList.contains('dcapp-collapsed')) return;
    // 댓글 글자를 길게 누르면 → 앱이 댓글 내용만 따로 띄움 (선택·복사하기 쉽게, 드래그하다 차단 메뉴가 뜨지 않게)
    var cmtBox = (unitEl && unitEl.getAttribute('data-dcapp-unit') === 'comment' && !dcconKey(media)) ? target.closest('.txt, .usertxt') : null;
    if (cmtBox && unitEl.contains(cmtBox) && !target.closest('a[href]')) {
      var ct = e.touches[0];
      clearLP();
      lp = {
        x: ct.clientX, y: ct.clientY,
        timer: setTimeout(function () {
          lp = null;
          suppressClickUntil = Date.now() + 800;
          var nickEl0 = nickElement({ el: unitEl, kind: 'comment' });
          post('cmttext', { nick: nickEl0 ? txt(nickEl0).replace(IP_RE, '').trim() : '', text: (cmtBox.innerText || cmtBox.textContent || '').trim(), x: ct.clientX, y: ct.clientY });
          [60, 300, 700].forEach(function (ms) { setTimeout(clearSelection, ms); });   // 길게 누르면 iOS가 글자를 선택해 버림 → 풀기
        }, 450)
      };
      return;
    }
    // 차단·메모 메뉴는 닉네임(또는 그 옆 메모 칸)을 길게 누를 때만 — 본문·댓글 글자는 평소처럼 길게 눌러 복사
    if (!dcconKey(media) && !bodyImg) {
      var nk = unitEl ? nickElement({ el: unitEl, kind: unitEl.getAttribute('data-dcapp-unit') }) : null;
      var onNick = (nk && (nk === target || nk.contains(target))) || !!target.closest('.dcapp-memo') || !!nickArea(target);
      // 글 목록 행(post)은 닉네임뿐 아니라 그 글 행 어디를 꾹 눌러도 (버튼 등 특수 요소는 제외). 본문(article)·댓글은 기존대로 닉네임만
      var onListRow = !!unitEl && unitEl.getAttribute('data-dcapp-unit') === 'post' && !target.closest('button, input, textarea, select');
      if (!onNick && !onListRow) return;
    }
    var t = e.touches[0];
    clearLP();
    lp = {
      x: t.clientX, y: t.clientY,
      timer: setTimeout(function () {
        lp = null;
        suppressClickUntil = Date.now() + 800;
        lpHeld = true;      // 손을 뗄 때(touchend) 한 번 더 막음 — 오래 누르고 있다 떼도 글로 이동하지 않게
        post('longpress', describe(unitEl, target, true));
        // 길게 누르면 iOS가 글자를 선택해 버림 → 메뉴가 뜬 뒤 선택 풀기 (선택은 누르기가 끝날 때 생겨서 몇 번 나눠서)
        [60, 300, 700].forEach(function (ms) { setTimeout(clearSelection, ms); });
      }, 550)
    };
  }, { capture: true, passive: true });
  document.addEventListener('touchmove', function (e) {
    if (!lp) return;
    var t = e.touches[0];
    if (Math.abs(t.clientX - lp.x) > 10 || Math.abs(t.clientY - lp.y) > 10) clearLP();
  }, { capture: true, passive: true });
  function endTouch() {
    if (lpHeld) { lpHeld = false; suppressClickUntil = Date.now() + 700; }
    clearLP();
  }
  document.addEventListener('touchend', endTouch, { capture: true, passive: true });
  document.addEventListener('touchcancel', endTouch, { capture: true, passive: true });

  // ---------- 요소 선택해서 숨기기 ----------
  var pick = { on: false, el: null };
  var blockPick = false;   // 탭해서 유저 차단 모드
  function cleanClasses(el) {
    return clsOf(el).split(/\s+/).filter(function (c) {
      return c && !/^dcapp-/.test(c) && /^[A-Za-z_-][\w-]*$/.test(c) && !/\d{3,}/.test(c);
    });
  }
  function selPart(el) {
    if (el.id && /^[A-Za-z][\w-]*$/.test(el.id) && !/\d{3,}/.test(el.id)) return '#' + el.id;
    var c = cleanClasses(el);
    return el.tagName.toLowerCase() + (c.length ? '.' + c.slice(0, 3).join('.') : '');
  }
  function selectorFor(el) {
    var parts = [], cur = el, depth = 0;
    while (cur && cur.nodeType === 1 && cur !== document.body && cur !== document.documentElement && depth < 5) {
      var p = selPart(cur);
      parts.unshift(p);
      if (p.charAt(0) === '#') break;
      if (depth >= 1 && cleanClasses(cur).length && document.querySelectorAll(parts.join(' > ')).length === 1) break;
      cur = cur.parentElement;
      depth++;
    }
    return parts.join(' > ');
  }
  function clearPick() {
    if (pick.el) pick.el.classList.remove('dcapp-pick');
    pick.el = null;
  }
  function choose(el, delay) {
    clearPick();
    if (!el || el === document.body || el === document.documentElement) return;
    pick.el = el;
    el.classList.add('dcapp-pick');
    var sel = selectorFor(el);
    var count = 0;
    try { count = document.querySelectorAll(sel).length; } catch (e) {}
    setTimeout(function () {
      post('picked', { selector: sel, count: count, snippet: txt(el).slice(0, 60), tag: el.tagName.toLowerCase() });
    }, delay || 0);
  }

  // ---------- 닉네임·IP 누르기 → 디시 메뉴(.ginfo-ly) 대신 앱 차단·메모 메뉴 ----------
  window.addEventListener('click', function (e) {
    if (pick.on || blockPick) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (!t || !t.closest) return;
    var area = t.closest('.ginfo-area');
    if (!area || t.closest('.ginfo-ly')) return;
    var a = t.closest('a[href]');
    if (a && !/^\s*(#|javascript:)/i.test(a.getAttribute('href') || '')) return;   // 갤로그 등 진짜 링크는 그대로
    var unitEl = area.closest('[data-dcapp-unit]');
    if (!unitEl) return;
    e.preventDefault(); e.stopPropagation();
    if (e.stopImmediatePropagation) e.stopImmediatePropagation();
    if (Date.now() < suppressClickUntil) return;    // 방금 길게 눌러 메뉴를 띄웠음
    post('longpress', describe(unitEl, t, false));
  }, true);

  // 글 목록 행을 길게 눌러 메뉴가 뜬 직후 손을 뗄 때 생기는 click은 글 링크로 이동하지 않게 (짧게 한 번 탭하는 건 평소처럼 글로 이동)
  window.addEventListener('click', function (e) {
    if (Date.now() >= suppressClickUntil) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (!t || !t.closest || !t.closest('[data-dcapp-unit="post"]')) return;
    e.preventDefault(); e.stopPropagation();
    if (e.stopImmediatePropagation) e.stopImmediatePropagation();
  }, true);

  // ---------- 글쓰기: 위쪽 갤러리 이름을 눌러도 갤러리로 이동하지 않음 ----------
  window.addEventListener('click', function (e) {
    if (!isWritePage()) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (!t || !t.closest || !t.closest('.gall-tit-box a, a.gall-tit-lnk, a.gall-tit-lnkempty')) return;
    e.preventDefault(); e.stopPropagation();
    if (e.stopImmediatePropagation) e.stopImmediatePropagation();
  }, true);

  // ---------- 클릭 처리 (길게누르기 후 클릭 무시 / 접힌 글 펼치기 / 선택모드 / 로그인 저장) ----------
  document.addEventListener('click', function (e) {
    var target = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (blockPick) {
      e.preventDefault(); e.stopPropagation();
      var unitEl = target && target.closest ? target.closest('[data-dcapp-unit]') : null;
      var media = mediaAt(target);
      if (unitEl || dcconKey(media)) post('longpress', describe(unitEl, target, false));
      else post('blockmiss', {});
      return;
    }
    if (pick.on) {
      e.preventDefault(); e.stopPropagation();
      choose(target, 0);
      return;
    }
    if (Date.now() < suppressClickUntil) {
      e.preventDefault(); e.stopPropagation();
      suppressClickUntil = 0;
      return;
    }
    var c = target && target.closest && target.closest('.dcapp-collapsed');
    if (c) {
      e.preventDefault(); e.stopPropagation();
      c.setAttribute('data-dcapp-revealed', '1');
      apply();
      return;
    }
    var mgr = target && target.closest ? target.closest('.thum-txtin button.btn_img_block') : null;
    if (mgr && openManagerImage(mgr)) {
      e.preventDefault(); e.stopPropagation();
      return;
    }
    // 차단해서 가려진 사진을 짧게 누르면 가림만 풀어 보여 줌 (풀린 뒤 다시 누르면 평소처럼 사진 보기)
    var hiddenBlk = target && target.closest ? target.closest('.dcapp-imgblk[data-dcapp-blocked="1"]') : null;
    if (hiddenBlk && hiddenBlk.getAttribute('data-dcapp-img-revealed') !== '1') {
      e.preventDefault(); e.stopPropagation();
      hiddenBlk.setAttribute('data-dcapp-img-revealed', '1');
      return;
    }
    // 스포일러 경고 칸 또는 흐려진 본문(.dcapp-spo-blur)을 누르면 → 경고 칸을 치우고 본문 흐림을 풂 (경고 칸 안의 '설정' 링크는 그대로 동작)
    var spo = target && target.closest ? target.closest('#spoiler') : null;
    if (spo && spo === spoilerBox()) {
      var spoLink = target.closest('a[href]');
      if (!(spoLink && spo.contains(spoLink))) {
        e.preventDefault(); e.stopPropagation();
        revealSpoiler();
        return;
      }
    }
    var spoBlur = target && target.closest ? target.closest('.dcapp-spo-blur') : null;
    if (spoBlur && spoilerBox()) {
      e.preventDefault(); e.stopPropagation();
      revealSpoiler();
      return;
    }
    // (닉네임 탭은 디시 원래 동작(답글 등) 그대로 — 앱 차단·메모 메뉴는 길게 누르기로만)
    // 글 속 사진·움짤 탭 → 앱 사진 보기 (아래로 쓸어 닫기 / 확대 / 넘기기)
    var tapped = target && target.closest ? target.closest('img, video') : null;
    var abody = tapped ? articleBody() : null;
    if (abody && abody.contains(tapped) && !dcconKey(tapped)) {
      // 보여 줄 목록: 차단해서 가린 사진은 뺌 (눌러서 보여 준 사진은 포함). 스포일러 경고 칸 사진은 빠짐
      var full = bodyPhotos(null);
      var shots = bodyPhotos(tapped).filter(function (x) { return !imgHidden(x); });
      var at = shots.indexOf(tapped);
      if (at >= 0) {
        e.preventDefault(); e.stopPropagation();
        // slots: 보여 줄 사진이 글 속 전체 목록의 몇 번째인지 / allCount·allFilenos: 가린 사진까지 포함한 전체 (PC 원본 첨부 목록과 짝짓는 기준)
        post('images', { urls: shots.map(galleryMediaURL), index: at,
          keys: shots.map(function (x) { return imgBlockKey(galleryMediaURL(x)); }),
          slots: shots.map(function (x) { return full.indexOf(x); }),
          allCount: full.length,
          allFilenos: full.map(photoFileno) });
        return;
      }
    }
    // 댓글 속 이미지·움짤 탭 (디시콘·작은 아이콘·댓글/답글 입력 양식 안 그림 제외) → 앱 사진 보기
    if (tapped && !dcconKey(tapped) && tapped.closest && tapped.closest('#comment_box .all-comment-lst, .comment_wrap') &&
        !tapped.closest('form, .cmt_write_box, .comment-write, .comment-write-btm, #bot_capcha, .who, .code, .code_img, #comment_addDiv, [id^="comment_addDiv"], [id^="code_img"], [id^="kcaptcha"]')) {
      var cUrl = galleryMediaURL(tapped);
      if (cUrl && !isUIIcon(tapped, cUrl)) {
        e.preventDefault(); e.stopPropagation();
        post('images', { urls: [cUrl], index: 0, keys: [imgBlockKey(cUrl)], slots: [0], allCount: 0, allFilenos: [] });
        return;
      }
    }
    if (isLoginPage() && target && target.closest && target.closest('button, input[type="submit"], input[type="button"], a, [role="button"]')) {
      captureCreds();
    }
  }, true);

  // ---------- 로그인 ----------
  function isLoginPage() { return /^m?sign\./.test(location.hostname); }
  function loginFields() {
    var pw = document.querySelector('input[type="password"]');
    if (!pw) return null;
    var scope = pw.form || document;
    var ids = Array.prototype.filter.call(scope.querySelectorAll('input'), function (i) {
      return ['text', 'email', 'tel'].indexOf(i.type) >= 0 && !i.disabled &&
        (pw.compareDocumentPosition(i) & Node.DOCUMENT_POSITION_PRECEDING);
    });
    return { pw: pw, id: ids[ids.length - 1] || null, form: pw.form };
  }
  function captureCreds() {
    var f = loginFields();
    if (f && f.id && f.id.value && f.pw.value) post('credentials', { id: f.id.value, pw: f.pw.value });
  }
  document.addEventListener('submit', function () { if (isLoginPage()) captureCreds(); }, true);
  document.addEventListener('keydown', function (e) {
    if (e.key === 'Enter' && isLoginPage()) captureCreds();
  }, true);

  function setVal(el, v) {
    var d = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value');
    d.set.call(el, v);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }
  // force: 계정 전환처럼 사용자가 직접 고른 경우 → 재시도 방지(60초) 규칙을 건너뜀
  var loginGeneration = -1, loginTimer = 0;
  function cancelLogin(generation) {
    if (generation < loginGeneration) return;
    loginGeneration = generation;
    clearTimeout(loginTimer);
  }
  window.addEventListener('pagehide', function () { clearTimeout(loginTimer); });
  function fillLogin(id, pw, auto, tries, force, generation) {
    if (!Number.isInteger(generation) || generation < loginGeneration) return 'cancelled';
    cancelLogin(generation);
    tries = tries || 0;
    var f = loginFields();
    if (!f || !f.id) {
      if (tries < 10) loginTimer = setTimeout(function () {
        if (generation === loginGeneration) fillLogin(id, pw, auto, tries + 1, force, generation);
      }, 300);
      return 'waiting';
    }
    if (generation !== loginGeneration) return 'cancelled';
    setVal(f.id, id);
    if (generation !== loginGeneration) return 'cancelled';
    setVal(f.pw, pw);
    if (!auto) return 'filled';
    var key = 'dcapp-autologin', last = 0;
    try { last = +(sessionStorage.getItem(key) || 0); } catch (e) {}
    if (!force && Date.now() - last < 60000) return 'skipped'; // 실패 시 무한 재시도 방지
    try { sessionStorage.setItem(key, String(Date.now())); } catch (e) {}
    var scope = f.form || document;
    var btn = scope.querySelector('button[type="submit"], input[type="submit"]') ||
      Array.prototype.find.call(scope.querySelectorAll('button, a, input[type="button"], [role="button"]'), function (b) {
        return /^\s*로그인\s*$/.test(txt(b) || b.value || '');
      });
    loginTimer = setTimeout(function () {
      if (generation !== loginGeneration || !f.id.isConnected || f.id.value !== id || f.pw.value !== pw) return;
      if (btn) btn.click();
      else if (f.form) { if (f.form.requestSubmit) f.form.requestSubmit(); else f.form.submit(); }
    }, 300);
    return 'submitted';
  }

  // ---------- 캡처 준비 (지연 로딩 이미지 강제 로드) ----------
  function prepareCapture() {
    clearPick();
    var n = 0;
    document.querySelectorAll('img').forEach(function (img) {
      if (img.closest('[data-dcapp-mgr-closed]')) return;
      var d = img.getAttribute('data-original') || img.getAttribute('data-src');
      if (d && img.getAttribute('src') !== d) { img.setAttribute('src', d); n++; }
      try { img.loading = 'eager'; } catch (e) {}
    });
    return n;
  }

  // ---------- 자짤 (글쓰기 화면에 사진 자동 첨부) ----------
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function findFileInput() {
    // 디시 글쓰기 본문 사진 첨부 칸을 가장 먼저 (편집기 팝업 안의 칸은 뒤로)
    var main = document.querySelector('input[type="file"]#upload, input[type="file"][name="upload[]"]');
    if (main && !main.disabled) return main;
    var inputs = Array.prototype.filter.call(document.querySelectorAll('input[type="file"]'), function (i) {
      return !i.disabled;
    });
    var img = inputs.filter(function (i) {
      var a = (i.getAttribute('accept') || '').toLowerCase();
      return !a || a.indexOf('image') >= 0 || a.indexOf('.jpg') >= 0 || a.indexOf('.gif') >= 0;
    });
    return img[0] || inputs[0] || null;
  }
  async function attachImage(b64, name, mime, force) {
    var key = 'dcapp-autoimg:' + location.pathname;
    if (!force) {
      var last = 0;
      try { last = +(sessionStorage.getItem(key) || 0); } catch (e) {}
      if (Date.now() - last < 10 * 60 * 1000) return 'already';   // 새로고침해도 중복 첨부 방지
    }
    var input = null;
    for (var t = 0; t < 15 && !input; t++) {
      input = findFileInput();
      if (!input) await sleep(400);
    }
    if (!input) return 'noinput';
    try {
      var bin = atob(b64);
      var bytes = new Uint8Array(bin.length);
      for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
      var file = new File([bytes], name, { type: mime });
      var dt = new DataTransfer();
      dt.items.add(file);
      input.files = dt.files;
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
    } catch (e) {
      return 'error:' + e.message;
    }
    try { sessionStorage.setItem(key, String(Date.now())); } catch (e) {}
    return 'attached';
  }

  // ---------- 임시저장 (글쓰기 제목/본문 읽기·쓰기, 자동 저장) ----------
  function visible(el) { return !!(el && (el.offsetWidth || el.offsetHeight || el.getClientRects().length)); }
  function area(el) { var r = el.getBoundingClientRect(); return r.width * r.height; }
  function writeFields() {
    var texts = Array.prototype.filter.call(document.querySelectorAll('input'), function (i) {
      return ['text', 'search'].indexOf(i.type) >= 0 && !i.disabled && visible(i);
    });
    function label(i) { return ((i.name || '') + ' ' + (i.id || '') + ' ' + (i.getAttribute('placeholder') || '')).toLowerCase(); }
    var title = texts.filter(function (i) { return /subject|title|제목/.test(label(i)); })[0] ||
      texts.filter(function (i) { return !/name|nick|pass|pw|닉네임|비밀번호|search|keyword|검색/.test(label(i)); })[0] || null;
    var editables = Array.prototype.filter.call(document.querySelectorAll('[contenteditable="true"], [contenteditable=""]'), visible);
    var body = null, html = false;
    if (editables.length) {
      body = editables.sort(function (a, b) { return area(b) - area(a); })[0];
      html = true;
    } else {
      var tas = Array.prototype.filter.call(document.querySelectorAll('textarea'), function (t) { return !t.disabled && visible(t); });
      if (tas.length) body = tas.sort(function (a, b) { return area(b) - area(a); })[0];
    }
    return { title: title, body: body, html: html };
  }
  /// 글쓰기 제목 칸에 커서 (칸이 늦게 생기면 잠깐 기다렸다가 다시)
  function focusTitle(tries) {
    tries = tries || 0;
    var f = writeFields();
    if (!f.title) {
      if (tries < 10) setTimeout(function () { focusTitle(tries + 1); }, 300);
      return 'waiting';
    }
    // 이미 포커스가 있으면 다시 focus()해도 키보드를 띄우는 처리가 안 일어나서, 한 번 풀었다가 다시
    if (document.activeElement === f.title) f.title.blur();
    f.title.focus();
    try { f.title.scrollIntoView({ block: 'center' }); } catch (e) {}
    return 'focused';
  }
  /// 글쓰기 < > : 제목 ⇄ 내용 (내용 칸은 글 끝에 커서)
  function moveWriteFocus(forward) {
    var f = writeFields();
    var el = forward ? f.body : f.title;
    if (!el) return 'nofield';
    if (document.activeElement === el || (el.contains && el.contains(document.activeElement))) return 'same';
    el.focus();
    if (f.html && el === f.body) {
      try {
        var r = document.createRange(); r.selectNodeContents(el); r.collapse(false);
        var s = window.getSelection(); s.removeAllRanges(); s.addRange(r);
      } catch (e) {}
    } else if (el.setSelectionRange) {
      try { var n = el.value.length; el.setSelectionRange(n, n); } catch (e) {}
    }
    try { el.scrollIntoView({ block: 'center' }); } catch (e) {}
    return 'moved';
  }
  function getDraft() {
    var f = writeFields();
    return {
      ok: !!(f.title || f.body),
      title: f.title ? f.title.value : '',
      body: f.body ? (f.html ? f.body.innerHTML : f.body.value) : '',
      text: f.body ? (f.html ? txt(f.body) : f.body.value).slice(0, 200) : '',
      html: f.html
    };
  }
  function setField(el, v) {
    var proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    Object.getOwnPropertyDescriptor(proto, 'value').set.call(el, v);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }
  function setDraft(title, body, html) {
    var f = writeFields();
    if (!f.title && !f.body) return 'nofield';
    if (f.title && title != null) setField(f.title, title);
    if (f.body && body != null) {
      if (f.html) {
        f.body.innerHTML = html ? body : body.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/\n/g, '<br>');
        f.body.dispatchEvent(new Event('input', { bubbles: true }));
      } else {
        var plain = body;
        if (html) { var tmp = document.createElement('div'); tmp.innerHTML = body.replace(/<br\s*\/?>/gi, '\n'); plain = tmp.textContent; }
        setField(f.body, plain);
      }
    }
    return 'restored';
  }
  function clearDCTmpSave() {
    try {
      localStorage.removeItem('m_dc_tmpsave');
      localStorage.removeItem('m_dc_tmpsave_pending');
      sessionStorage.removeItem('m_dc_tmpsave_posted');
    } catch (e) {}
  }
  var autosaveTimer = null, lastDraftSig = '';
  function startAutosave() {
    clearDCTmpSave();
    if (autosaveTimer) return true;
    lastDraftSig = '';
    var d0 = getDraft();
    lastDraftSig = d0.title + '\u0000' + d0.body;   // 처음 열었을 때 상태는 저장하지 않음
    autosaveTimer = setInterval(function () {
      var d = getDraft();
      if (!d.ok) return;
      var sig = d.title + '\u0000' + d.body;
      if (sig === lastDraftSig) return;
      lastDraftSig = sig;
      if (!d.title.trim() && !d.text.trim()) return;
      post('draft', d);
    }, 15000);
    return true;
  }

  // ---------- 댓글창을 키보드 바로 위에 고정 (공식 앱처럼) ----------
  var dock = { el: null, ph: null };
  function isCommentField(el) {
    if (!el || el.nodeType !== 1) return false;
    if (/\/write/.test(location.pathname)) return false;          // 글쓰기 화면 본문은 제외
    if (!(el.tagName === 'TEXTAREA' || el.isContentEditable)) return false;
    // 댓글 수정 칸(디시 ⋯ 메뉴 → 수정)은 디시 수정 창 그대로 씀: 앱 댓글 입력창으로 가로채거나 읽기 전용으로 두지 않음
    if (el.classList.contains('comment-edit-caption') || (el.closest && el.closest('.comment-edit'))) return false;
    if (el.classList.contains('comment-caption')) return true;     // 디시 모바일 댓글칸
    var lab = ((el.name || '') + ' ' + (el.id || '') + ' ' + (el.getAttribute('placeholder') || '') + ' ' + clsOf(el)).toLowerCase();
    return /comment|cmt|reply|memo|댓글/.test(lab) || !!el.closest('[class*="comment"],[id*="comment"],[class*="cmt"]');
  }
  // 댓글 칸을 누르면 → 앱이 광고 차단을 끔 (등록 요청이 끝나거나 페이지를 벗어나면 다시 켬)
  var adPauseAt = 0;
  document.addEventListener('focusin', function (e) {
    if (!isCommentField(e.target) || Date.now() - adPauseAt < 3000) return;
    adPauseAt = Date.now();
    post('adpause', {});
  }, true);
  // 닉네임/비번/코드 칸을 눌렀을 때도 같은 댓글창으로 인식
  function commentFieldNear(el) {
    if (isCommentField(el)) return el;
    if (!el || el.tagName !== 'INPUT') return null;
    var cur = el.parentElement;
    for (var i = 0; cur && cur !== document.body && i < 6; i++, cur = cur.parentElement) {
      var tas = cur.querySelectorAll('textarea, [contenteditable="true"]');
      for (var j = 0; j < tas.length; j++) if (isCommentField(tas[j])) return tas[j];
    }
    return null;
  }
  function inputCount(el) {
    return Array.prototype.filter.call(el.querySelectorAll('input'), function (i) {
      return ['text', 'password', 'tel', 'number', ''].indexOf(i.type) >= 0 && visible(i);
    }).length;
  }
  function hasSubmit(el) {
    return Array.prototype.some.call(el.querySelectorAll('button, a, input[type="button"], input[type="submit"]'), function (b) {
      return /^\s*(등록|작성|확인)\s*$/.test(txt(b) || b.value || '');
    });
  }
  function containsList(el) {
    return !!el.querySelector('[data-dcapp-unit="comment"], ul[class*="comment"] > li, ol[class*="comment"] > li');
  }
  /// 댓글 입력 영역 고르기: 등록 버튼을 포함하는 가장 작은 박스에서 시작해서,
  /// 바로 위 부모가 닉네임/비번/코드 같은 입력칸을 더 담고 있을 때만 한 단계씩 넓힘
  /// (댓글 수·정렬 같은 머리글이나 댓글 목록은 포함하지 않음)
  function commentContainer(field) {
    var vh = window.innerHeight, best = null;
    var cur = field.parentElement;
    for (var i = 0; cur && cur !== document.body && i < 8; i++, cur = cur.parentElement) {
      if (cur.getBoundingClientRect().height > vh * 0.55 || containsList(cur)) break;
      if (hasSubmit(cur)) { best = cur; break; }
    }
    if (!best) {
      var form = field.closest('form');
      best = (form && form.getBoundingClientRect().height <= vh * 0.55) ? form : field.parentElement;
    }
    while (best.parentElement && best.parentElement !== document.body) {
      var p = best.parentElement;
      if (p.getBoundingClientRect().height > vh * 0.55 || containsList(p)) break;
      if (inputCount(p) <= inputCount(best)) break;
      best = p;
    }
    return best;
  }
  function positionDock() {
    positionTDock();
    if (!dock.el) return;
    var vv = window.visualViewport;
    var h = dock.el.offsetHeight;
    var top = vv ? vv.offsetTop + vv.height - h : window.innerHeight - h;
    dock.el.style.setProperty('top', Math.max(0, Math.round(top)) + 'px', 'important');
  }
  function dockOn(field) {
    var c = commentContainer(field);
    if (!c || dock.el === c) { positionDock(); return; }
    undock();
    var ph = document.createElement('div');            // 원래 자리가 비어서 화면이 튀지 않게
    ph.className = 'dcapp-dock-ph';
    ph.style.height = c.getBoundingClientRect().height + 'px';
    c.parentNode.insertBefore(ph, c);
    var bg = getComputedStyle(c).backgroundColor;
    if (!bg || bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent') bg = getComputedStyle(document.body).backgroundColor;
    if (!bg || bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent') bg = '#fff';
    var head = document.createElement('div');           // 공식 앱처럼 오른쪽 위 X 버튼
    head.className = 'dcapp-dock-head';
    head.innerHTML = '<span>댓글 작성</span><button type="button" class="dcapp-dock-close" aria-label="닫기">✕</button>';
    head.querySelector('button').addEventListener('click', function (e) {
      e.preventDefault(); e.stopPropagation();
      var a = document.activeElement;
      if (a && a.blur) a.blur();                          // 키보드 내리기
      undock();
    });
    c.insertBefore(head, c.firstChild);
    c.classList.add('dcapp-docked');
    c.style.setProperty('background-color', bg, 'important');
    dock.el = c; dock.ph = ph; dock.head = head;
    if (window.ResizeObserver) {                       // 댓글창 안 내용이 늘어나면 위치 다시 맞추기
      dock.ro = new ResizeObserver(function () { positionDock(); });
      dock.ro.observe(c);
    }
    positionDock();
  }
  function undock() {
    if (!dock.el) return;
    dock.el.classList.remove('dcapp-docked');
    dock.el.style.removeProperty('top');
    dock.el.style.removeProperty('background-color');
    if (dock.ph && dock.ph.parentNode) dock.ph.parentNode.removeChild(dock.ph);
    if (dock.head && dock.head.parentNode) dock.head.parentNode.removeChild(dock.head);
    if (dock.ro) { dock.ro.disconnect(); dock.ro = null; }
    dock.el = null; dock.ph = null; dock.head = null;
  }
  document.addEventListener('focusin', function (e) {
    if (cfg.dockComment === false || nativeCmtOn()) return;
    var f = commentFieldNear(e.target), tapped = e.target;
    // 포커스가 잡히는 순간 레이아웃을 바꾸면 iOS가 키보드를 안 띄워서, 키보드가 올라온 뒤에 붙임
    if (f) setTimeout(function () { if (document.activeElement === tapped) dockOn(f); }, 150);
  }, true);

  // 디시콘 버튼을 누르면 고정을 풀고(디시 원래 방식대로 목록이 펼쳐지게) 목록이 보이도록 스크롤
  function isDcconButton(el) {
    for (var cur = el, i = 0; cur && i < 4; i++, cur = cur.parentElement) {
      if (cur.nodeType !== 1) continue;
      var label = clsOf(cur) + ' ' + (cur.id || '') + ' ' + (cur.getAttribute('alt') || '') + ' ' +
                  (cur.getAttribute('title') || '') + ' ' + (cur.getAttribute('onclick') || '') + ' ' + txt(cur).slice(0, 10);
      if (/dccon|디시콘/i.test(label)) return true;
    }
    return false;
  }
  function revealDcconList(tries) {
    tries = tries || 0;
    var lists = Array.prototype.filter.call(document.querySelectorAll('[class*="dccon"], [id*="dccon"]'), function (el) {
      var r = el.getBoundingClientRect();
      return visible(el) && r.height > 80 && r.width > window.innerWidth * 0.5;
    });
    if (lists.length) {
      var target = lists.sort(function (a, b) { return area(b) - area(a); })[0];
      if (getComputedStyle(target).position !== 'fixed') target.scrollIntoView({ block: 'center', behavior: 'smooth' });
    } else if (tries < 8) {
      setTimeout(function () { revealDcconList(tries + 1); }, 150);
    }
  }
  document.addEventListener('click', function (e) {
    if (!dock.el) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (!t || !dock.el.contains(t) || !isDcconButton(t)) return;
    var a = document.activeElement;
    if (a && a.blur) a.blur();
    var formEl = dock.el;
    undock();
    setTimeout(function () {
      formEl.scrollIntoView({ block: 'start' });
      revealDcconList(0);
    }, 120);
  }, true);

  // 댓글 "등록"을 누르면 등록이 진행되도록 잠깐 기다렸다가 키보드 내리고 댓글창 원래 자리로
  document.addEventListener('click', function (e) {
    if (!dock.el) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    var b = t && t.closest && t.closest('button, a, input[type="submit"], input[type="button"]');
    if (!b || !dock.el.contains(b)) return;
    if (!/^\s*(등록|작성|확인)\s*$/.test(txt(b) || b.value || '')) return;
    setTimeout(function () {
      var a = document.activeElement;
      if (a && a.blur) a.blur();
      undock();
    }, 350);
  }, true);

  // ---------- 글쓰기: 사진·동영상·디시콘 등 편집 도구줄을 키보드 바로 위에 고정 ----------
  var tdock = { el: null, ph: null };
  function isWritePage() { return /\/write|\/board\/modify\/?$/.test(location.pathname); }
  function isWriteField(el) {
    if (!el || el.nodeType !== 1 || !isWritePage()) return false;
    var f = writeFields();
    return el === f.title || el === f.body || (f.body && f.body.contains(el)) || el.isContentEditable;
  }
  function editorToolbar() {
    var vh = window.innerHeight;
    // 1) 디시 글쓰기 도구 아이콘(사진·동영상·디시콘·유튜브…)이 모여 있는 줄
    var icons = Array.prototype.filter.call(
      document.querySelectorAll('.sp-write-form-icon, [class*="write-form-icon"]'), visible);
    if (icons.length) {
      var need = Math.min(3, icons.length);
      for (var cur = icons[0].parentElement, i = 0; cur && cur !== document.body && i < 6; i++, cur = cur.parentElement) {
        var cnt = icons.filter(function (b) { return cur.contains(b); }).length;
        if (cnt >= need) {
          return cur.getBoundingClientRect().height < vh * 0.25 ? cur : icons[0].parentElement;
        }
      }
    }
    // 2) 못 찾으면: 사진 첨부 칸 근처에서 버튼이 3개 이상 가로로 늘어선 낮은 줄
    var vw = window.innerWidth;
    var start = findFileInput();
    if (!start) return null;
    var best = null;
    for (var c = start, j = 0; c && c !== document.body && j < 6; j++, c = c.parentElement) {
      if (c.classList.contains('dcapp-docked')) break;
      var r = c.getBoundingClientRect();
      if (r.height > 90) break;
      var n = c.querySelectorAll('button, label, [role="button"]').length;
      if (r.width >= vw * 0.6 && n >= 3) best = c;
    }
    return best;
  }
  // 키보드 위에 붙인 글쓰기 도구줄 높이를 앱에 알림 (앱의 < > 버튼을 그 위로 올리려고)
  var tdockReported = -1;
  function reportTDock(h) {
    h = Math.round(h || 0);
    if (h === tdockReported) return;
    tdockReported = h;
    post('tdock', { h: h });
  }
  function positionTDock() {
    if (!tdock.el) { reportTDock(0); return; }
    var vv = window.visualViewport;
    var h = tdock.el.offsetHeight;
    reportTDock(h);
    var top = vv ? vv.offsetTop + vv.height - h : window.innerHeight - h;
    tdock.el.style.setProperty('top', Math.max(0, Math.round(top)) + 'px', 'important');
  }
  function tdockOn() {
    var bar = editorToolbar();
    if (!bar || tdock.el === bar) { positionTDock(); return; }
    tundock();
    var ph = document.createElement('div');
    ph.style.height = bar.getBoundingClientRect().height + 'px';
    bar.parentNode.insertBefore(ph, bar);
    var bg = getComputedStyle(document.body).backgroundColor;
    if (!bg || bg === 'rgba(0, 0, 0, 0)' || bg === 'transparent') bg = '#fff';
    bar.classList.add('dcapp-docked');
    bar.style.setProperty('background-color', bg, 'important');
    tdock.el = bar; tdock.ph = ph;
    positionTDock();
  }
  function tundock() {
    if (!tdock.el) return;
    tdock.el.classList.remove('dcapp-docked');
    tdock.el.style.removeProperty('top');
    tdock.el.style.removeProperty('background-color');
    if (tdock.ph && tdock.ph.parentNode) tdock.ph.parentNode.removeChild(tdock.ph);
    tdock.el = null; tdock.ph = null;
    reportTDock(0);
  }
  document.addEventListener('focusin', function (e) {
    if (cfg.dockComment === false) return;
    if (isWriteField(e.target)) tdockOn();
  }, true);
  document.addEventListener('focusout', function () {
    setTimeout(function () {
      if (tdock.el && !isWriteField(document.activeElement)) tundock();
    }, 250);
  }, true);
  // 댓글창 바깥을 누르면 원래 자리로
  // (키보드 위 ✓ 버튼을 없앴으므로 바깥을 누르면 키보드도 내려감)
  // 터치 시작 때 바로 풀면 누르는 도중에 레이아웃이 바뀌어 탭(답글 열기 등)이 씹힘 → 클릭이 끝난 뒤에 풀기
  document.addEventListener('click', function (e) {
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    if (dock.el && !(t && dock.el.contains(t))) {
      var a = document.activeElement;
      if (a && dock.el.contains(a) && a.blur) a.blur();
      undock();
    }
  }, true);
  if (window.visualViewport) {
    window.visualViewport.addEventListener('resize', positionDock);
    window.visualViewport.addEventListener('scroll', positionDock);
  }
  window.addEventListener('scroll', positionDock, { passive: true });

  // ---------- 스와이프 뒤로가기 보조: 가로로 스크롤되는 영역(말머리 탭 등)에서 시작한 스와이프는 무시 ----------
  var lastTouchInHScroll = false;
  function inHScroll(el) {
    for (var cur = el; cur && cur !== document.documentElement; cur = cur.parentElement) {
      if (cur.nodeType !== 1) continue;
      if (cur.scrollWidth > cur.clientWidth + 2) {
        var ox = getComputedStyle(cur).overflowX;
        if (ox === 'auto' || ox === 'scroll') return true;
      }
    }
    return false;
  }
  document.addEventListener('touchstart', function (e) {
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    lastTouchInHScroll = inHScroll(t);
    selAtTouch = hasSelection();
    selChangedInTouch = false;
  }, { capture: true, passive: true });

  // ---------- 영상·탐색바·슬라이더에서 시작한 가로 끌기는 뒤로가기가 아님 ----------
  // 유튜브처럼 다른 출처의 iframe 안에서 시작한 터치는 이 페이지가 받지 못하므로, 앱이 넘긴 손가락 자리(문서 좌표)가
  // 영상 영역 안인지로 판단. 소리 없이 되풀이되는 움짤·디시콘(탐색할 것이 없음)은 뒤로가기를 그대로 둠
  var SEEKABLE = 'video, audio, iframe, embed, object, input[type="range"], [role="slider"], .html5-video-player, .video-js, .plyr';
  function loopingPicture(el) {
    return el.tagName === 'VIDEO' && !el.controls && el.loop && (el.muted || el.hasAttribute('muted'));
  }
  function seekAt(px, py) {
    var x = px - window.scrollX, y = py - window.scrollY;
    return Array.prototype.some.call(document.querySelectorAll(SEEKABLE), function (el) {
      if (loopingPicture(el)) return false;
      var r = el.getBoundingClientRect();
      if (r.width < 2 || r.height < 2) return false;
      var pad = el.matches('input[type="range"], [role="slider"]') ? 14 : 0;      // 가느다란 슬라이더는 조금 넉넉하게
      return x >= r.left - pad && x <= r.right + pad && y >= r.top - pad && y <= r.bottom + pad;
    });
  }

  // ---------- 글자 선택(드래그) 중에는 스와이프 뒤로가기 안 함 ----------
  var selAtTouch = false, selChangedInTouch = false;
  function hasSelection() {
    var s = window.getSelection && window.getSelection();
    return !!(s && !s.isCollapsed && String(s).trim());
  }
  // 선택 손잡이를 끄는 동안에는 터치 이벤트 대신 선택 변경만 들어옴
  document.addEventListener('selectionchange', function () { if (hasSelection()) selChangedInTouch = true; });
  function textSelecting() { return selAtTouch || selChangedInTouch || hasSelection(); }

  // ---------- 댓글 새로고침: 디시 댓글 머리글의 ⟳ 버튼을 대신 눌러줌 ----------
  function commentRefreshButton() {
    // 댓글 헤더의 새로고침(sp-reload)은 숨겨 둬도 눌러지도록 먼저 찾음
    // 이미지 댓글(글 안 사진 밑 '댓글') 머리글에도 sp-reload가 있어서, 본댓글 상자 안 것만 고름 (이미지 댓글 새로고침을 누르면 이미지 댓글 양식이 열려 버림)
    var hiddenReload = document.querySelector('#comment_box .all-comment-tit .sp-reload');
    if (hiddenReload) return hiddenReload;
    var cands = document.querySelectorAll('[class*="refresh"], [class*="reload"], [onclick*="omment"], [href*="omment"]');
    for (var i = 0; i < cands.length; i++) {
      var c = cands[i];
      if (!visible(c)) continue;
      if (c.closest('[id^="img_comment_div"], [id^="img_comment_write_div"]')) continue;    // 이미지 댓글 쪽은 제외
      var label = (clsOf(c) + ' ' + (c.id || '') + ' ' + (c.getAttribute('onclick') || '') + ' ' + (c.getAttribute('href') || '')).toLowerCase();
      var inComment = !!c.closest('[class*="comment"], [id*="comment"]');
      if (/refresh|reload/.test(label) && (inComment || /comment|cmt/.test(label))) return c;
    }
    return null;
  }
  // 직접 연 PC 확인 페이지·모바일 확인 페이지도 자동 제출하지 않고 원래 폼을 팝업으로 쓴다.
  function isModifyPasswordPage() {
    return /\/board\/modify\/?$/.test(location.pathname) ||
      (/\/confirmpw\//.test(location.pathname) && (document.getElementById('mode') || {}).value === 'modify');
  }
  function presentModifyPassword() {
    if (!isModifyPasswordPage() || document.getElementById('subject') || document.getElementById('dcapp-modify-confirm')) return;
    var form = document.querySelector('form#password_confirm,form#board_pw_form');
    var pw = form && form.querySelector('input[type=password]');
    if (!pw || !document.body) return;
    var dialog = document.createElement('dialog');
    dialog.id = 'dcapp-modify-confirm';
    dialog.style.cssText = 'margin:auto;position:fixed;inset:0;width:min(352px,90vw);box-sizing:border-box;border:none;border-radius:16px;padding:16px';
    var style = document.createElement('style');
    style.textContent = '#dcapp-modify-confirm::backdrop{background:rgba(0,0,0,.5)}html.darkmode #dcapp-modify-confirm{background:#222;color:#fff}' +
      '#dcapp-modify-confirm :is(article,.no_memberwrap,.no_member_cont,.inner,.btn_box){width:auto!important;min-width:0!important;margin:0!important;border:none!important;padding:4px!important;height:auto!important;text-align:center!important}' +
      '#dcapp-modify-confirm input[type=password]{font-size:16px!important;width:100%!important;box-sizing:border-box!important}';
    var back = form.querySelector('.btn_grey,[onclick*="history.back"]');
    if (!back) {
      back = document.createElement('button'); back.type = 'button'; back.textContent = '취소';
      dialog.appendChild(back);
    }
    back.removeAttribute('onclick');
    back.onclick = dialog.oncancel = function (e) { e.preventDefault(); history.back(); };
    dialog.append(style, form);
    document.body.appendChild(dialog);
    dialog.showModal();
    var alert = window.alert;
    window.alert = function (msg) {
      alert.call(window, msg);
      if (pw.value && /비밀?번호|패스워드/.test(String(msg))) { pw.value = ''; history.back(); }
    };
  }
  // ---------- 글 수정·삭제 비밀번호 확인이 429(Too Many Attempts)로 막히면 → 잠시 뒤 확인 버튼을 자동으로 다시 누름 ----------
  // 디시 페이지는 이 오류를 처리하지 않아 화면이 그대로 멈춘 것처럼 보임
  var pwRetry = { n: 0, t: null, url: '' };
  window.addEventListener('dcapp-pw429', function () {
    if (isModifyPasswordPage()) return;
    var f = document.getElementById('board_pw_form'), pw = document.getElementById('board_pw');
    if (!f || !pw || !pw.value) return;
    if (pwRetry.url !== location.href) { pwRetry.url = location.href; pwRetry.n = 0; }
    if (pwRetry.t) return;                                   // 이미 다음 시도를 예약함 (연달아 온 429)
    if (pwRetry.n >= 300) { post('pw429end', {}); pwRetry.n = 0; return; }
    if (pwRetry.n % 10 === 0) post('pw429', { n: pwRetry.n });      // 10번마다 진행 상황 알림
    pwRetry.n++;
    pwRetry.t = setTimeout(function () {
      pwRetry.t = null;
      var b = document.body.contains(f) ? f.querySelector('button[type="submit"]') : null;
      if (b) b.click();
    }, 200);
  });
  // ---------- 댓글 등록이 429로 막히면 → 등록될 때까지 '댓글 새로고침 → 등록 버튼 다시 누르기' 반복 ----------
  var cmtRetry = { form: null, memo: '', tries: 0, on: false, url: '', timer: null, watchdog: null };
  function commentFormOf(el) {
    var f = el && el.closest ? el.closest('form') : null;
    return f && f.querySelector('textarea[name^="comment_memo"]') ? f : null;
  }
  // 사용자가 누른 댓글 등록 버튼의 양식을 기억 (본댓글·답글 어느 쪽인지)
  document.addEventListener('click', function (e) {
    if (cmtRetry.on || !e.isTrusted) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    var b = t && t.closest ? t.closest('button[type="submit"], .btn-comment-write') : null;
    var f = b && commentFormOf(b);
    if (f) cmtRetry.form = f;
  }, true);
  document.addEventListener('submit', function (e) {
    if (!cmtRetry.on && e.isTrusted && commentFormOf(e.target)) cmtRetry.form = e.target;
  }, true);
  function stopCmtRetry() {
    var wasOn = cmtRetry.on;
    clearCmtIntent();
    cmtRetry.on = false; cmtRetry.tries = 0; cmtRetry.refreshed = false; cmtRetry.waitingList = false; cmtRetry.tsWaitAt = 0;
    clearTimeout(cmtRetry.timer); clearTimeout(cmtRetry.watchdog);
    cmtRetry.timer = cmtRetry.watchdog = null;
    document.documentElement.classList.remove('dcapp-cmtretry');
    cmtRetry.askedCheck = false;
    hideAllCheck();                                       // 체크로 드러난 칸도 다시 숨김
    if (wasOn) post('cmtretry', { state: 'stop' });     // 앱의 '댓글을 다는 중' 말풍선을 내리게
  }
  // 다음 누르기 예약 (한 줄로만 — 429 연타를 막고 제한이 빨리 풀리도록 점진적 대기 + 지터 적용)
  var MAX_CMT_RETRY = 8;
  function scheduleCmtRetry() {
    if (!cmtRetry.on || cmtRetry.timer || cmtRetry.waitingList) return;
    if (cmtRetry.tries >= MAX_CMT_RETRY) {
      stopCmtRetry();
      return;
    }
    var wait = Math.min(15000, 3000 + Math.min(cmtRetry.tries, 5) * 2500) + Math.floor(Math.random() * 700);
    cmtRetry.timer = setTimeout(function () { cmtRetry.timer = null; retryCommentOnce(); }, wait);
  }
  // 댓글이 등록됐는데 목록에 안 나타나는 경우(가끔 디시가 새로 불러온 목록에 빠져 있음) → 앱이 글을 다시 불러오게
  // 디시가 코드(캡차)를 요구하면 → 앱 댓글 입력창에 코드 칸과 그림을 띄움 (로그인했어도 링크가 든 댓글 등은 코드를 요구함)
  // PC 미러: 댓글이 등록되면 아래 댓글칸에 비춰 둔 답글 글도 지움
  window.addEventListener('dcapp-pc-cmtdone', function (ev) {
    try { setReplyHint(null); } catch (e) {}
    rememberWebNick(ev.detail);
  });
  window.addEventListener('dcapp-cmtwrite', function (ev) {
    var d = ev.detail || {};
    if (d.status !== 200) return;
    if (new URLSearchParams(d.body || '').get('mode') === 'com_modify') return;     // 댓글 수정 저장은 디시 수정 창이 처리 (앱 입력창은 안 띄움)
    var j = null;
    try { j = JSON.parse(d.text || '{}'); } catch (e) { return; }
    if (!j || j.result !== false) return;
    var cause = String(j.cause || '');
    var captcha = cause === 'captcha', wrong = !captcha && cause.indexOf('코드') >= 0;
    if (!captcha && !wrong) return;
    var ta = composeTarget;
    if (!ta) return;
    setTimeout(function () {      // 디시가 코드 칸을 그릴 때까지 잠깐 기다림
      var tries = 0;
      (function poll() {
        var live = composeTarget;
        if (live && !document.body.contains(live)) {
          var ch = replyChOf(live);
          if (ch) {
            var li = document.querySelector('li[ch="' + ch + '"]');
            var area = li && openedReplyArea(li);
            if (area) { composeTarget = area; live = area; }
          }
        }
        composeInfo(live).then(function (info) {
          if ((info.code && info.codeImg) || ++tries >= 12) {
            post('cmtcaptcha', { img: info.codeImg || '', ph: info.codePh || '', wrong: wrong });
          } else {
            setTimeout(poll, 180);
          }
        });
      })();
    }, 600);
  });
  window.addEventListener('dcapp-cmtwrite', function (ev) {
    var d = ev.detail || {};
    if (d.status !== 200) return;
    var ok = false;
    try { var j = JSON.parse(d.text || '{}'); ok = j.result !== false && j.result !== 0 && j.result !== '0'; } catch (e) { return; }
    if (!ok) return;
    try { setReplyHint(null); } catch (e) {}
    post('cmtok', {});     // 앱 댓글 입력창 닫기
    var memo = '', nickIn = '';
    try {
      var q = new URLSearchParams(d.body || '');
      memo = (q.get('comment_memo') || '').replace(/\s+/g, ' ').trim();
      nickIn = q.get('comment_nick') || '';
      if (!nativeCmtOn() && q.get('comment_pw') && q.get('mode') !== 'com_modify') {
        var useDefault = q.get('use_gall_nickname') === '1';
        if (useDefault || nickIn) rememberWebNick(useDefault ? '' : nickIn);
      }
    } catch (e) {}
    var head = articleHead();
    var title = head ? txt(head.querySelector('.tit') || head).replace(/^\s*\[[^\]]*\]\s*/, '').trim() : '';
    if (!memo) { post('cmtwritten', { memo: '(디시콘)', nick: nickIn, ip: '', id: '', title: title }); return; }   // 디시콘만 단 댓글은 글자로 확인 못 함
    var key = memo.slice(0, 20);
    var page = location.href;
    function findMine() {
      var mine = null;
      Array.prototype.some.call(document.querySelectorAll('li.comment, li.comment-add'), function (li) {
        if ((li.textContent || '').replace(/\s+/g, ' ').indexOf(key) >= 0) { mine = li; return true; }
        return false;
      });
      return mine;
    }
    function written(mine) {
      // 작성한 댓글 기록: 쓴 신분(닉네임·IP·아이디)은 목록에 나온 내 댓글에서 읽음
      var who = mine ? identity({ el: mine, kind: 'comment' }) : { nick: nickIn, ip: '', id: '' };
      post('cmtwritten', { memo: memo.slice(0, 80), nick: who.nick || nickIn, ip: who.ip || '', id: who.id || '', title: title });
    }
    // 느린 연결에서는 목록 반영이 늦을 수 있어 2.5초 뒤 한 번 더 확인 — 그래도 없을 때만 앱이 글을 다시 불러옴 (전체 새로고침 최소화)
    setTimeout(function () {
      if (location.href !== page) return;
      var mine = findMine();
      if (mine) return written(mine);
      setTimeout(function () {
        if (location.href !== page) return;
        var mine2 = findMine();
        written(mine2);
        if (!mine2) post('cmtmissing', {});
      }, 2500);
    }, 2500);
  });
  window.addEventListener('dcapp-cmtwrite', function (ev) {
    var d = ev.detail || {};
    if (d.status === 200) clearCmtIntent();      // 등록이 끝남
    hideAllCheck();      // 등록 요청에 응답이 왔으니 체크로 드러났던 답글 칸은 다시 숨김 (확인 토큰은 한 번만 쓰임)
    if (d.status === 429) {
      // 앱 백그라운드 전송(BackgroundCommentRunner)이 이미 429 백오프 재시도를 모두 소진한 경우 JS 중첩 재시도 금지
      if (d.exhausted429) {
        stopCmtRetry();
        return;
      }
      if (!cmtRetry.on) {
        var memo = '';
        try { memo = new URLSearchParams(d.body || '').get('comment_memo') || ''; } catch (e) {}
        if (!memo || !cmtRetry.form || !document.body.contains(cmtRetry.form)) return;   // 디시콘 등 → 안 함
        cmtRetry.on = true; cmtRetry.memo = memo; cmtRetry.tries = 0; cmtRetry.url = location.href;
        document.documentElement.classList.add('dcapp-cmtretry');
        post('cmtretry', { state: 'start' });
      }
      clearTimeout(cmtRetry.watchdog);
      scheduleCmtRetry();
      return;
    }
    if (cmtRetry.on) {
      var ok = false;
      try { var j = JSON.parse(d.text || '{}'); ok = d.status === 200 && j.result !== false && j.result !== 0; } catch (e) { ok = d.status === 200; }
      if (ok) post('cmtretry', { state: 'done', tries: cmtRetry.tries });
      stopCmtRetry();      // 429가 아닌 다른 이유로 실패하면 디시 안내를 보여주고 멈춤
    }
  });
  function tsNeedsCheck() {
    try {
      if (typeof dcTs === 'undefined' || !dcTs) return false;
      if (typeof turnstile !== 'undefined' && dcTs.id !== null && turnstile.getResponse(dcTs.id)) return false;   // 이미 통과
      if (dcTs.state === 'interactive') return true;
      // 상태 이름이 달라도 체크박스가 화면에 실제로 떠 있으면(통과 상태가 아니면) 체크가 필요한 것으로 봄
      if (/^ok/.test(dcTs.state || '')) return false;
      var h = dcTs.host;
      if (h && h.isConnected) {
        var fr = h.querySelector ? h.querySelector('iframe') : null;
        var r = (fr || h).getBoundingClientRect();
        if (r.width > 20 && r.height > 20 && getComputedStyle(h).visibility !== 'hidden') return true;
      }
      return false;
    } catch (e) { return false; }
  }
  function retryCommentOnce() {
    if (!cmtRetry.on) return;
    var f = cmtRetry.form;
    if (location.href !== cmtRetry.url || !f || !document.body.contains(f)) { stopCmtRetry(); return; }
    var ta = f.querySelector('textarea[name^="comment_memo"]');
    if (ta && !ta.value.trim()) {
      ta.value = cmtRetry.memo;
      ta.dispatchEvent(new Event('input', { bubbles: true }));
    }
    // Cloudflare 체크박스가 뜬 상태 → 사용자가 체크할 때까지 누르지 않고 기다림 (체크되면 바로 이어서 누름)
    if (tsNeedsCheck()) {
      var nowC = Date.now();
      if (!cmtRetry.askedCheck) {
        cmtRetry.askedCheck = true; cmtRetry.checkAt = nowC; cmtRetry.revealAt = nowC;
        try { revealCheck(f); } catch (e) {}
        markCmtIntent();
        post('cmtretry', { state: 'check' });
      } else if (nowC - cmtRetry.checkAt < CHECK_LIMIT_MS && nowC - cmtRetry.revealAt >= 1000 && tsShown(tsHost()) === 'hidden') {
        // 체크박스가 가려졌거나 다른 칸으로 옮겨졌으면 다시 찾아 드러냄 (처음 체크를 요청한 뒤 90초 안에서만)
        cmtRetry.revealAt = nowC;
        try { revealCheck(f); } catch (e) {}
      }
      clearTimeout(cmtRetry.watchdog);
      cmtRetry.timer = setTimeout(function () { cmtRetry.timer = null; retryCommentOnce(); }, 100);
      return;
    }
    var resumed = cmtRetry.askedCheck;      // Cloudflare 체크를 기다리다 끝난 것 → 앱 말풍선을 다시 켬
    cmtRetry.askedCheck = false; cmtRetry.checkAt = 0; cmtRetry.revealAt = 0;
    if (resumed) post('cmtretry', { state: 'start' });
    // 429 재시도 중에는 추가 GET(/ajax/response-comment)을 보내면 동일 IP 요청 제한이 연장되므로 목록 새로고침을 하지 않음
    cmtRetry.refreshed = false;
    // 보안 확인이 아직 돌고 있으면(토큰 없음) 끝날 때까지 기다렸다가 누름 — 빈 토큰으로 보내면 디시가 '진행 중' 거절하고 위젯을 처음부터 다시 돌림
    if (tsIsPendingNoToken()) {
      if (!cmtRetry.tsWaitAt) cmtRetry.tsWaitAt = Date.now();
      if (Date.now() - cmtRetry.tsWaitAt < 50000) {
        clearTimeout(cmtRetry.watchdog);
        cmtRetry.timer = setTimeout(function () { cmtRetry.timer = null; retryCommentOnce(); }, 300);
        return;
      }
    }
    cmtRetry.tsWaitAt = 0;
    var btn = f.querySelector('button.btn-comment-write, button[type="submit"], input[type="submit"]');
    cmtRetry.tries++;
    if (btn) btn.click();
    else if (f.requestSubmit) f.requestSubmit();
    else { stopCmtRetry(); return; }
    // 디시가 Cloudflare 체크를 기다리다 보내지 않는 등 응답이 안 오면 → 25초 뒤 다시 누름
    clearTimeout(cmtRetry.watchdog);
    cmtRetry.watchdog = setTimeout(scheduleCmtRetry, 25000);
  }

  // ---------- 등록을 막는 안내 창(#ip_not_popup · PC/모바일 통신사 IP 제한 팝업 등) → 앱으로 문구를 넘김 ----------
  var lastIpPopMsg = '', lastIpPopAt = 0;
  function ipBlockPopupMsg(el) {
    if (!el || el.nodeType !== 1 || (el.closest && el.closest('#dcapp-style'))) return '';
    var isLegacyId = el.id === 'ip_not_popup';
    var cs = getComputedStyle(el);
    if (isLegacyId) {
      // #ip_not_popup은 CSS로 display:none!important가 걸려 있어 인라인 display로 노출 여부를 판별
      if (!el.style.display || el.style.display === 'none') return '';
    } else {
      var pcm = document.documentElement.classList.contains('dcapp-pcm') || document.documentElement.classList.contains('dcapp-pcm-live');
      if (cs.display === 'none' || (!pcm && cs.visibility === 'hidden')) return '';
      var r = el.getBoundingClientRect();
      if (r.width < 40 || r.height < 20) return '';
    }
    var txts = el.querySelectorAll('.txt, .txtbox, #ip_not_msg, #ip_not_time');
    var msg = (txts.length
      ? Array.prototype.map.call(txts, function (e) { return (e.innerText || e.textContent || '').trim(); }).filter(Boolean).join(' ')
      : (el.innerText || el.textContent || '').trim())
      .replace(/IP 오류 신고/g, '').replace(/\s+확인\s*$/, '').replace(/\s+/g, ' ').trim();
    if (!msg) return '';
    if (isLegacyId) return msg;
    // 이어쓰기 안내(글 제목이 보임)·댓글 알림 팝업에 같은 낱말이 들어 있어도 차단 안내가 아님
    if (msg.indexOf('작성 중이던 글이 있습니다') >= 0 || /^\[(?:댓글|답글|대댓글|내\s*글|알림|추천|쪽지)\]/.test(msg)) return '';
    // 일반 팝업(임시저장·설정 등)은 제외하고 IP·통신사·VPN 제한 팝업만 차단 안내로 전달
    return /\[통신사\s*IP\s*제한\]|통신사\s*(?:IP|아이피)|VPN\s*IP|IP\s*오류\s*신고|(?:\bIP\b|아이피)\s*(?:차단|제한|금지|불가)/i.test(msg)
      ? msg.slice(0, 300) : '';
  }
  /// 글쓰기 화면: 상자의 id·class와 상관없이 통신사 IP 제한 문구가 보이는 떠 있는 상자를 찾음
  /// (본문 편집기·입력 칸·앱이 만든 칸·이어쓰기 안내·알림 팝업은 제외)
  function carrierBlockBox() {
    if (!isWritePage() || !document.body) return null;
    var walk = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT), n;
    while ((n = walk.nextNode())) {
      if (!/통신사\s*(?:IP|아이피)/i.test(n.nodeValue)) continue;
      var e = n.parentElement;
      if (!e || e.closest('script,style,noscript,template,textarea,input,select,[contenteditable],.note-editor,[id^="dcapp-"],[id*="alarm"],[class*="alarm"],[id*="noti"]:not([id^="ip_not"]),[class*="noti"]')) continue;
      for (var box = e; box && box !== document.body; box = box.parentElement) {
        if (!/^(absolute|fixed)$/.test(getComputedStyle(box).position)) continue;
        var t = (box.innerText || box.textContent || '').replace(/\s+/g, ' ').trim(), r = box.getBoundingClientRect();
        if (t.length < 400 && /불가|제한|차단|금지|수\s*없/.test(t) && t.indexOf('작성 중이던 글이 있습니다') < 0 &&
            !/^\[(?:댓글|답글|대댓글|내\s*글|알림|추천|쪽지)\]/.test(t) && r.width >= 40 && r.height >= 20) return box;
        break;
      }
    }
    return null;
  }
  function checkIpPopup() {
    if (checkKnownIpPopup()) return true;
    var box = carrierBlockBox(), msg = box && ipBlockPopupMsg(box);
    return msg ? reportIpPopup(box, msg) : false;
  }
  function reportIpPopup(host, msg) {
    host.style.setProperty('display', 'none', 'important');
    if (typeof pcRevealTimer !== 'undefined' && pcRevealTimer) { clearTimeout(pcRevealTimer); pcRevealTimer = 0; }
    var now = Date.now();
    if (msg === lastIpPopMsg && now - lastIpPopAt < 1500) return true;
    lastIpPopMsg = msg; lastIpPopAt = now;
    post('banned', { msg: msg });
    return true;
  }
  function checkKnownIpPopup() {
    var sels = ['#ip_not_popup', '.pop_content.error_report', '.ip-report-layer', '.layer-center-popup', '.pop_wrap'];
    for (var i = 0; i < sels.length; i++) {
      var els = document.querySelectorAll(sels[i]);
      for (var j = 0; j < els.length; j++) {
        var el = els[j];
        var msg = ipBlockPopupMsg(el);
        if (!msg) continue;
        var host = (el.closest && el.closest('#ip_not_popup, .layer-center-popup, .pop_wrap')) || el;
        return reportIpPopup(host, msg);
      }
    }
    return false;
  }
  // 안내 창이 있는 페이지에서 style/class 변경 + body에 동적 추가(ip_not_pop 등)를 함께 감지
  var ipPopWatched = null, ipBodyWatched = false, ipPopTimer = 0;
  function watchIpPopup() {
    var pop = document.getElementById('ip_not_popup');
    if (pop && pop !== ipPopWatched) {
      ipPopWatched = pop;
      new MutationObserver(function () { try { checkIpPopup(); } catch (e) {} }).observe(pop, { attributes: true, attributeFilter: ['style', 'class'] });
    }
    if (!ipBodyWatched && document.body && (isWritePage() || /\/board\/view|\/board\/|\/mini\/|\/person\//.test(location.pathname))) {
      ipBodyWatched = true;
      new MutationObserver(function (muts) {
        for (var i = 0; i < muts.length; i++) {
          var added = muts[i].addedNodes;
          for (var j = 0; j < added.length; j++) {
            var n = added[j];
            if (!n || n.nodeType !== 1) continue;
            if (n.id === 'ip_not_popup' || (n.matches && n.matches('.layer-center-popup, .pop_wrap, .pop_content.error_report, .ip-report-layer')) ||
                (n.querySelector && n.querySelector('#ip_not_popup, .pop_content.error_report, .ip-report-layer'))) {
              try {
                if (n.id === 'ip_not_popup' && n !== ipPopWatched) {
                  ipPopWatched = n;
                  new MutationObserver(function () { try { checkIpPopup(); } catch (e) {} }).observe(n, { attributes: true, attributeFilter: ['style', 'class'] });
                }
                checkIpPopup();
                setTimeout(function () { try { checkIpPopup(); } catch (e) {} }, 60);
              } catch (e) {}
              return;
            }
          }
        }
      }).observe(document.body, { childList: true });
    }
    // 이미 있던 상자가 나중에 보이게만 바뀌면 위 감시에 안 걸림 → 글쓰기 화면에서는 주기적으로도 확인
    if (!ipPopTimer && isWritePage()) ipPopTimer = setInterval(function () { try { checkIpPopup(); } catch (e) {} }, 700);
    try { checkIpPopup(); } catch (e) {}
  }
  watchIpPopup();

  // ---------- 댓글 등록 요청은 앱이 보냄 (등록 중에 다른 글로 가도 끊기지 않게) ----------
  // 디시의 댓글(글자·디시콘·글자콘·이미지 댓글) 등록: ① /ajax/access(com_submit)로 확인 키를 받고 ② 그 성공 처리 안에서 바로 /ajax/comment-write
  // 디시 등록 함수를 부르는 동안에만 ①에 '자리표시 키'로 곧바로 답해 ②의 본문을 만들게 하고, ②는 앱에 넘김
  // → 앱이 진짜 키를 받아 ②를 보내고, 이 페이지가 남아 있으면 결과를 돌려줘 디시의 원래 처리(목록 새로 받기·안내)를 이어감
  var CMT_KEY = '__DCAPP_BLOCK_KEY__';
  var cmtCap = null;      // 지금 디시 등록 함수를 부르는 중
  var cmtJobs = {};       // 앱이 보내는 중인 등록: id → { body, done }
  /// PC 디시(gall·www) 페이지. 앱 전송·앱 댓글 입력창은 모바일 페이지의 함수·API에 기대므로 PC에서는 디시 기본 동작을 씀
  function isPCPage() { return /^(gall|www)\.dcinside\.com$/.test(location.hostname); }
  function bgCommentOn() {
    if (isPCPage()) return false;
    return cfg.bgComment === true && !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dcapp);
  }
  function cmtTransport(options) {
    if (!cmtCap || String(options.type || '').toUpperCase() !== 'POST') return;
    var cap = cmtCap, path = '';
    try { path = new URL(String(options.url || ''), location.href).pathname; } catch (e) { return; }
    if (path === '/ajax/access' && options.data === 'token_verify=com_submit') {
      return {
        send: function (headers, done) {
          cap.access = true;
          done(200, 'success', { text: JSON.stringify({ result: true, Block_key: CMT_KEY }) }, 'content-type: application/json');
        },
        abort: function () {}
      };
    }
    if (path !== '/ajax/comment-write' || !cap.access) return;
    cap.access = false;
    options.timeout = 0;      // 제한 시간은 앱이 정함 (페이지가 먼저 포기하면 올라간 댓글을 또 쓰게 됨)
    return {
      send: function (headers, done) {
        var id = 'cmt' + Date.now().toString(36) + Math.random().toString(36).slice(2, 8);
        var body = String(options.data || ''), q = new URLSearchParams(body);
        var head = articleHead();
        var title = head ? txt(head.querySelector('.tit') || head).replace(/^\s*\[[^\]]*\]\s*/, '').trim() : '';
        cmtJobs[id] = { body: body, done: done };
        try {
          window.webkit.messageHandlers.dcapp.postMessage({
            type: 'cmtsubmit', id: id, page: location.href, ua: navigator.userAgent, headers: headers, body: body,
            chk: document.cookie.indexOf('cmtw_chk=' + CMT_KEY) >= 0,
            memo: (q.get('comment_memo') || '').slice(0, 4000), nick: q.get('comment_nick') || '',
            mode: q.get('mode') || '', dccon: !!q.get('detail_idx'), title: title
          });
        } catch (e) {
          delete cmtJobs[id];
          done(0, 'error', { text: '' }, '');
        }
      },
      abort: function () {}
    };
  }
  /// 디시 등록 함수를 감싸 그 안에서 나가는 요청만 앱으로 (수정 저장·추첨 댓글 등 다른 요청은 그대로)
  // ---------- IP 차단 때문에 켠 VPN: 다른 갤러리에 댓글을 보내기 직전에 앱이 끄도록 요청을 잠깐 붙잡음 (PC 화면) ----------
  var VPN_GATE_URL = /\/board\/forms\/(comment_submit|image_comment_submit)|\/dccon\/insert_icon|\/txtcon\/insert/;
  var vpnWaits = {}, vpnHeld = {};
  /// VPN을 끄면 앱이 웹 네트워크 프로세스를 다시 띄움. 페이지가 그 사실을 처리하기 전에 보내면 죽은 연결로 나가 '연결 끊김'이 됨
  /// → 한 박자 쉰 뒤 아무것도 바꾸지 않는 HEAD 요청이 될 때까지 기다림 (등록 요청 자체는 되풀이하지 않음)
  function whenNetworkReady(go, fail) {
    var tries = 0, finished = false;
    function end(callback) { if (!finished) { finished = true; callback(); } }
    function probe() {
      var stop = window.AbortController ? new AbortController() : null;
      var t = setTimeout(function () { if (stop) stop.abort(); }, 2000);
      fetch('/favicon.ico?dcapp=' + Date.now(), { method: 'HEAD', cache: 'no-store', signal: stop ? stop.signal : undefined })
        // 어떤 답이든 서버가 답하면 새 연결이 된 것 (아이콘이 403·404가 되어도 댓글이 막히지 않게). 5xx·프록시 인증 요구·네트워크 오류만 실패
        .then(function (res) { return res.status < 500 && res.status !== 407; }, function () { return false; })
        .then(function (ready) {
          clearTimeout(t);
          if (ready) end(go);
          else if (++tries < 12) setTimeout(probe, 300);
          else end(fail);
        });
    }
    setTimeout(probe, 250);
  }
  function installVpnGate() {
    var jq = window.jQuery;
    if (!isPCPage() || !jq || !jq.ajax || jq.ajax.__dcappGate) return;
    var orig = jq.ajax;
    var gated = function (url, options) {
      var o = typeof url === 'object' ? url : Object.assign({}, options, { url: url });
      if (!o || !VPN_GATE_URL.test(String(o.url || ''))) return orig.apply(this, arguments);
      var hasBridge = !!(window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.dcapp);
      var data = typeof o.data === 'string' ? o.data : '';
      if (o.data && typeof o.data === 'object') {
        try {
          if (o.data instanceof URLSearchParams) data = o.data.toString();
          else if (Array.isArray(o.data) || jq.isPlainObject(o.data)) {
            var sorted = Object.create(null);
            Object.keys(o.data).sort().forEach(function (k) { sorted[k] = o.data[k]; });
            data = jq.param(Array.isArray(o.data) ? o.data : sorted, o.traditional);
          }
        } catch (e) { data = ''; }
      }
      if (/mode=com_modify|input_type=write/.test(data)) return orig.apply(this, arguments);
      var key = data ? o.url + '|' + data : '';
      if (key && vpnHeld[key]) return vpnHeld[key];      // 붙잡아 둔 사이에 같은 등록을 또 누름 → 한 번만 보냄
      var self = this, args = arguments;
      // 디시 PC의 댓글 등록은 동기(async:false) 요청 → prompt로 물어 앱이 VPN을 끌지 정할 때까지 페이지를 세워 둠
      var ticket = '', sync = o.async === false;
      if (sync && hasBridge) {
        var answer = '';
        try { answer = window.prompt('__dcapp_vpngate__') || ''; } catch (e) {}
        if (/^sync[0-9a-f-]+$/i.test(answer)) {      // 끌 VPN이 없음 → 디시가 하던 대로 바로 보냄
          try { return orig.apply(self, args); } finally { if (answer) post('vpnsent', { id: answer }); }
        }
        if (/^wait:sync[0-9a-f-]+$/i.test(answer)) ticket = answer.slice(5);
      }
      var done = jq.Deferred(), promise = done.promise(), timer = 0, sent = false;
      promise.abort = function () {};
      if (key) vpnHeld[key] = promise;
      function finish() {
        if (key) delete vpnHeld[key];
        if (ticket) post('vpnsent', { id: ticket });
      }
      function unavailable() {
        if (sent) return;
        sent = true;
        finish();
        var msg = '연결을 확인하지 못해 댓글을 보내지 않았어요. 잠시 후 다시 시도해 주세요.';
        var xhr = { status: 0, statusText: 'error' };
        if (typeof o.error === 'function') o.error.call(o.context || o, xhr, 'error', msg);
        done.reject(xhr, 'error', msg);
        if (typeof o.complete === 'function') o.complete.call(o.context || o, xhr, 'error');
        window.alert(msg);
      }
      var send = function () {
        if (sent) return;      // 어떤 경로로 불려도 등록은 한 번만
        sent = true;
        clearTimeout(timer);
        try {
          var x = orig.call(self, o);
          x.done(done.resolve).fail(done.reject);
          x.always(finish);
        } catch (e) { finish(); done.reject(); }
      };
      if (!hasBridge) { unavailable(); return promise; }
      if (sync) { if (ticket) whenNetworkReady(send, unavailable); else unavailable(); return promise; }      // VPN을 끈 직후: 새 연결이 되는지 확인한 뒤에
      ticket = 'gate' + Date.now().toString(36) + Math.random().toString(36).slice(2, 8);
      vpnWaits[ticket] = function (result) {
        delete vpnWaits[this.id];
        clearTimeout(timer);
        if (result === 'released') whenNetworkReady(send, unavailable);
        else if (result === 'unnecessary') send();
        else unavailable();
      }.bind({ id: ticket });
      var asked = ticket;
      timer = setTimeout(function () { if (vpnWaits[asked]) vpnWaits[asked]('failed'); }, 20000);
      post('vpngate', { id: asked });
      return promise;
    };
    gated.__dcappGate = true;
    jq.ajax = gated;
  }
  function installCmtCapture() {
    var jq = window.jQuery;
    if (!jq || !jq.ajaxTransport) return;
    if (!jq.__dcappCmtT) { jq.__dcappCmtT = true; jq.ajaxTransport('+*', cmtTransport); }
    ['comment_write_ok', 'insertDcconComment'].forEach(function (name) {
      var orig = window[name];
      if (typeof orig !== 'function' || orig.__dcappCap) return;
      var wrapped = function (first) {
        var edit = name === 'comment_write_ok' && /modify/.test(String((first && first.id) || ''));
        if (edit || !bgCommentOn()) return orig.apply(this, arguments);
        var prev = cmtCap;
        cmtCap = { access: false };
        try { return orig.apply(this, arguments); } finally { cmtCap = prev; }
      };
      wrapped.__dcappCap = true;
      window[name] = wrapped;
    });
  }
  /// 앱이 보낸 결과를 받음. 이 페이지에서 보낸 등록이 아니면 false (그때는 앱이 마무리)
  /// late: 이미 떠난 글(다른 글로 가는 중·뒤로 가기로 되살아남)에 알려 주는 것 → 디시 화면만 정리하고 앱 알림·기록은 하지 않음
  function nativeCmtDone(p) {
    var job = p && cmtJobs[p.id];
    if (!job) return false;
    delete cmtJobs[p.id];
    if (p.status === 200 || p.late) clearCmtIntent();
    var jq = window.jQuery;
    if (p.key && jq) { try { jq('#con_key').attr('value', p.key); } catch (e) {} }
    var failed = true;
    try { var res = JSON.parse(p.text || '').result; failed = p.status !== 200 || res === false || res === 0 || res === '0'; } catch (e) {}
    var status = p.late && failed ? 0 : p.status;      // 떠난 글의 실패는 앱이 알리므로 디시 안내창 없이 '등록 중' 표시만 걷음
    // 웹 댓글칸으로 썼는데 연결이 끊기면 디시의 '다시 시도해 주세요' 안내가 뜨게 (앱 입력창은 앱이 알림)
    var why = status === 200 ? 'success' : (status === 0 && !p.late && !nativeCmtOn() ? 'timeout' : 'error');
    try { job.done(status, why, { text: p.text || '' }, 'content-type: ' + (p.contentType || 'application/json')); } catch (e) {}
    if (!p.late) {
      // 페이지가 직접 보낸 것과 같은 알림: 429 자동 재등록·코드 칸·입력창 닫기·작성 기록·광고 차단 다시 켜기
      var body = job.body.split(CMT_KEY).join(p.key || '');
      window.dispatchEvent(new CustomEvent('dcapp-netlog', { detail: { url: '/ajax/comment-write (앱이 보냄)', status: p.status, body: p.text || '' } }));
      window.dispatchEvent(new CustomEvent('dcapp-cmtwrite', { detail: { status: p.status, body: body, text: p.text || '', exhausted429: !!p.exhausted429 } }));
      post('cmtdone', { status: p.status });
    }
    return true;
  }
  window.addEventListener('pageshow', function (e) {
    var ids = Object.keys(cmtJobs);
    if (e.persisted && ids.length) post('cmtjobsync', { ids: ids });
  });

  // ---------- 앱 댓글 입력창: 댓글 칸을 누르면 웹 키보드 대신 앱 입력창을 띄움 ----------
  // 등록은 앱이 디시 댓글 양식에 채워서 디시 페이지가 처리 (Cloudflare 체크·429 재시도도 그대로)
  var composeTarget = null;
  function nativeCmtOn() { return (!isPCPage() || window.__dcappMirror === true) && cfg.nativeComment !== false && !/\/write/.test(location.pathname); }
  function replyNickOf(ta) {
    var box = ta.closest ? ta.closest('[id^="comment_addDiv"]') : null;
    if (!box) return '';
    var ch = String(box.id).replace('comment_addDiv', '');
    var li = document.querySelector('li[ch="' + ch + '"]');
    var n = li ? li.querySelector('.nick') : null;
    return n ? (n.textContent || '').replace(/\s+/g, ' ').trim() : '';
  }
  function replyChOf(ta) {
    var box = ta.closest ? ta.closest('[id^="comment_addDiv"]') : null;
    return box ? String(box.id).replace('comment_addDiv', '') : '';
  }
  async function composeInfo(ta) {
    var form = ta.closest('form');
    // 대댓글 칸은 디시가 입력칸 이름 뒤에 _reple을 붙임 (comment_nick_reple 등)
    function f(n) { return form ? (form.querySelector('input[name="' + n + '"]') || form.querySelector('input[name="' + n + '_reple"]')) : null; }
    var nick = f('comment_nick'), pw = f('comment_pw'), code = f('captcha_codeC');
    // 코드 칸은 보안 코드가 필요한 갤러리에서만 양식에 생김. 숨겨져 있어도 코드 입력이 필요하므로 존재 여부로 판단
    var codeOn = !!code, img = null;
    if (codeOn) {
      var im = form.querySelector('.code img') || document.querySelector('#code_img_reple, #code_img');
      if (im && im.src) {
        try {
          var blob = await (await fetch(im.src, { credentials: 'include' })).blob();
          img = await new Promise(function (res) { var r = new FileReader(); r.onload = function () { res(r.result); }; r.readAsDataURL(blob); });
        } catch (e) {}
      }
    }
    return {
      reply: ta.id !== 'comment_memo', replyNick: replyNickOf(ta), ch: replyChOf(ta), text: ta.value || '',
      anon: !!(nick || pw), nick: nick ? nick.value : '', pw: pw ? pw.value : '',
      galleryNick: nick && pw ? (form.dataset.galleryNick || mobileGalleryNick()) : '',
      nickLocked: !!(nick && (nick.disabled || nick.readOnly)), code: codeOn, codeImg: img,
      codePh: code ? (code.getAttribute('placeholder') || '') : '',
      codeLen: code ? (parseInt(code.getAttribute('maxlength'), 10) || 0) : 0
    };
  }
  /// 사용자가 댓글을 쓰려 하거나 등록을 시도한 시각 (이때만 보조 체크 카드를 띄움. 그냥 글을 읽는 중 디시가 Turnstile을 미리 불러와 interactive가 돼도 띄우지 않음)
  var cmtIntentAt = 0;
  /// 등록 버튼을 눌러 전송·재시도가 대기 중일 때만 true (입력창을 연 것만으로는 아님). 등록이 끝나면 clearCmtIntent
  function markCmtIntent() {
    cmtIntentAt = Date.now();
    try { if (window.__machuplugin001MarkSubmit) window.__machuplugin001MarkSubmit(); } catch (e) {}
  }
  function clearCmtIntent() {
    cmtIntentAt = 0;
  }
  function cmtIntentRecent() { return cmtIntentAt > 0 && Date.now() - cmtIntentAt < 120000; }
  function composeFor(ta) {
    // 체크박스를 눌러야 하는 동안에는 입력창을 열지 않음 (입력창이 체크박스를 가림). 대신 안내만 다시 띄움
    if (tsCheckActive()) { post('cmtcheckhint', {}); return; }      // 안내만 (쓰던 입력창은 건드리지 않음)
    composeTarget = ta;
    composeInfo(ta).then(function (info) { if (composeTarget === ta && !document.documentElement.classList.contains('dcapp-pcts-open')) post('cmtcompose', info); });
  }
  // 댓글 칸은 읽기 전용으로 두어 눌러도 웹 키보드가 안 뜨게 (앱 입력창이 대신 뜸)
  // 듀오 옆 세로 줄(시계·배터리) 폭을 설정값이 아니라 화면에서 직접 잼 — 접기/펴기·회전으로 바뀌어도 맞게 (안전 영역 값 env로 읽음)
  function sideColumnNow() {
    try {
      if (Math.min(screen.width, screen.height) <= 450) return false;      // 옆 세로 줄은 듀오에만 (일반 아이폰 가로의 옆 안전 영역은 아님)
      var probe = document.getElementById('dcapp-sideprobe');
      if (!probe) {
        probe = document.createElement('div');
        probe.id = 'dcapp-sideprobe';
        probe.style.cssText = 'position:fixed;left:0;top:0;width:0;height:0;visibility:hidden;pointer-events:none;padding-left:env(safe-area-inset-left);padding-right:env(safe-area-inset-right)';
        (document.body || document.documentElement).appendChild(probe);
      }
      var cs = getComputedStyle(probe);
      return Math.max(parseFloat(cs.paddingLeft) || 0, parseFloat(cs.paddingRight) || 0) >= 40;
    } catch (e) { return false; }
  }
  window.addEventListener('resize', function () { try { markCommentFieldsReadonly(); } catch (e) {} });
  window.addEventListener('orientationchange', function () { setTimeout(function () { try { markCommentFieldsReadonly(); } catch (e) {} }, 300); });
  /// 댓글 등록·재시도 상태를 아래 댓글 입력 바(입력칸) 안에 보여 줌. text가 비면 끔. 입력칸을 찾아 보였으면 true (앱이 못 찾으면 위쪽 안내로 대신함)
  var cmtBusyTimer = 0;
  function setCmtBusy(text) {
    var ta = document.getElementById('comment_memo');
    var form = ta && (ta.form || ta.closest('form') || ta.parentElement);
    document.querySelectorAll('.dcapp-cmt-busy').forEach(function (x) {
      if (x === form && text) return;
      x.classList.remove('dcapp-cmt-busy');
      x.removeAttribute('data-dcapp-busy');
    });
    if (!text || !form || !ta.offsetParent) {
      if (cmtBusyTimer) { clearInterval(cmtBusyTimer); cmtBusyTimer = 0; }
      return false;
    }
    function place() {
      var f = document.querySelector('.dcapp-cmt-busy');
      var t = document.getElementById('comment_memo');
      if (!f || !t) return;
      var fr = f.getBoundingClientRect(), tr = t.getBoundingClientRect(), cs = getComputedStyle(t);
      var bg = cs.backgroundColor;
      if (!bg || bg === 'transparent' || /rgba\(.*,\s*0\)$/.test(bg)) bg = document.documentElement.classList.contains('darkmode') ? '#2c2c2e' : '#fff';
      var s = f.style;
      s.setProperty('--dcapp-bl', (tr.left - fr.left - f.clientLeft) + 'px');
      s.setProperty('--dcapp-bt', (tr.top - fr.top - f.clientTop) + 'px');
      s.setProperty('--dcapp-bw', tr.width + 'px');
      s.setProperty('--dcapp-bh', tr.height + 'px');
      s.setProperty('--dcapp-br', cs.borderRadius || '999px');
      s.setProperty('--dcapp-bg', bg);
    }
    form.classList.add('dcapp-cmt-busy');
    form.setAttribute('data-dcapp-busy', text);
    place();
    if (!cmtBusyTimer) cmtBusyTimer = setInterval(place, 400);   // 키보드·회전으로 입력칸이 움직여도 따라감
    return true;
  }
  function markCommentFieldsReadonly() {
    var on = nativeCmtOn();
    var root = document.documentElement;
    root.classList.toggle('dcapp-split-detail', cfg.splitDetail === true);
    if (root.classList.contains('dcapp-nc') !== on) root.classList.toggle('dcapp-nc', on);
    var pin = on && cfg.pinComment === true;
    if (root.classList.contains('dcapp-pin') !== pin) root.classList.toggle('dcapp-pin', pin);
    // 여백 설정은 앱이 이 화면의 자리(분할이면 왼쪽·오른쪽 중 어느 쪽 끝에 닿는지)에 맞춰 보내 줌 (setDuo). 보내온 값이 없을 때만 화면 probe
    var dc = cfg.duoOff === true ? false : (typeof cfg.duoCol === 'boolean' ? cfg.duoCol : sideColumnNow());
    if (root.classList.contains('dcapp-duocol') !== dc) root.classList.toggle('dcapp-duocol', dc);
    if (root.classList.contains('dcapp-duofull') !== (cfg.duoFull === true)) root.classList.toggle('dcapp-duofull', cfg.duoFull === true);
    var fl = dc && cfg.duoFlip === true;
    if (root.classList.contains('dcapp-duoflip') !== fl) root.classList.toggle('dcapp-duoflip', fl);
    // 돌린 방향의 옆 줄이 화면 오른쪽 끝에도 닿을 때만 오른쪽 쪽 여백(뒤집힌 쪽)을 붙임 (분할 왼쪽 목록은 제외)
    var flr = fl && (typeof cfg.duoFlipR === 'boolean' ? cfg.duoFlipR : true);
    if (root.classList.contains('dcapp-duoflip-r') !== flr) root.classList.toggle('dcapp-duoflip-r', flr);
    Array.prototype.forEach.call(document.querySelectorAll('textarea'), function (t) {
      if (on && isCommentField(t)) {
        if (!t.hasAttribute('readonly')) { t.setAttribute('readonly', ''); t.setAttribute('data-dcapp-ro', '1'); }
      } else if (t.getAttribute('data-dcapp-ro') === '1') {
        t.removeAttribute('readonly'); t.removeAttribute('data-dcapp-ro');
      }
    });
  }
  document.addEventListener('focusin', function (e) {
    var t = e.target;
    if (!nativeCmtOn() || !t || t.tagName !== 'TEXTAREA' || !isCommentField(t)) return;
    try { t.blur(); } catch (x) {}
    // 아래 고정 댓글칸이 쓰던 대댓글 내용을 보여 주는 중이면: 대댓글이 아니라 일반 댓글로 이어 쓰게 함 (내용은 그대로 두고 숨겨진 답글 칸의 글은 비움)
    if (replyMirror && t.id === 'comment_memo') {
      var m = replyMirror;
      replyMirror = null;
      t.removeAttribute('data-dcapp-mirror');
      try {
        var li = m.ch ? document.querySelector('li[ch="' + m.ch + '"]') : null;
        var ra = li ? openedReplyArea(li) : null;
        if (ra) { ra.value = ''; ra.dispatchEvent(new Event('input', { bubbles: true })); }
      } catch (e2) {}
    }
    composeFor(t);
  }, true);
  // 페이지가 다시 불려와(다른 앱 갔다 온 뒤 등) 댓글 칸이 새로 생겼으면, 앱 입력창이 쓰던 칸을 다시 찾아 이어 붙임 (그냥 댓글만. 대댓글 칸은 눌러야 생겨서 못 찾음)
  function ensureTarget(p) {
    var ta = composeTarget;
    if (ta && document.body.contains(ta)) return ta;
    if (p && p.reply === false) {
      var n = document.getElementById('comment_memo');
      if (n) { composeTarget = n; return n; }
    }
    return null;
  }
  // 대댓글은 페이지가 다시 불려오면 답글 칸이 없으므로, 그 댓글을 눌러 디시가 답글 칸을 다시 열게 한 뒤 연결
  async function ensureReplyTarget(p) {
    var cur = composeTarget;
    if (cur && document.body.contains(cur)) return true;
    if (!p || p.reply === false) return !!ensureTarget(p);
    if (!p.ch) return false;
    var li = document.querySelector('li[ch="' + p.ch + '"]');
    if (!li) return false;
    var area = openedReplyArea(li);
    if (!area) {
      try { (li.querySelector('.usertxt, .txt, p') || li).click(); } catch (e) {}
      for (var i = 0; i < 20 && !(area = openedReplyArea(li)); i++) await sleep(100);
    }
    if (!area) return false;
    composeTarget = area;
    return true;
  }
  // 앱 입력창의 내용을 디시 댓글 양식에 채움
  function composeFill(p) {
    var ta = ensureTarget(p);
    if (!ta) return null;
    var form = ta.closest('form');
    function setv(el, v) {
      if (!el || v == null) return;
      el.setAttribute('data-dcapp-user', '1');     // 앱 입력창 값 → 자동 채우기가 덮어쓰지 않게
      el.value = v;
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    }
    if (form) {
      function fi(n) { return form.querySelector('input[name="' + n + '"]') || form.querySelector('input[name="' + n + '_reple"]'); }
      if (p.pw) lastCmtPw = String(p.pw);
      if (p.useGalleryNick != null) form.dataset.useGalleryNick = p.useGalleryNick ? 'Y' : 'N';
      if (!applyMobileNick(fi('comment_nick'), p, false)) setv(fi('comment_nick'), p.nick);
      setv(fi('comment_pw') || form.querySelector('input[type="password"]'), p.pw);
      setv(fi('captcha_codeC'), p.code);
    }
    try { ta.removeAttribute('maxlength'); } catch (e) {}      // 글자 수 제한은 앱이 걸지 않음
    setv(ta, p.text);
    return form;
  }
  // 대댓글을 쓰다 닫으면 글은 숨겨진 답글 칸에 들어가 아래 고정 댓글칸이 비어 보임 → 그 칸에 쓰던 내용을 그대로 보여 줌 (그 칸을 누르면 대댓글이 아니라 일반 댓글로 이어 씀)
  var replyMirror = null;
  function setReplyHint(p) {
    var memo = document.getElementById('comment_memo');
    if (!memo) return;
    if (p && p.reply && String(p.text || '').trim()) {
      if (!replyMirror && memo.value) return;              // 일반 댓글칸에 이미 글이 있으면 덮지 않음
      replyMirror = { ch: p.ch, replyNick: p.replyNick || '' };
      memo.value = p.text;
      memo.setAttribute('data-dcapp-mirror', '1');
    } else if (replyMirror || memo.getAttribute('data-dcapp-mirror')) {
      replyMirror = null;
      memo.removeAttribute('data-dcapp-mirror');
      memo.value = '';
    }
  }
  function composeSync(p) { var ok = !!composeFill(p); try { setReplyHint(p); } catch (e) {} return ok; }
  // Cloudflare 체크박스가 필요하면 체크박스가 실제로 화면에 보이게 드러냄 (기준: 디시 확인 위젯 dcTs.host)
  // 위젯은 디시가 마지막으로 누른 양식의 확인 칸으로 옮겨지므로, 제출하는 양식과 다른 칸(숨은 답글 칸 등)에 있을 수 있음
  // → 위젯이 숨은 칸이면 제출하는 양식의 칸으로 옮기고(토큰이 없을 때만), 답글 칸이면 칸을 드러내고(닉네임·입력칸·버튼 줄 숨김), 그 밖의 잘림·숨김은 조상 요소를 풀어서 해결
  var CHECK_LIMIT_MS = 90000, checkWatch = null, checkStartAt = 0;
  function tsHost() { return (window.dcTs && dcTs.host && dcTs.host.isConnected) ? dcTs.host : null; }
  /// 확인 칸(슬롯)에서 답글 칸 box까지 올라가며, 올라가는 줄의 형제(닉네임·입력칸·버튼 줄)를 .dcapp-tsx로 숨김 (댓글창 nc 모드에서만)
  function markCheckPath(box) {
    if (!document.documentElement.classList.contains('dcapp-nc')) return;
    var slot = box.querySelector('.dc-ts-slot, #dc-turnstile');
    if (!slot) return;
    var node = slot;
    while (node && node !== box) {
      var parent = node.parentElement;
      if (!parent) break;
      Array.prototype.forEach.call(parent.children, function (c) { if (c !== node) c.classList.add('dcapp-tsx'); });
      node = parent;
    }
  }
  function unmarkCheckPath(box) {
    box.removeAttribute('data-dcapp-show');
    box.querySelectorAll('.dcapp-tsx').forEach(function (el) { el.classList.remove('dcapp-tsx'); });
  }
  /// 보안 확인 토큰이 생겼는지 (통과했음)
  function tsHasToken() {
    try {
      if (typeof window.turnstile === 'undefined' || !window.dcTs || window.dcTs.id === null) return false;
      return !!window.turnstile.getResponse(window.dcTs.id);
    } catch (e) { return false; }
  }
  /// 체크박스가 지금 눌릴 수 있는지: 'ok' 보임 / 'off' 화면 밖(스크롤하면 보임) / 'hidden' 숨김·잘림·다른 것에 가려짐
  function tsShown(h) {
    if (!h || !h.isConnected) return 'hidden';
    var el = h.querySelector('iframe') || h;
    var r = el.getBoundingClientRect();
    if (r.width < 20 || r.height < 20 || getComputedStyle(el).visibility === 'hidden') return 'hidden';
    var cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    if (cx < 0 || cy < 0 || cx > window.innerWidth || cy > window.innerHeight) return 'off';
    var top = document.elementFromPoint(cx, cy);
    return top && (top === el || h.contains(top)) ? 'ok' : 'hidden';
  }
  /// 체크박스를 가리거나 잘라 내는 조상(overflow 잘림, visibility 숨김)에 표시를 달아 CSS로 풀어 둠 (체크가 끝나면 hideAllCheck가 되돌림)
  function unclipAncestors(h) {
    var el = h.querySelector('iframe') || h;
    var r = el.getBoundingClientRect(), cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    for (var n = h.parentElement, k = 0; n && n !== document.body && k < 12; n = n.parentElement, k++) {
      var cs = getComputedStyle(n), a = n.getBoundingClientRect();
      var clips = cs.overflowY !== 'visible' && (cy < a.top || cy > a.bottom || cx < a.left || cx > a.right);
      if (clips || cs.visibility === 'hidden') n.setAttribute('data-dcapp-unclip', '1');
    }
  }
  /// 드러낸 답글 칸과 풀어 둔 조상을 모두 되돌림 (체크가 끝났거나, 댓글이 응답됐거나, 재시도를 멈췄을 때)
  function hideAllCheck() {
    document.documentElement.classList.remove('dcapp-ts-show');
    document.querySelectorAll('[id^="comment_addDiv"][data-dcapp-show]').forEach(unmarkCheckPath);
    document.querySelectorAll('[data-dcapp-unclip]').forEach(function (n) { n.removeAttribute('data-dcapp-unclip'); });
  }
  /// 드러낸 칸을 지켜보다가 토큰이 나오거나 90초가 지나면 다시 숨김
  function ensureCheckWatch() {
    if (checkWatch) return;
    checkWatch = setInterval(function () {
      if (!document.querySelector('[data-dcapp-show], [data-dcapp-unclip]')) { clearInterval(checkWatch); checkWatch = null; return; }
      if (tsHasToken() || Date.now() - checkStartAt >= CHECK_LIMIT_MS) hideAllCheck();
    }, 300);
  }
  // 체크 상태: 위젯이 '클릭해 주세요'(interactive) 상태가 되고 토큰이 없으면 체크가 시작됨. 토큰이 생기거나 90초가 지나면 끝
  // 위젯이 다시 그려져 잠깐 대기(pending) 상태가 되어도 체크는 이어지는 것으로 봄 (입력창·가림막을 그 사이에 되돌리지 않게)
  var tsEp = { active: false, done: false, since: 0 }, tsCheckLast = false, checkSignalAt = 0;
  function tsInteractive() { return !!(window.dcTs && dcTs.state === 'interactive'); }
  /// 눌릴 크기의 체크박스(iframe)가 실제로 그려져 있는지 (칸만 있고 안이 비어 있으면 false)
  function iframeVisible(root) {
    try {
      var f = root && root.querySelector ? root.querySelector('iframe') : null;
      if (!f) return false;
      var r = f.getBoundingClientRect();
      return r.width > 20 && r.height > 20 && getComputedStyle(f).visibility !== 'hidden';
    } catch (e) { return false; }
  }
  /// 사용자가 누를 수 있는 체크박스가 지금 어디에든 있는지 (원래 칸 또는 보조 카드)
  function tsWidgetVisible() {
    var h = tsHost();
    return !!(h && iframeVisible(h) && tsShown(h) !== 'hidden');
  }
  function tsCheckActive() {
    if (tsHasToken()) return false;
    if (!(tsEp.active || (!tsEp.done && tsInteractive()))) return false;
    // 체크박스가 실제로 보이지 않는데 입력을 막지 않음 (막 시작한 직후 2.5초만 위젯이 뜰 때까지 기다림)
    return tsWidgetVisible() || Date.now() - (tsEp.since || 0) < 2500;
  }
  /// 체크 상태를 완전히 풀어 댓글 입력이 다시 되게 함 (보조 카드 닫기·체크박스가 안 뜸). 위젯이 다시 '대기' 상태가 되기 전까지 다시 막지 않음
  function abortCheck() {
    tsEp.active = false; tsEp.done = true;
    hideAllCheck();
    document.documentElement.classList.remove('dcapp-tscheck', 'dcapp-write-tscheck');
    document.querySelectorAll('.dcapp-write-tsx').forEach(function (el) { el.classList.remove('dcapp-write-tsx'); });
    if (tsCheckLast) { tsCheckLast = false; post('tscheck', { on: false }); }
  }
  /// 체크가 필요한 동안 로딩 가림막(.loading-box)을 숨김 (반투명 전체 화면이라 체크박스 위를 덮음). 상태가 바뀔 때만 앱에 알림
  function syncTsCheckClass() {
    if (tsHasToken()) { tsEp.active = false; tsEp.done = false; }
    else {
      if (!tsEp.active && !tsEp.done && tsInteractive()) { tsEp.active = true; tsEp.since = Date.now(); checkSignalAt = tsEp.since; }
      if (tsEp.active && Date.now() - tsEp.since >= CHECK_LIMIT_MS) { tsEp.active = false; tsEp.done = true; }
      if (tsEp.done && !tsInteractive()) tsEp.done = false;
    }
    var on = tsEp.active;
    // 댓글 등록을 시도했고 체크가 필요한 동안에만 숨겨 둔 확인 상자를 드러냄 (토큰이 생기거나 등록이 끝나면 다시 숨김)
    document.documentElement.classList.toggle('dcapp-ts-show', on && !tsHasToken() && cmtIntentRecent());
    document.documentElement.classList.toggle('dcapp-tscheck', on);
    var isWrite = /\/write\b|\/writemini\b|\/writepr\b|\/modify\b/i.test(location.pathname);
    var writeTs = on && isWrite;
    document.documentElement.classList.toggle('dcapp-write-tscheck', writeTs);
    if (writeTs) {
      var slot = tsHost() || document.querySelector('.dc-ts-slot, #dc-turnstile, .cf-turnstile');
      if (slot && document.body) {
        var node = slot;
        while (node && node !== document.body) {
          var p = node.parentElement;
          if (!p) break;
          Array.prototype.forEach.call(p.children, function (c) {
            if (c !== node) c.classList.add('dcapp-write-tsx');
          });
          node = p;
        }
      }
    } else if (document.querySelector('.dcapp-write-tsx')) {
      document.querySelectorAll('.dcapp-write-tsx').forEach(function (el) { el.classList.remove('dcapp-write-tsx'); });
    }
    if (on !== tsCheckLast) { tsCheckLast = on; post('tscheck', { on: on }); }
  }
  setInterval(function () { syncTsCheckClass(); try { resumeCommentAfterCheck(); } catch (e) {} }, 300);
  function tsAuxDiag() {
    var age = checkSignalAt ? Math.round((Date.now() - checkSignalAt) / 1000) : -1;
    return ' 체크중=' + (tsCheckActive() ? 'Y' : 'N') + ' 체크신호=' + (age < 0 ? '없음' : age + '초 전') +
      ' 보조칸=없음(제거됨)';
  }
  /// 체크박스를 드러냄. 반환 'check'는 앱이 '체크해 주세요' 안내를 띄울 때 쓰는 신호
  function revealCheck(form) {
    document.documentElement.classList.add('dcapp-ts-show');      // 체크가 필요하니 숨겨 둔 확인 상자를 드러냄
    syncTsCheckClass();
    var h = tsHost();
    // 위젯이 숨은 칸(다른 답글 칸 등)에 있으면 제출하는 양식의 확인 칸으로 옮김 — 토큰이 아직 없을 때만, 화면에 보이는 칸은 옮기지 않음
    var moveTs = window.__dcappOrigTsUse || window.dcTsUse;     // 숨은 칸에서 꺼낼 때는 디시 원래 함수 (가드가 막지 않게)
    if (form && tsShown(h) === 'hidden' && !tsHasToken() && !(h && form.contains(h)) &&
        typeof moveTs === 'function' && form.querySelector('#dc-turnstile, .dc-ts-slot')) {
      try { moveTs.call(window, form); } catch (e) {}
      h = tsHost();
    }
    if (h) {
      if (!document.querySelector('[data-dcapp-show], [data-dcapp-unclip]')) checkStartAt = Date.now();
      var box = h.closest('[id^="comment_addDiv"]');
      if (box && !box.hasAttribute('data-dcapp-show')) { box.setAttribute('data-dcapp-show', '1'); markCheckPath(box); }
      // 화면 밖이면 먼저 화면 안으로 가져온 뒤에 가려짐을 판단 (스크롤 전에는 잘린 것이 안 보이는 경우가 있음)
      if (tsShown(h) === 'off') { try { h.scrollIntoView({ block: 'center' }); } catch (e) {} }
      if (tsShown(h) === 'hidden') unclipAncestors(h);
    } else if (form) {
      try { form.scrollIntoView({ block: 'center' }); } catch (e) {}
    }
    ensureCheckWatch();
    return 'check';
  }
  function tsDescOf(n) {
    return n.tagName.toLowerCase() + (n.id ? '#' + n.id : '') +
      (typeof n.className === 'string' && n.className.trim() ? '.' + n.className.trim().split(/\s+/)[0] : '');
  }
  /// 진단: 체크박스(확인 위젯) 위치 한 줄 — 어느 양식인지, 칸 좌표·크기, 가리는 조상, 화면에 보이는지, 로딩 가림막 상태
  function tsHostDiag() {
    try {
      var lb = document.querySelector('.loading-box');
      var lbs = lb ? getComputedStyle(lb).display + (document.documentElement.classList.contains('dcapp-tscheck') ? '/가림해제' : '') : '없음';
      var st = (window.dcTs && dcTs.state) || '-';
      var h = tsHost();
      if (!h) return 'cfhost: 칸 연결 없음 state=' + st + ' 로딩가림막=' + lbs + tsAuxDiag();
      var box = h.closest('[id^="comment_addDiv"]'), form = h.closest('form');
      var where = box ? box.id : (form ? (form.id || '양식') : '양식 밖');
      var r = h.getBoundingClientRect(), fr = h.querySelector('iframe'), ir = fr ? fr.getBoundingClientRect() : null;
      var hid = [];
      for (var n = h.parentElement, k = 0; n && n !== document.body && k < 20 && hid.length < 6; n = n.parentElement, k++) {
        var cs = getComputedStyle(n), why = [];
        if (cs.display === 'none') why.push('display:none');
        if (cs.visibility === 'hidden') why.push('visibility');
        if (cs.overflowY !== 'visible' && n.getBoundingClientRect().height < r.height) why.push('overflow');
        if (why.length) hid.push(tsDescOf(n) + '(' + why.join(',') + ')');
      }
      return 'cfhost: 위치=' + where + ' 상태=' + tsShown(h) +
        ' 칸=' + [r.left, r.top, r.width, r.height].map(Math.round).join(',') +
        ' iframe=' + (ir ? Math.round(ir.width) + 'x' + Math.round(ir.height) : '없음') +
        ' 가림=' + (hid.join(' < ') || '없음') +
        ' 드러냄=' + document.querySelectorAll('[data-dcapp-show]').length +
        ' 풀어둠=' + document.querySelectorAll('[data-dcapp-unclip]').length +
        ' 로딩가림막=' + lbs + ' state=' + st + tsAuxDiag();
    } catch (e) { return 'cfhost: 진단 실패 ' + e.message; }
  }
  // 코드 새로고침: 디시 댓글 양식의 새로고침 버튼을 눌러 새 그림을 받아 돌려줌
  // 같은 보안코드 URL을 다시 fetch하면 서버 코드까지 바뀔 수 있어 로드된 그림만 읽는다.
  var codeRefreshes = new WeakMap();
  function refreshCodeImage(scope, image, control) {
    if (codeRefreshes.has(scope)) return codeRefreshes.get(scope);
    var first = image();
    if (!first || !control || control.disabled || control.type === 'reset') return null;
    var before = first.getAttribute('src') || '';
    var task = (async function () {
      try {
        if (control.type === 'submit' || control.type === 'image') {
          control.addEventListener('click', function (event) { event.preventDefault(); }, { once: true });
        }
        control.click();
        // 디시가 img 자체를 교체하는 경우도 있어 매번 현재 양식에서 찾는다.
        var deadline = Date.now() + 8000;
        while (Date.now() < deadline) {
          await sleep(80);
          if (!scope.isConnected) return null;
          var img = image(), src = img && img.getAttribute('src');
          if (!src || src === before || /kcap_none/.test(src) ||
              !img.complete || !img.naturalWidth || !img.naturalHeight) continue;
          if (img.currentSrc && img.currentSrc !== img.src) continue;
          if (/^data:image\/(png|jpe?g|gif|webp);base64,/i.test(src)) return src;
          var canvas = document.createElement('canvas');
          canvas.width = img.naturalWidth; canvas.height = img.naturalHeight;
          canvas.getContext('2d').drawImage(img, 0, 0);
          var data = canvas.toDataURL('image/png');
          return data.indexOf('data:image/png;base64,') === 0 ? data : null;
        }
      } catch (e) {}
      return null;
    })();
    codeRefreshes.set(scope, task);
    return task.finally(function () { codeRefreshes.delete(scope); });
  }
  async function cmtRefreshCode(p) {
    var ta = ensureTarget(p);
    if (!ta) return null;
    var form = ta.closest('form');
    if (!form) return null;
    function image() { return form.querySelector('.code img'); }
    var btn = form.querySelector('.dcm-code-reload, [id*="captcha_reload"], .code [class*="reload"], .code button[type="button"], .code a');
    return refreshCodeImage(form, image, btn || image());
  }
  // ---------- 보안 확인(Turnstile)이 끝난 뒤에만 등록 ----------
  // 디시는 20초가 지나도 토큰이 없으면 빈 토큰으로 보내고, 서버는 '보안 확인 진행 중'으로 거절하며, 요청이 끝나면 위젯을 0%로 초기화함(dcTsReset)
  // → 등록 버튼은 토큰이 나온 뒤에 누르고, 진행 중인 확인은 초기화하지 않음
  // 반환: ready(토큰 있음) / check(사용자가 체크해야 함) / error(확인 실패) / timeout(maxMs 안에 토큰 없음) / none(이 페이지엔 확인 칸 없음)
  async function waitTurnstileReady(maxMs) {
    if (!document.getElementById('dc-turnstile')) return 'none';
    var t0 = Date.now(), lastLoad = 0;
    // 대기를 시작할 때 위젯이 오류·만료로 굳어 있으면 (느린 연결에서 Cloudflare가 실패로 끝낸 경우) 이 호출에 한해 한 번 다시 시작
    // 다시 시작한 뒤 대기 중에 또 오류가 나면 'error'로 돌려보냄 → 다음에 등록을 누르면 또 한 번 다시 시작해 봄 (무한 재시도 방지)
    try {
      if (typeof window.turnstile !== 'undefined' && window.dcTs && window.dcTs.id !== null && typeof window.dcTsReset === 'function') {
        var s0 = window.dcTs.state || '', k0 = '';
        try { k0 = window.turnstile.getResponse(window.dcTs.id) || ''; } catch (e) {}
        if (!k0 && (s0 === 'error' || s0 === 'expired')) { tsRestarts++; window.dcTsReset(); }
      }
    } catch (e) {}
    for (;;) {
      var api = typeof window.turnstile !== 'undefined' && !!window.dcTs && window.dcTs.id !== null;
      if (api) {
        var tok = '';
        try { tok = window.turnstile.getResponse(window.dcTs.id) || ''; } catch (e) {}
        if (tok) return 'ready';
        var st = window.dcTs.state || '';
        if (st === 'interactive') return 'check';     // 페이지가 직접 '체크해야 함'이라고 기록한 상태만 봄 (위젯 크기로 추측하면 확인 중에도 잘못 판단함)
        if (st === 'error') return 'error';
      } else if (typeof window.dcTsLoad === 'function' && Date.now() - lastLoad > 3000) {
        lastLoad = Date.now();                        // 스크립트가 아직 없으면 다시 불러 봄 (디시 dcTsWait과 같은 동작, 중복 방지 검사는 디시 쪽이 함)
        try { window.dcTsLoad(); } catch (e) {}
      }
      if (Date.now() - t0 >= maxMs) return 'timeout';
      await sleep(200);
    }
  }
  async function tsGate(form) {
    markCmtIntent();
    var r = await waitTurnstileReady(50000);
    if (r === 'ready' || r === 'none') return null;   // 바로 등록해도 됨
    if (r === 'check') return revealCheck(form);     // 체크박스를 띄워 사용자가 누르게 함
    return r === 'error' ? 'tserror' : 'tswait';     // 확인 실패 / 50초 안에 토큰 없음 → 빈 토큰으로 보내지 않고 알림
  }
  // 재시도 중 보안 확인이 아직 진행 중(토큰 없음)인지 — 체크가 필요한 상태와 확인 실패는 제외
  function tsIsPendingNoToken() {
    try {
      if (!document.getElementById('dc-turnstile')) return false;
      if (typeof window.turnstile === 'undefined' || !window.dcTs || window.dcTs.id === null) return true;
      if (window.dcTs.state === 'interactive' || window.dcTs.state === 'error') return false;
      return !window.turnstile.getResponse(window.dcTs.id);
    } catch (e) { return false; }
  }

  // 댓글 등록 버튼은 양식의 onsubmit(comment_write_ok)을 부름. 이 함수가 아직 없으면 양식이 그냥 제출돼 페이지가 넘어가므로 준비될 때까지 기다림
  async function waitCommentReady(ms) {
    for (var t = 0; t < ms && typeof window.comment_write_ok !== 'function'; t += 200) await sleep(200);
    installCmtCapture();
    return typeof window.comment_write_ok === 'function';
  }
  // 댓글 목록(/ajax/response-comment)이 다시 받아져 화면에 반영될 때까지 기다림 (최대 ms, 그 뒤엔 그냥 진행)
  function waitCmtList(ms) {
    return new Promise(function (resolve) {
      var t = null;
      function fin() { clearTimeout(t); window.removeEventListener('dcapp-cmtlist', fin); resolve(); }
      t = setTimeout(fin, ms);
      window.addEventListener('dcapp-cmtlist', fin);
    });
  }
  async function cmtSubmit(p) {
    if (!(await waitCommentReady(5000))) return 'notready';
    var form = composeFill(p);
    if (!form) return 'gone';
    cmtRetry.form = form;
    var gate = await tsGate(form);
    if (gate) {
      // Cloudflare 체크박스가 떠 있음 → 사용자가 체크하면(토큰이 생기면) 이어서 자동으로 등록 (다시 '등록'을 누르지 않아도 됨)
      if (gate === 'check') cmtResume = { form: form, at: Date.now() };
      return gate;
    }
    return clickCommentSubmit(form);
  }
  /// 체크 대기 중이던 등록: 토큰이 생기면 한 번만 이어서 누름 (양식이 아직 있고 2분 안일 때)
  var cmtResume = null;
  function clickCommentSubmit(form) {
    var btn = form.querySelector('button.btn-comment-write, button[type="submit"]');
    if (btn) btn.click();
    else if (form.requestSubmit) form.requestSubmit();
    else return 'nobtn';
    return 'sent';
  }
  function resumeCommentAfterCheck() {
    var r = cmtResume;
    if (!r) return;
    if (Date.now() - r.at > 120000 || !document.body.contains(r.form)) { cmtResume = null; return; }
    if (!tsHasToken()) return;
    cmtResume = null;
    cmtIntentAt = 0;      // 이어서 등록하므로 확인 상자는 다시 숨김
    document.documentElement.classList.remove('dcapp-ts-show');
    var ta = r.form.querySelector('textarea[name^="comment_memo"]');
    if (ta && !String(ta.value || '').trim()) return;      // 내용이 비었으면 보내지 않음
    clickCommentSubmit(r.form);
  }
  // 글자콘 댓글: 디시의 글자콘 창을 화면 밖에서 열어 두고, 앱 화면이 입력·색을 그 창에 넣어 줌
  function txtconInfo() {
    function colors(id) {
      return Array.prototype.map.call(document.querySelectorAll('#' + id + ' button[data-txtcon-color]'), function (b) {
        return { hex: b.getAttribute('data-txtcon-color'), on: b.classList.contains('on') };
      });
    }
    var recent = Array.prototype.map.call(document.querySelectorAll('#txtcon_recent li'), function (li) {
      return (li.textContent || '').trim();
    }).filter(Boolean);
    var ta = document.getElementById('txtcon_memo');
    return { bg: colors('txtcon_bg_list'), font: colors('txtcon_font_list'), recent: recent,
             max: ta ? (parseInt(ta.getAttribute('maxlength'), 10) || 20) : 20, text: ta ? ta.value : '' };
  }
  async function txtconOpen() {
    if (window.__dcappMirror && window.__dcappPCTxtcon) {
      return ensureTarget({ reply: composeTarget ? undefined : false }) ? window.__dcappPCTxtcon.info() : null;
    }
    var ta = ensureTarget({ reply: composeTarget ? undefined : false });
    if (!ta || typeof window.show_txtcon !== 'function') return null;
    var fmT = ta.closest ? ta.closest('form') : null;      // 대댓글에 다는 답은 txtconMention (디시콘과 같은 이유)
    try { window.show_txtcon(ta.id === 'comment_memo' ? 'txtconWrite' : (fmT && fmT.id === 'comment_write_mention' ? 'txtconMention' : 'txtconReple')); } catch (e) { return null; }
    for (var i = 0; i < 20 && !document.getElementById('txtcon_memo'); i++) await sleep(100);
    return document.getElementById('txtcon_memo') ? txtconInfo() : null;
  }
  function txtconSetText(t) {
    if (window.__dcappMirror && window.__dcappPCTxtcon) return window.__dcappPCTxtcon.setText(t);
    var ta = document.getElementById('txtcon_memo');
    if (!ta) return '';
    ta.value = t;
    ['input', 'keyup'].forEach(function (n) { ta.dispatchEvent(new Event(n, { bubbles: true })); });
    return ta.value;
  }
  function txtconSetColor(kind, hex) {
    if (window.__dcappMirror && window.__dcappPCTxtcon) return window.__dcappPCTxtcon.setColor(kind, hex);
    var b = document.querySelector('#txtcon_' + (kind === 'font' ? 'font' : 'bg') + '_list button[data-txtcon-color="' + hex + '"]');
    if (b) b.click();
    return !!b;
  }
  async function txtconSend(p) {
    if (!(await waitCommentReady(5000))) return 'notready';
    var form = composeFill(p);
    if (!form) return 'gone';
    if (window.__dcappMirror && window.__dcappPCTxtcon) {
      return window.__dcappPCTxtcon.send({ target: form.id === 'comment_write_reple' ? form.getAttribute('data-target') : null,
        nick: p.nick || '', useGalleryNick: p.useGalleryNick, pw: p.pw || '', code: p.code || '' });
    }
    cmtRetry.form = form;
    var gate = await tsGate(form); if (gate) return gate;
    if (typeof window.insertTxtcon !== 'function') return 'nofeature';
    try { window.insertTxtcon(); } catch (e) { return 'err:' + e.message; }
    return 'sent';
  }
  function txtconClose() {
    if (window.__dcappMirror && window.__dcappPCTxtcon) return window.__dcappPCTxtcon.close();
    try { if (typeof window.showTxtcon === 'function') window.showTxtcon(false); } catch (e) {}
    return true;
  }
  // 디시콘 댓글: 닉네임·비밀번호·코드를 양식에 채운 뒤, 디시 페이지의 디시콘 등록 함수로 바로 등록 (글자는 건드리지 않음)
  async function composeDcconSend(p, pkg, detail, opt) {
    if (!(await waitCommentReady(5000))) return 'notready';
    var form = composeFill(p);
    var ta = composeTarget;
    if (!form) return 'gone';
    // PC 미러: 디시 PC 댓글창의 디시콘 등록을 그대로 실행 (PCMirror)
    if (window.__dcappMirror && window.__dcappPCDccon) {
      recordLocalRecentDccon(String(pkg), String(detail));
      return window.__dcappPCDccon({ target: form.id === 'comment_write_reple' ? form.getAttribute('data-target') : null,
        nick: p.nick || '', useGalleryNick: p.useGalleryNick, pw: p.pw || '', code: p.code || '', pkg: String(pkg), detail: String(detail),
        big: !!(opt && opt.big), first: opt && opt.first ? { pkg: String(opt.first.pkg), detail: String(opt.first.detail) } : null });
    }
    cmtRetry.form = form;
    var gate = await tsGate(form); if (gate) return gate;
    if (typeof window.insertDccon !== 'function') return 'nofeature';
    try {
      // 대댓글에 다는 답(@멘션)은 디시가 별도 양식(comment_write_mention)과 모드(com_mention)를 씀 → 모드를 잘못 주면 대댓글 자기 번호로 답글이 가서 '삭제된 댓글'이라고 나옴
      var fm = ta.closest ? ta.closest('form') : null;
      window.dcconMode = ta.id === 'comment_memo' ? 'commentWrite' : (fm && fm.id === 'comment_write_mention' ? 'commentMention' : 'commentReple');
      window.insertDccon({ dcconPackage: String(pkg), dcconDetail: String(detail) });
    } catch (e) { return 'err:' + e.message; }
    return 'sent';
  }

  // ---------- 남의 댓글을 눌러 답글 칸이 열리면 바로 키보드 ----------
  var replyFocusTarget = null;
  // 디시는 댓글·답글을 누르면 #comment_addDiv{ch} 안에 답글 칸을 새로 만듦 (댓글 = li.comment, 답글 = li.comment-add)
  function openedReplyArea(li) {
    var ch = li && li.getAttribute('ch');
    var box = ch ? document.getElementById('comment_addDiv' + ch) : null;
    if (!box) {
      var n = li && li.nextElementSibling;
      if (n && n.classList && n.classList.contains('comment-add') && /^comment_addDiv/.test(n.id || '')) box = n;
    }
    return box ? box.querySelector('textarea[name^="comment_memo"]') : null;
  }
  function focusReply() {
    var ta = replyFocusTarget;
    if (!ta || !document.body.contains(ta)) return false;
    if (nativeCmtOn() && ta.tagName === 'TEXTAREA' && isCommentField(ta)) { composeFor(ta); return true; }
    ta.focus();
    // 내용 칸(편집기)이면 체크 전 커서 자리로
    if (ta === tsRefocus.el && tsRefocus.range && ta.isContentEditable) {
      try { var s = window.getSelection(); s.removeAllRanges(); s.addRange(tsRefocus.range); } catch (e) {}
    }
    return document.activeElement === ta;
  }

  // ---------- Cloudflare 체크박스를 눌러 통과하면 → 쓰던 칸에 다시 커서 (키보드 다시 올림) ----------
  var tsRefocus = { el: null, range: null, prev: '' };
  function typingField(el) {
    if (!el || el.nodeType !== 1) return null;
    if (isCommentField(el) || isWriteField(el)) return el;
    var ce = el.closest && el.closest('[contenteditable="true"], [contenteditable=""]');
    return ce && isWriteField(ce) ? ce : null;
  }
  document.addEventListener('focusin', function (e) {
    var f = typingField(e.target);
    if (f) { tsRefocus.el = f; tsRefocus.range = null; }
  }, true);
  document.addEventListener('focusout', function (e) {
    if (e.target !== tsRefocus.el || !tsRefocus.el.isContentEditable) return;
    try { var s = window.getSelection(); if (s.rangeCount) tsRefocus.range = s.getRangeAt(0).cloneRange(); } catch (x) {}
  }, true);
  setInterval(function () {
    if (typeof dcTs === 'undefined' || !dcTs) return;
    var st = dcTs.state || '';
    if (tsRefocus.prev === 'interactive' && st !== 'interactive' && /^ok/.test(st)) {
      var el = tsRefocus.el;
      // 재시도 루프가 이어서 등록하는 중이면 입력창을 다시 열지 않음 (루프가 바로 등록함)
      if (!cmtRetry.on && el && document.body.contains(el) && document.activeElement !== el) {
        replyFocusTarget = el;
        focusReply();
        if (!nativeCmtOn()) post('wantfocus', {});
      }
    }
    tsRefocus.prev = st;
  }, 300);
  // ---------- 보안 확인(Cloudflare Turnstile) 미리 불러두기 ----------
  // 디시는 댓글 칸에 포커스가 가야 Turnstile 스크립트를 내려받기 시작함 → 느린 연결에서는 등록을 누르고 기다리는 20초 안에 토큰이 나오지 못함
  // (진단: state=pending, token_ms=0, focus_ms=26552). 보안 확인 칸이 있는 페이지에서는 디시 함수가 준비되는 대로 미리 불러 둠
  // 이미 불러왔거나 통과했으면 아무것도 하지 않음 (디시 dcTsLoad도 스크립트 중복 방지 검사를 함). 포커스 시각(dcTs.focusAt)은 건드리지 않음
  var tsPre = { tries: 0, called: false, skipped: '' };
  var tsRestarts = 0;     // 보안 확인이 오류·만료로 굳었을 때 다시 시작한 횟수 (진단용)
  (function preloadTurnstile() {
    function tick() {
      tsPre.tries++;
      try {
        if (!document.getElementById('dc-turnstile')) { tsPre.skipped = 'no-slot'; return; }   // 이 페이지엔 보안 확인 칸이 없음
        if (typeof window.turnstile !== 'undefined') { tsPre.skipped = 'loaded'; return; }
        if (window.dcTs && window.dcTs.id !== null) { tsPre.skipped = 'rendered'; return; }
        if (document.querySelector('script[src*="challenges.cloudflare.com/turnstile/"]')) { tsPre.skipped = 'script'; return; }
        if (typeof window.dcTsLoad === 'function') { window.dcTsLoad(); tsPre.called = true; return; }
      } catch (e) { tsPre.skipped = 'err'; return; }
      if (tsPre.tries < 100) setTimeout(tick, 300);  // 디시 함수(common.min.js)가 3G처럼 느린 연결에서 늦게 준비되는 경우 최대 약 30초까지 기다림
      else tsPre.skipped = 'timeout';
    }
    tick();
  })();
  // 디시는 댓글 등록 요청이 끝나면 위젯을 초기화(dcTsReset → turnstile.reset)함. 진행 중인 확인을 그렇게 날리면 처음부터 다시 기다리게 되므로,
  // 토큰 없이 진행 중(pending)이고 시작한 지 1분 30초가 안 됐으면 초기화하지 않음. 토큰이 나왔거나 오류·만료·체크 필요 상태면 평소대로 초기화
  (function guardTsReset() {
    var orig = window.dcTsReset;
    if (typeof orig !== 'function' || orig.__dcappGuard) return;
    var guarded = function () {
      try {
        if (typeof window.turnstile !== 'undefined' && window.dcTs && window.dcTs.id !== null && window.dcTs.state === 'pending') {
          var tok = '';
          try { tok = window.turnstile.getResponse(window.dcTs.id) || ''; } catch (e) {}
          if (!tok && Date.now() - (window.dcTs.loadAt || 0) < 90000) return;
        }
      } catch (e) {}
      return orig.apply(this, arguments);
    };
    guarded.__dcappGuard = true;
    window.dcTsReset = guarded;
  })();
  // 디시는 댓글 칸에 포커스가 가거나 답글 칸을 열 때 위젯을 그 양식의 칸으로 옮김 → 위젯이 새로 그려져 챌린지가 처음부터 돌고 체크박스가 사라짐
  // 체크박스를 눌러야 하는 동안에는 옮기지 않음. 디시 원래 함수는 __dcappOrigTsUse로 보관 (숨은 칸에서 꺼낼 때 revealCheck가 씀)
  (function guardTsUse() {
    var orig = window.dcTsUse;
    if (typeof orig !== 'function' || orig.__dcappGuard) return;
    window.__dcappOrigTsUse = orig;
    var guarded = function () {
      if (tsCheckActive()) return;
      return orig.apply(this, arguments);
    };
    guarded.__dcappGuard = true;
    window.dcTsUse = guarded;
  })();
  window.__dcappOrigTsRender = window.dcTsRender;     // 보조 칸이 위젯을 그릴 때 쓰는 디시 함수
  // 진단: 보안 확인 상태 한 줄 (스크립트 로드 여부, 위젯 생성 여부, 디시가 기록한 오류)
  function tsDiag() {
    try {
      var d = (typeof dcTs !== 'undefined' && dcTs) ? dcTs : null;
      return 'turnstile: js=' + (typeof window.turnstile) + ' slot=' + (document.getElementById('dc-turnstile') ? 'Y' : 'N') +
        ' dcTsLoad=' + (typeof window.dcTsLoad) + ' rendered=' + (d && d.id !== null ? 'Y' : 'N') +
        ' state=' + (d ? d.state : '-') + ' err=' + (d ? (d.err || '-') : '-') + ' retried=' + (d ? !!d.retried : '-') +
        ' preload=' + tsPre.tries + '/' + (tsPre.called ? 'called' : (tsPre.skipped || 'waiting')) + ' restart=' + tsRestarts;
    } catch (e) { return 'turnstile: 진단 실패 ' + e.message; }
  }

  // 답글 칸을 열고 포커스를 옮김 (디시가 답글 칸을 열 때 조금 늦게 만들 수 있어서 칸이 생길 때까지 기다림)
  function openReplyFor(li) {
    // 남아 있던 글자 선택은 풀고 진행 (선택이 남아 있어서 첫 탭이 무시되던 문제)
    var sel = window.getSelection && window.getSelection();
    if (sel && !sel.isCollapsed) { try { sel.removeAllRanges(); } catch (x) {} }
    var replyTries = 0;
    (function waitForReply() {
      var ta = openedReplyArea(li);
      if (!ta) { if (++replyTries < 20) setTimeout(waitForReply, 60); return; }
      replyFocusTarget = ta;
      var focused = focusReply();
      if (!(focused && nativeCmtOn())) post('wantfocus', {});     // 앱에서 한 번 더 (iOS가 스크립트 focus로는 키보드를 안 띄우는 경우 대비)
    })();
  }
  // 디시의 답글 열기(body에 걸린 click)가 끝난 뒤에 실행되도록 document의 버블 단계에서
  document.addEventListener('click', function (e) {
    if (!e.isTrusted) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    var li = t && t.closest ? t.closest('li.comment, li.comment-add') : null;
    if (!li || /^comment_addDiv/.test(li.id || '') || t.closest('form, a, button, input, textarea, .ginfo-area, .comment-edit, .comment-more')) return;   // 답글 칸 자체는 제외 · 댓글 수정 칸·⋯ 메뉴는 답글 열기 아님
    openReplyFor(li);
  }, false);

  // 댓글 안의 링크를 누르면 → 바로 넘어가지 않고, 앱이 '대댓글 달기 / 링크로 이동'을 물어봄
  var pendingReplyLi = null;
  document.addEventListener('click', function (e) {
    if (!e.isTrusted) return;
    var t = e.target.nodeType === 1 ? e.target : e.target.parentElement;
    var a = t && t.closest ? t.closest('a[href]') : null;
    if (!a) return;
    var li = a.closest('li.comment, li.comment-add');
    if (!li || /^comment_addDiv/.test(li.id || '') || a.closest('.ginfo-area, form, button, input, textarea')) return;
    if (/^\s*(#|javascript:)/i.test(a.getAttribute('href') || '')) return;
    e.preventDefault(); e.stopPropagation();
    if (e.stopImmediatePropagation) e.stopImmediatePropagation();
    pendingReplyLi = li;
    // 디시가 줄바꿈(<br>)·다음 링크까지 한 주소로 묶어 놓는 경우가 있음 → 누른 위치의 주소를 고름 (못 고르면 첫 주소)
    var href = a.href;
    var cut = href.search(/%3Cbr|<br|%0A|%0D|%20https?:|\s/i);
    if (cut > 8) {
      var first = href.slice(0, cut);
      try {
        // 주소 경계는 'http' 시작점 (사이에 <br>만 있어 글자로는 붙어 보임). 눌린 지점에서 가장 가까운 주소의 글자 영역을 고름
        var txt = a.textContent || '', urls = [], re = /https?:\/\/.*?(?=https?:\/\/|[\s<>"']|$)/gi, mm;
        while ((mm = re.exec(txt))) { if (!mm[0]) { re.lastIndex++; continue; } urls.push({ u: mm[0], s: mm.index, e: mm.index + mm[0].length }); }
        if (urls.length > 1) {
          var tw = document.createTreeWalker(a, NodeFilter.SHOW_TEXT, null), nodes = [], pos = 0, tn;
          while ((tn = tw.nextNode())) { nodes.push({ n: tn, s: pos }); pos += tn.nodeValue.length; }
          var locate = function (off, atEnd) {
            for (var ni = 0; ni < nodes.length; ni++) {
              var nd = nodes[ni], len = nd.n.nodeValue.length;
              if (off < nd.s + len || (atEnd && off <= nd.s + len)) return { n: nd.n, o: Math.max(0, off - nd.s) };
            }
            return null;
          };
          var best = null, bestD = 1e9;
          urls.forEach(function (it) {
            var st = locate(it.s, false), en = locate(it.e, true);
            if (!st || !en) return;
            var r = document.createRange();
            r.setStart(st.n, st.o); r.setEnd(en.n, en.o);
            var rects = r.getClientRects(), d = 1e9;
            for (var ri = 0; ri < rects.length; ri++) {
              var rc = rects[ri];
              var dx = e.clientX < rc.left ? rc.left - e.clientX : (e.clientX > rc.right ? e.clientX - rc.right : 0);
              var dy = e.clientY < rc.top ? rc.top - e.clientY : (e.clientY > rc.bottom ? e.clientY - rc.bottom : 0);
              d = Math.min(d, dy * 4 + dx);       // 줄(세로)이 가장 중요
            }
            if (d < bestD) { bestD = d; best = it; }
          });
          if (best) first = best.u;
        }
      } catch (err) {}
      href = first;
    }
    post('cmtlink', { href: href, links: commentLinksIn(li) });
  }, true);
  // 댓글 하나에 든 주소 전부 (여러 개면 앱이 먼저 고르게 함). 줄바꿈 없이 붙은 주소는 'http' 시작점에서 나눔
  function commentLinksIn(li) {
    var out = [], body = li.querySelector('.txt, .usertxt') || li;
    function add(u) { if (u && out.indexOf(u) < 0) out.push(u); }
    (String(body.innerText || '').match(/https?:\/\/[^\s<>"']*?(?=https?:\/\/|[\s<>"']|$)/gim) || []).forEach(add);
    Array.prototype.forEach.call(body.querySelectorAll('a[href]'), function (a) {
      if (a.closest('.ginfo-area') || /https?:\/\//i.test(a.textContent || '') || !/^https?:/i.test(a.href)) return;
      add(a.href);       // 글자가 주소가 아닌 링크
    });
    return out;
  }
  // 앱에서 '대댓글 달기'를 고르면: 댓글 본문을 눌러 디시가 답글 칸을 열게 하고 포커스
  function replyPending() {
    var li = pendingReplyLi;
    pendingReplyLi = null;
    if (!li || !document.body.contains(li)) return false;
    (li.querySelector('.usertxt, .txt, p') || li).click();
    openReplyFor(li);
    return true;
  }

  // 알림 거르기용: 그 글을 불러와 해당 댓글의 작성자(닉네임·IP·아이디)를 알려줌 (못 찾으면 null)
  /// PC 화면의 알림: PC 페이지는 /alarm/notification을 부르지 않으므로 디시 PC의 알림 목록을 받아 앱 알림 모양으로 바꿈.
  /// 목록을 읽기만 해서 디시 쪽 알림 상태는 안 바뀜
  function pcAlarms() {
    if (location.hostname !== 'gall.dcinside.com') return Promise.resolve(null);
    return fetch('/ajax/alarm_ajax/lists?_=' + Date.now(), { credentials: 'same-origin', headers: { 'X-Requested-With': 'XMLHttpRequest' } })
      .then(function (r) { return r.ok ? r.text() : ''; })
      .then(function (text) {
        var list = JSON.parse(text);
        if (!Array.isArray(list)) return null;
        if (list.length) {      // 진단용 원본
          window.__dcappAlarmRaw = new Date().toISOString().slice(11, 19) + ' PC ' + text.slice(0, 3000);
          try { sessionStorage.setItem('dcappAlarmRaw', window.__dcappAlarmRaw); } catch (e) {}
        }
        var box = document.createElement('textarea');
        function plain(s) { box.innerHTML = String(s || '').replace(/<[^>]*>/g, ''); return box.value.replace(/\s+/g, ' ').trim(); }
        return list.map(function (a) {
          if (!a || !a.link) return null;
          var u;
          try { u = new URL(String(a.link).replace(/&amp;/g, '&'), location.href); } catch (e) { return null; }
          var out = { subject: plain((a.prefix ? a.prefix + ' ' : '') + (a.content || '')), type: String(a.type || ''), time: parseInt(a.time, 10) || 0 };
          if (u.hostname === 'gallog.dcinside.com') {
            out.gallery_id = u.pathname.split('/')[1] || ''; out.gallery_no = 0; out.type = 'G';
            return out.gallery_id ? out : null;
          }
          var m = u.pathname.match(/^\/(?:(?:board|mini|person)\/)?([A-Za-z0-9_]+)\/(\d+)$/);
          var id = u.searchParams.get('id') || (m && m[1]), no = u.searchParams.get('no') || (m && m[2]);
          if (!id || !no) return null;
          out.gallery_id = (/\/mini\//.test(u.pathname) ? 'mi$' : /\/person\//.test(u.pathname) ? 'pr$' : '') + id;
          out.gallery_no = no;
          var hm = (u.hash || '').match(/(?:comment_li_|reply_li_|comment_|reply_|c_|dcapp_c)(\d+)$|^#(\d+)$/);
          var cno = u.searchParams.get('fcno') || u.searchParams.get('comment_no') || u.searchParams.get('c_no') ||
            u.searchParams.get('cno') || u.searchParams.get('reply_no') ||
            a.comment_no || a.fcno || a.c_no || a.reply_no || (hm && (hm[1] || hm[2]));
          if (cno && /^\d+$/.test(String(cno)) && Number(cno) > 0) out.comment_no = String(cno);
          return out;
        }).filter(Boolean);
      }).catch(function () { return null; });
  }
  function alarmAuthor(gid, no, cno) {
    // 알림의 미니 갤러리는 mi$갤ID, 인물은 pr$갤ID
    var sec = /^mi\$/.test(gid) ? 'mini' : (/^pr\$/.test(gid) ? 'person' : 'board');
    var bare = String(gid).replace(/^(mi|pr)\$/, '');
    return fetch('/' + sec + '/' + encodeURIComponent(bare) + '/' + encodeURIComponent(no), { credentials: 'include' })
      .then(function (r) { return r.ok ? r.text() : ''; })
      .then(function (html) {
        if (!html) return null;
        var d = new DOMParser().parseFromString(html, 'text/html');
        var li = d.querySelector('li[no="' + String(cno).replace(/[^0-9]/g, '') + '"]');
        if (!li) return null;
        var nickEl = li.querySelector('.nick');
        var nick = nickEl ? nickEl.textContent.replace(/\s+/g, ' ').trim() : '';
        var ipEl = li.querySelector('.blockCommentIp, .ip');
        var m = ipEl ? ipEl.textContent.match(/(\d{1,3}\.\d{1,3})/) : null;
        var idEl = li.querySelector('.blockCommentId');
        return { nick: nick, ip: m ? m[1] : '', id: idEl ? (idEl.getAttribute('data-info') || '') : '' };
      })
      .catch(function () { return null; });
  }
  // 글 목록에서 제목이 같은 글의 주소 (분할 화면: 방금 쓴 글을 오른쪽에 열기 위함)
  function findPostByTitle(t) {
    var want = String(t || '').replace(/\s+/g, ' ').trim();
    if (!want) return null;
    var rows = document.querySelectorAll('.gall-detail-lst li a.lt');
    for (var i = 0; i < rows.length; i++) {
      var a = rows[i];
      if (!/\/(board|mini|person)\/[^\/]+\/\d+|\/board\/view\/?\?.*\bno=\d+/.test(a.href || '')) continue;      // 모바일 /board/갤/번호 · PC /board/view/?…&no=
      var s = a.querySelector('.subjectin') || a;
      var txt = (s.textContent || '').replace(/\s+/g, ' ').trim();
      if (txt === want || txt.indexOf(want) === 0 || txt.replace(/^\[[^\]]*\]\s*/, '') === want) return a.href;
    }
    return null;
  }
  function refreshComments() {
    // 댓글만 다시 받음 (디시 댓글 새로고침 버튼, 없으면 댓글 목록 다시 받기) — 화면 위치는 그대로 둠
    var box = document.getElementById('comment_box');
    var b = commentRefreshButton();
    // 다시 받는 동안 디시 쪽 동작(포커스·스크롤)으로 화면이 튀면 처음 위치로 되돌림
    var y = window.scrollY, tries = 0;
    var keep = setInterval(function () {
      if (Math.abs(window.scrollY - y) > 2) window.scrollTo(0, y);
      if (++tries >= 20) clearInterval(keep);
    }, 100);
    if (b) b.click();
    else if (box && typeof window.comment_list === 'function') window.comment_list(0);
    else { clearInterval(keep); return 'none'; }
    return 'clicked';
  }
  function scrollToComments() {
    var box = document.getElementById('comment_box') || document.querySelector('[class*="comment-box"], [class*="comment_box"]');
    if (box) box.scrollIntoView({ block: 'start' });
    return !!box;
  }
  // 모바일 글 페이지용 알림 댓글 이동·강조 폴백 (PC 미러링 페이지에서는 PCMirror.swift가 덮어씀)
  if (!window.__dcappFocusComment) {
    window.__dcappFocusComment = async function (no, rgb, opt) {
      var targetNo = String(no || '').replace(/[^0-9]/g, '');
      if (!targetNo) return 'miss';
      var quick = !!(opt && opt.quick);
      function find() {
        return document.querySelector(
          'li.comment[no="' + targetNo + '"], li.comment-add[no="' + targetNo + '"], ' +
          'li[data-no="' + targetNo + '"], #comment_li_' + targetNo + ', #reply_li_' + targetNo
        );
      }
      var li = find();
      if (!li && !quick) {
        for (var i = 0; i < 16 && !li; i++) {
          await sleep(250);
          li = find();
        }
      }
      if (!li || !li.offsetHeight) return 'miss';
      if (!document.getElementById('dcapp-alarm-cmt-css')) {
        var css = document.createElement('style');
        css.id = 'dcapp-alarm-cmt-css';
        css.textContent = 'li.dcapp-alarm-cmt{transition:background-color .8s,box-shadow .8s}' +
          'li.dcapp-alarm-cmt.dcapp-alarm-hl{background-color:rgba(var(--dcapp-alarm-rgb),.13)!important;box-shadow:inset 4px 0 0 rgb(var(--dcapp-alarm-rgb))!important}' +
          'html.darkmode li.dcapp-alarm-cmt.dcapp-alarm-hl{background-color:rgba(var(--dcapp-alarm-rgb),.24)!important}';
        document.head.appendChild(css);
      }
      li.style.setProperty('--dcapp-alarm-rgb', rgb || '59,72,144');
      li.classList.add('dcapp-alarm-cmt', 'dcapp-alarm-hl');
      li.scrollIntoView({ block: 'center' });
      setTimeout(function () {
        li.classList.remove('dcapp-alarm-hl');
        setTimeout(function () { li.classList.remove('dcapp-alarm-cmt'); }, 900);
      }, 1000);
      return 'ok';
    };
  }

  // ---------- 댓글 영역이 화면에 걸쳐 있는지 앱에 알림 (컨트롤바 '내리면 숨기기'에서 댓글을 볼 땐 다시 보이게) ----------
  // 댓글 영역 윗부분이 화면 아래쪽 끝에서 60px 안으로 들어와 있고, 아랫부분이 아직 화면 위로 다 지나가지 않았을 때만 on.
  // 댓글 영역을 지나쳐 더 내려가거나(아래 글 목록 등) 그 위로 돌아가면 off. 안 보이게 숨겨졌거나 높이가 0이면 off. 바뀔 때만 보냄
  var cmtViewOn = false, cmtViewTick = false;
  function checkCmtView() {
    cmtViewTick = false;
    var box = document.getElementById('comment_box');
    var r = box ? box.getBoundingClientRect() : null;
    var on = !!r && r.height > 0 && r.top < window.innerHeight - 60 && r.bottom > 0;
    if (on !== cmtViewOn) { cmtViewOn = on; post('cmtview', { on: on }); }
  }
  window.addEventListener('scroll', function () {
    if (!cmtViewTick) { cmtViewTick = true; requestAnimationFrame(checkCmtView); }
  }, { passive: true });
  window.addEventListener('resize', checkCmtView);
  setTimeout(checkCmtView, 300);

  // ---------- 말머리 목록 읽기 (갤러리 목록 위의 전체/일반/공지/정보… 탭) ----------
  // 갤러리 목록 위에는 "전체/개념글/공지" 줄(목록 종류)과 "전체/자유/공식정보…" 줄(말머리)이 따로 있음.
  // 목록 종류 줄은 말머리가 아니므로 제외 (정식 갤러리는 말머리 줄이 없어서 빈 목록이 됨)
  var LIST_TABS = /^(개념글|념글|공지|추천|전체글|인기글|베스트)$/;
  function tabRows() {
    var rows = [];
    Array.prototype.forEach.call(document.querySelectorAll('ul, nav, div'), function (r) {
      var it = r.querySelectorAll('a, button');
      if (it.length < 2) it = r.children;
      if (it.length < 2 || it.length > 60) return;
      if (txt(it[0]) !== '전체') return;
      if (r.closest('#dcapp-headbar')) return;   // 앱이 그린 말머리 탭은 제외
      if (r.getBoundingClientRect().height > 120) return;
      rows.push({ el: r, items: Array.prototype.slice.call(it) });
    });
    return rows;
  }
  /// 목록 종류 줄(전체/개념글/공지 + 30개)인지: 칸이 전부 '전체'·목록 종류·'N개'뿐
  var TYPE_ROW_ITEM = /^(전체|개념글|념글|공지|추천|전체글|인기글|베스트|\d+\s*개|)$/;
  function listTypeRows() {
    return tabRows().filter(function (r) {
      return r.items.some(function (a) { return LIST_TABS.test(txt(a)); }) &&
             r.items.every(function (a) { return TYPE_ROW_ITEM.test(txt(a)); });
    });
  }
  /// 갤러리 목록 위의 전체/개념글/공지 줄과 맨 위 고정 공지·개념글 줄을 숨김 (말머리 줄만 남김)
  function hideListTypeTabs() {
    listTypeRows().forEach(function (r) { r.el.classList.add('dcapp-hide'); });
    // 공지 목록 화면에서는 글들이 전부 공지 칸이라 숨기지 않음
    if (/[?&]notice=1/.test(location.search)) return;
    pinnedRows().forEach(function (el) { el.classList.add('dcapp-pinned-off'); });
    // 실베·개념 돌아가는 상자 (#recom_box1 .detail-top-concept 등) — 말머리와 글 목록 사이
    if (document.querySelector('ul.gall-detail-lst')) {
      document.querySelectorAll('.detail-top-concept, .con-child-box').forEach(function (el) { el.classList.add('dcapp-pinned-off'); });
    }   // 차단 표시가 dcapp-hide를 지울 수 있어서 따로
  }
  function headRowEl(el) {
    return tabRows().some(function (r) { return r.el.contains(el); });
  }
  /// 목록 맨 위 고정 줄 ('공지 …' / '개념 …' 한 줄짜리, 글쓴이·시간 줄 없음) — 목록 밖 별도 상자에 있을 수도 있어서 넓게 찾음
  /// 글쓴이·시간 줄(.ginfo)이 있는 진짜 글 칸 안인지 — 제목이 '실베 …', '공지 …'로 시작하는 보통 글은 숨기면 안 됨
  function inPostRow(el) {
    var li = el.closest('.gall-detail-lst li');
    while (li && !li.querySelector('.ginfo')) li = li.parentElement && li.parentElement.closest('.gall-detail-lst li');
    return !!li;
  }
  function pinnedRows() {
    var out = [];
    document.querySelectorAll('li, .detail-top-lnk, [class*="notice"], [class*="best"]').forEach(function (el) {
      if (el.closest('#dcapp-headbar') || el.closest('.comment, #comment_box, .gallview-tit-box')) return;
      if (inPostRow(el)) return;
      if (el.querySelector('.ginfo, li, textarea')) return;
      var t = txt(el);
      if (t.length > 120 || !/^(공지|개념|념글|실베)\s/.test(t)) return;
      // 같은 줄을 감싼 바깥 칸을 숨김 (안쪽 칸만 숨기면 테두리·숫자 칸이 남음)
      var box = el.closest('li');
      if (!box || box.querySelector('.ginfo') || txt(box).length > 140) box = el;
      if (out.indexOf(box) < 0) out.push(box);
    });
    // '개념' 줄은 여러 글이 돌아가며 나오는 상자(▾)라 안에 li가 여러 개 → 딱지('개념'/'공지' 글자)에서 위로 올라가며 한 줄 높이 상자를 찾음
    document.querySelectorAll('span, em, strong, i, b, div, a').forEach(function (badge) {
      if (badge.children.length || !/^(공지|개념|념글|실베)$/.test(txt(badge))) return;
      if (badge.closest('#dcapp-headbar, .comment, #comment_box, .gallview-tit-box, .dcapp-hide')) return;
      if (inPostRow(badge)) return;                   // 제목이 딱 '실베'·'공지'인 보통 글
      if (!badge.getClientRects().length) return;   // 이미 숨겨진 줄(말머리·목록 종류 줄)의 글자는 무시
      if (headRowEl(badge)) return;                   // 디시 말머리 줄의 '공지' 말머리
      var box = null;
      for (var cur = badge.parentElement; cur && cur !== document.body; cur = cur.parentElement) {
        if (cur.querySelector('.ginfo, textarea, #dcapp-headbar')) break;
        var h = cur.getBoundingClientRect().height;
        if (h > 90) break;
        if (cur.matches('ul.gall-detail-lst, .gall-detail-lst')) break;
        box = cur;
      }
      if (box && txt(box).length < 300 && out.indexOf(box) < 0) out.push(box);
    });
    return out;
  }

  // ---------- 앱 말머리 탭 (디시 말머리 줄을 숨기고 새로 그림) ----------
  function headRow() {
    var rows = tabRows().filter(function (r) {
      return r.items.some(function (a) { return !TYPE_ROW_ITEM.test(txt(a)); });
    });
    // PC 미러: 숨겨 둔 PC 화면의 줄이 아니라 새로 만든 모바일 모양 화면 안의 말머리 줄만
    if (window.__dcappMirror) rows = rows.filter(function (r) { return !!r.el.closest('#dcapp-m'); });
    // 가장 안쪽 줄 (다른 줄을 품지 않은 것) — 말머리 칸 목록
    var inner = rows.filter(function (r) {
      return !rows.some(function (o) { return o !== r && r.el.contains(o.el); });
    })[0] || null;
    if (!inner) return null;
    // 숨기고 그 자리에 앱 탭을 넣을 곳은 그 줄을 감싼 가장 바깥 칸 (안쪽에 넣으면 디시 슬라이더의 여백·높이·밑줄에 걸려 모양이 깨짐)
    var outer = inner.el;
    rows.forEach(function (r) {
      if (r.el.contains(inner.el) && r.el.contains(outer) && !r.el.querySelector('ul.gall-detail-lst, #dcapp-headbar')) outer = r.el;
    });
    return { el: inner.el, items: inner.items, box: outer };
  }
  function headIdOf(url) {
    // 모바일 headid, PC search_head 둘 다 (PC 말머리 탭은 search_head로 주소를 만듦)
    try { var sp = new URL(url, location.href).searchParams; return sp.get('search_head') || sp.get('headid') || ''; } catch (e) { return ''; }
  }
  /// 게시물 필터 깔때기 아이콘 (말머리 줄 맨 왼쪽)
  var FILTER_ICON = '<svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9.5" fill="none" stroke="currentColor" stroke-width="1.8"/><path d="M7.5 9.5h9M9.5 12.8h5M11.2 16h1.6" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>';
  var lastHeadSig = null;
  /// 말머리 이름들을 앱에 알림 (필터 시트의 말머리 고르기). 같은 목록이면 다시 보내지 않음
  var headPending = null;
  function reportHeadNames(names) {
    var sig = names.join('|');
    if (sig === lastHeadSig) return;
    lastHeadSig = sig;
    headPending = names;      // 화면 정리가 끝난 뒤에 알림 (flushHead)
  }
  function flushHead() {
    if (headPending) { post('headnames', { names: headPending }); headPending = null; }
  }
  /// 말머리 줄(#dcapp-headbar): 맨 왼쪽 깔때기(게시물 필터) + 말머리 탭. 말머리 탭이 없는 갤러리에서는 줄을 만들지 않음 (필터는 ⋮ 메뉴)
  function buildHeadBar() {
    if (!document.querySelector('ul.gall-detail-lst') || !document.getElementById('pagination_div')) return;
    var row = headRow();
    var tabs = [];
    if (row) row.items.forEach(function (a) {
      var name = txt(a);
      if (!name || name.length > 12) return;
      var url = name === '전체' ? '' : headHref(a);
      if (name !== '전체' && !url) return;
      if (tabs.some(function (t) { return t.name === name; })) return;
      tabs.push({ name: name, url: url, el: a });
    });
    if (tabs.length < 2) { removeHeadBar(); reportHeadNames([]); return; }
    row.box.classList.add('dcapp-hide');
    var cur = headIdOf(location.href) || '';
    var sig = tabs.map(function (t) { return t.name; }).join('|') + '#' + cur;
    var names = tabs.map(function (t) { return t.name; }).filter(function (n) { return n !== '전체'; });
    var bar = document.getElementById('dcapp-headbar');
    if (bar && bar.getAttribute('data-sig') === sig && bar.nextSibling === row.box) { reportHeadNames(names); return; }
    if (!bar) {
      bar = document.createElement('div');
      bar.id = 'dcapp-headbar';
    }
    bar.setAttribute('data-sig', sig);
    bar.innerHTML = '';
    // 왼쪽 고정 묶음(깔때기 + '전체')과 오른쪽 가로 스크롤 묶음(나머지 말머리). 스크롤해도 왼쪽 두 버튼은 그대로
    var fixed = document.createElement('div');
    fixed.className = 'dcapp-hfix';
    var scroll = document.createElement('div');
    scroll.className = 'dcapp-hscroll';
    fixed.appendChild(filterButton());
    tabs.forEach(function (t) {
      var b = document.createElement('button');
      b.type = 'button';
      b.textContent = t.name;
      var on = t.name === '전체' ? !cur : (cur && headIdOf(t.url) === cur);
      if (on) b.className = 'on';
      b.addEventListener('click', function () {
        if (on) return;
        if (t.name === '전체') {
          // 디시 '전체' 칸이 있으면 그걸 누르고, 없으면 주소에서 말머리만 뺌
          var h = t.el.getAttribute && (t.el.getAttribute('href') || '');
          if (t.el.getAttribute && (t.el.getAttribute('onclick') || /^\s*javascript:/i.test(h))) { t.el.click(); return; }
          var u = new URL(location.href);
          u.searchParams.delete('headid'); u.searchParams.delete('search_head'); u.searchParams.delete('page'); u.searchParams.delete('s_pos');
          location.href = u.href;
          return;
        }
        location.href = t.url;
      });
      (t.name === '전체' ? fixed : scroll).appendChild(b);
    });
    bar.appendChild(fixed);
    bar.appendChild(scroll);
    row.box.parentNode.insertBefore(bar, row.box);
    // 말머리 줄은 화면 위에 붙는 줄이라, 원래 자리를 알 수 있게 바로 앞에 높이 0인 표시를 둠
    var mark = document.getElementById('dcapp-headmark') || document.createElement('div');
    mark.id = 'dcapp-headmark';
    mark.style.cssText = 'height:0;margin:0;padding:0';
    bar.parentNode.insertBefore(mark, bar);
    var sel = bar.querySelector('button.on');
    if (sel && scroll.contains(sel)) { var dx = sel.getBoundingClientRect().left - scroll.getBoundingClientRect().left; if (dx > scroll.clientWidth - 60) scroll.scrollLeft += dx - 16; }
    reportHeadNames(names);
  }
  function filterButton() {
    var fb = document.createElement('button');
    fb.type = 'button';
    fb.id = 'dcapp-filterbtn';
    fb.setAttribute('aria-label', '게시물 필터');
    fb.innerHTML = FILTER_ICON;
    fb.addEventListener('click', function () { post('listfilter', {}); });
    return fb;
  }
  /// 말머리가 없는 갤러리: 말머리 줄과 같은 자리에 깔때기만 둔 흰 줄
  function removeHeadBar() {
    ['dcapp-headbar', 'dcapp-headmark'].forEach(function (id) {
      var el = document.getElementById(id);
      if (el) el.parentNode.removeChild(el);
    });
  }
  /// 갤러리 공지 목록 열기 (숨긴 '공지' 탭의 주소, 없으면 지금 주소에 notice=1)
  function openNotice() {
    var a = null;
    listTypeRows().some(function (r) {
      a = r.items.filter(function (x) { return txt(x) === '공지'; })[0] || null;
      return !!a;
    });
    var h = a && a.getAttribute && (a.getAttribute('href') || '');
    if (h && !/^\s*(#|javascript:)/i.test(h)) { location.href = a.href; return 'nav'; }
    if (a) { a.click(); return 'clicked'; }
    if (isPCPage()) {
      // PC: 글 보기·목록 어디서든 같은 갤러리의 목록 주소를 정확히 만든다 (/board/view·no 는 버림)
      //   board → /board/lists/ · mgallery → /mgallery/board/lists/ · mini → /mini/board/lists/ · person → /person/board/lists/
      if (!/\/board\//.test(location.pathname)) return 'none';
      var gidPC = new URL(location.href).searchParams.get('id');
      if (!gidPC) return 'none';
      var pcKind = /^\/(mgallery|mini|person)\//.exec(location.pathname);
      var pcListURL = new URL(location.origin + (pcKind ? '/' + pcKind[1] : '') + '/board/lists/');
      pcListURL.searchParams.set('id', gidPC);
      pcListURL.searchParams.set('exception_mode', 'notice');
      location.href = pcListURL.href;
      return 'built';
    }
    if (!/\/(board|mini|person)\//.test(location.pathname)) return 'none';
    var u = new URL(location.href);
    u.pathname = u.pathname.replace(/^(\/(board|mini|person)\/[^\/]+).*$/, '$1');
    ['page', 'headid', 'search_head', 'recommend', 'exception_mode', 'serval', 's_type', 's_pos', 's_keyword'].forEach(function (k) { u.searchParams.delete(k); });
    u.searchParams.set('notice', '1');   // 모바일 목록 (PC는 위에서 처리)
    location.href = u.href;
    return 'built';
  }
  function headHref(a) {
    var h = (a.getAttribute && a.getAttribute('href')) || '';
    if (h && !/^\s*(#|javascript:)/i.test(h)) return a.href;
    // 링크 대신 onclick / data-* 에 말머리 번호가 들어 있는 경우 → 지금 주소에 headid 붙이기
    var inner = a.querySelector ? a.querySelector('a[href]') : null;
    if (inner && !/^\s*(#|javascript:)/i.test(inner.getAttribute('href') || '')) return inner.href;
    // 예: href="javascript:headText_change(10);" → 10
    var raw = h + ' ' + (a.getAttribute('onclick') || '');
    Array.prototype.forEach.call(a.attributes || [], function (x) { if (/^data-/.test(x.name)) raw += ' ' + x.value; });
    var m = raw.match(/(\d+)/);
    if (!m) return '';
    var u = new URL(location.href);
    u.searchParams.delete('page');
    u.searchParams.set('headid', m[1]);
    return u.href;
  }
  function headTabs() {
    var out = [], seen = {};
    function push(a) {
      var name = txt(a), href = headHref(a);
      if (!name || name.length > 12 || name === '전체' || LIST_TABS.test(name) || !href || seen[name]) return;
      seen[name] = 1;
      out.push({ name: name, url: href });
    }
    // 0) PC 목록: <a onclick="listSearchHead(10)"> → 주소의 search_head=10
    Array.prototype.forEach.call(document.querySelectorAll('.center_box [onclick*="listSearchHead"], .subject_morelist [onclick*="listSearchHead"]'), function (a) {
      var m = (a.getAttribute('onclick') || '').match(/listSearchHead\((\d+)\)/), name = txt(a);
      if (!m || !name || seen[name]) return;
      var u = new URL(location.href);
      u.searchParams.delete('page');
      u.searchParams.delete('s_pos');
      u.searchParams.set('headid', m[1]);
      u.searchParams.set('search_head', m[1]);
      seen[name] = 1;
      out.push({ name: name, url: u.href });
    });
    if (out.length) return out;
    // 1) 말머리 번호(headid)가 들어간 링크
    var byParam = document.querySelectorAll('a[href*="headid"], a[href*="head_id"]');
    Array.prototype.forEach.call(byParam, push);
    if (out.length) return out;
    // 2) "전체"로 시작하는 짧은 탭 줄 중 목록 종류(개념글/공지) 줄이 아닌 것
    var rows = tabRows();
    for (var i = 0; i < rows.length; i++) {
      if (rows[i].items.some(function (a) { return LIST_TABS.test(txt(a)); })) continue;
      rows[i].items.slice(1).forEach(push);
      if (out.length) return out;
    }
    return out;
  }

  // ---------- 글쓰기 등록 (상단바의 등록 버튼 → 디시 등록 버튼 대신 누르기) ----------
  function submitButtons() {
    return Array.prototype.filter.call(document.querySelectorAll('button, a, input[type="button"], input[type="submit"]'), function (b) {
      if (b.closest && b.closest('.dcapp-dock-head')) return false;
      return /^\s*(등록|작성완료|완료)\s*$/.test(txt(b) || b.value || '');
    });
  }
  function submitWrite() {
    if (!isWritePage()) return 'notwrite';
    var c = submitButtons();
    if (!c.length) return 'nobutton';
    // '등록' 우선, 그중 보이는 것 우선 (사이트 상단을 숨겨서 안 보이는 버튼도 눌림)
    c.sort(function (a, b) {
      var ra = /등록/.test(txt(a) || a.value || '') ? 0 : 1, rb = /등록/.test(txt(b) || b.value || '') ? 0 : 1;
      if (ra !== rb) return ra - rb;
      return (visible(b) ? 1 : 0) - (visible(a) ? 1 : 0);
    });
    c[0].click();
    return 'clicked';
  }

  // ---------- 디시 '외부 링크 이동' 안내 끄기 (앱이 대신 물어보고 기본 브라우저로 엶) ----------
  // 디시 설정의 '외부 링크 경고'와 같은 쿠키(m_dcinside_externalLink=OFF)
  try {
    if (!/(^|;\s*)m_dcinside_externalLink=OFF/.test(document.cookie)) {
      document.cookie = 'm_dcinside_externalLink=OFF; path=/; domain=.dcinside.com; max-age=31536000';
    }
  } catch (e) {}

  // ---------- 앱 글쓰기 화면 ↔ 디시 글쓰기 양식 ----------
  // 앱 화면에 필요한 정보: 유동인지, 저장된 닉네임·비번, 말머리, 코드(캡차), 갤러리 이름
  // ---------- PC 글쓰기(gall.dcinside.com …/board/write·modify) ↔ 앱 글쓰기 화면 ----------
  // PC 편집기는 summernote(#memo). 사진은 디시 imageUploader가 올리고, 등록은 '등록' 버튼을 눌러 디시 검증·보안 확인·전송을 그대로 씀
  function isPCWrite() { return location.hostname === 'gall.dcinside.com' && /\/board\/(write|modify)\/?$/.test(location.pathname); }
  function pcEditable() { return document.querySelector('.note-editable'); }
  async function pcEditorReady(ms) {
    for (var waited = 0; ; waited += 250) {
      if (window.jQuery && document.getElementById('subject') && document.getElementById('memo') && pcEditable()) return true;
      // 글 수정 비밀번호 확인 화면은 기다려도 편집기가 안 생김
      if (waited >= 1500 && document.readyState === 'complete' && !document.getElementById('subject') && document.querySelector('input[type="password"]')) return false;
      if (waited >= ms) return false;
      await sleep(250);
    }
  }
  // 말머리 안내 미리보기(편집기 안의 가짜 글)는 본문이 아님
  // 디시의 '안내 중' 표시는 wrt_guide_del이 미리보기를 찾았을 때만 꺼짐. 켜진 채로 편집기가 포커스를 받으면 wrt_guide_del이 끝없이 다시 불리므로,
  // 본문을 만지기 전에 (미리보기가 없으면 빈 것을 잠깐 넣고) 디시 함수로 끔
  function pcDropGuide() {
    var box = pcEditable();
    if (!box) return;
    if (typeof window.wrt_guide_del === 'function') {
      if (!box.querySelector('.wrt_guide_preview_inn')) { var d = document.createElement('div'); d.className = 'wrt_guide_preview_inn'; box.appendChild(d); }
      var own = box.focus;
      box.focus = function () {};      // 디시 함수가 편집기에 포커스를 주면 앱 글쓰기 칸의 커서가 사라짐
      try { window.wrt_guide_del(); } catch (e) {}
      box.focus = own;
      if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
    }
    box.querySelectorAll('.wrt_guide_preview_inn').forEach(function (g) { g.remove(); });
  }
  // 디시 글쓰기 보안 확인 스크립트는 글쓰기 칸에 실제 focusin이 있어야 ts_focus_ms를 기록함.
  // 앱은 값을 JS로 채우므로 포커스 이벤트를 한 번 일으켜 사람이 입력한 것과 같은 상태로 만들어 둠
  function pcFocusOne(f) {
    if (!f || typeof f.focus !== 'function') return;
    try { f.focus({ preventScroll: true }); } catch (e) { try { f.focus(); } catch (x) {} }
    try { f.dispatchEvent(new FocusEvent('focusin', { bubbles: true })); } catch (e) {}
    try { if (window.jQuery) window.jQuery(f).trigger('focusin'); } catch (e) {}
    try { if (document.activeElement === f && f.blur) f.blur(); } catch (e) {}
  }
  function pcMarkWriteFocus() {
    try {
      var seen = [], any = false;
      function add(el) { if (el && seen.indexOf(el) < 0) { seen.push(el); pcFocusOne(el); any = true; } }
      document.querySelectorAll('#write input, #write textarea, .note-editable').forEach(add);
      add(document.getElementById('subject'));
      add(pcEditable());
      return any;
    } catch (e) { return false; }
  }
  function pcCaptchaNeeded() {
    var code = document.getElementById('code'), img = document.getElementById('kcaptcha');
    return !!(code && img && !code.closest('[data-kcap-hide]') && code.offsetParent !== null);
  }
  // 그림을 다시 받으면 코드가 바뀌므로 이미 받은 그림을 그대로 옮김
  async function pcCaptchaData() {
    var img = document.getElementById('kcaptcha');
    for (var i = 0; i < 24 && !(img.complete && img.naturalWidth > 0 && /image/.test(img.getAttribute('src') || '') && !/kcap_none/.test(img.getAttribute('src') || '')); i++) await sleep(250);
    try {
      var c = document.createElement('canvas'); c.width = img.naturalWidth; c.height = img.naturalHeight;
      c.getContext('2d').drawImage(img, 0, 0);
      return c.toDataURL();
    } catch (e) { return null; }
  }
  async function pcWriteInfo() {
    if (!(await pcEditorReady(9000))) {
      if (!document.getElementById('subject') && document.querySelector('input[type="password"]')) return { ok: false, pwpage: true };
      var bodyTxt = (document.body ? document.body.innerText : '').replace(/\s+/g, ' ').trim();
      if (bodyTxt.length < 700 && /차단|이용\s?제한/.test(bodyTxt)) return { ok: false, banned: true, msg: bodyTxt.slice(0, 200) };
      return { ok: false };
    }
    pcDropGuide();      // 새 글의 말머리 안내는 앱 화면에서 쓰지 않고, 남아 있으면 편집기 조작이 걸림
    pcMarkWriteFocus();
    var mode = /\/modify\/?$/.test(location.pathname) ? 'modify' : '';
    var name = document.getElementById('name'), pw = document.getElementById('password');
    var gall = document.getElementById('gall_nick_name'), use = document.getElementById('use_gall_nick');
    var usingGall = !!(gall && use && use.value === 'Y');
    var heads = [];
    document.querySelectorAll('.subject_list li[data-no]').forEach(function (li) {
      if (li.classList.contains('not')) return;      // 고를 권한이 없는 말머리
      var no = li.getAttribute('data-no'), ph = document.getElementById('placeholder' + no);
      heads.push({ no: no, name: li.getAttribute('data-val') || txt(li).trim(), ph: ph ? ph.value : '' });
    });
    var blocks = [];
    if (mode === 'modify') {
      // 원래 글이 편집기에 들어올 때까지
      for (var w = 0; w < 24 && !pcEditable().textContent.trim() && !pcEditable().querySelector('img, iframe, video'); w++) await sleep(250);
      pcDropGuide();
      blocks = editorBlocks(pcEditable());
    }
    var captcha = pcCaptchaNeeded();
    var title = document.querySelector('.page_head h2 a');
    var head = document.getElementById('headtext');
    return {
      ok: true, mode: mode, title: document.getElementById('subject').value, blocks: blocks,
      anon: !!(name || pw),
      galleryNick: name && pw && gall && use && !name.readOnly && !name.disabled ? gall.value : '',
      nick: usingGall ? gall.value : (name ? name.value : (gall ? gall.value : '')),
      nickLocked: !name || !!(name.disabled || name.readOnly),
      pw: pw ? pw.value : '',
      heads: heads, head: head ? String(head.value) : '', phDefault: '',
      captcha: captcha, captchaImg: captcha ? await pcCaptchaData() : null,
      captchaPh: captcha && document.getElementById('code') ? (document.getElementById('code').getAttribute('placeholder') || '') : '',
      captchaLen: captcha && document.getElementById('code') ? (parseInt(document.getElementById('code').getAttribute('maxlength'), 10) || 0) : 0,
      gallery: title ? txt(title).replace(/\s*(마이너|미니|인물)?\s*갤러리[\s\S]*$/, '').trim() + ' 갤러리' : ''
    };
  }
  async function pcRefreshCaptcha() {
    if (!pcCaptchaNeeded()) return null;
    function image() { return document.getElementById('kcaptcha'); }
    return refreshCodeImage(document, image, document.getElementById('captcha_reload') || image());
  }
  function pcImageFile(im) {
    var bin = atob(im.b64), bytes = new Uint8Array(bin.length);
    for (var k = 0; k < bin.length; k++) bytes[k] = bin.charCodeAt(k);
    return new File([bytes], (Math.floor(Math.random() * 10000000000) + 1) + '.' + (im.ext || 'jpg'), { type: im.mime || 'image/jpeg' });
  }
  // ---------- PC 글쓰기 보안 확인(Turnstile) ----------
  // 디시(turnstile_write.js)는 토큰 없이 등록 버튼을 누르면 20초 뒤 '빈 토큰'으로 그냥 보내고, 서버는 '올바른 방법으로 이용해 주세요'로 거절함.
  // → 토큰이 나온 뒤에만 디시 등록 버튼을 누름. 체크가 필요하면 확인 칸을 화면 가운데에 띄워 두고 기다림
  var pcSubmitWatch = null;
  function pcTsNeeded() {
    var c = window._TS_WR_;
    return !!(c && Number(c.mode) === 2 && Number(c.wait) > 0 && document.querySelector('script[src*="turnstile_write"]'));
  }
  function pcTsInput() { return document.querySelector('#write input[name="cf-turnstile-response"], #write_wrap input[name="cf-turnstile-response"]'); }
  function pcTsToken() { var i = pcTsInput(); return (i && i.value) || ''; }
  // 위젯은 옮기면 다시 불러와지므로 그 자리에서 스타일만 바꿈 (i → 위젯 → 디시가 만든 바깥 칸)
  function pcTsCard(on) {
    var st = document.getElementById('dcapp-pc-ts-css');
    if (!on) {
      if (st) st.remove();
      document.querySelectorAll('.dcapp-pc-ts-card').forEach(function (el) { el.classList.remove('dcapp-pc-ts-card'); });
      return true;
    }
    // 숨은 업로더의 확인 시트가 위젯만 남겨 배치하는 중이면 손대지 않음 (바깥 칸에 transform이 있으면 시트 배치가 깨짐)
    if (document.getElementById('dcapp-ts-only')) { pcTsCard(false); return true; }
    var i = pcTsInput(), box = i && i.parentElement && i.parentElement.parentElement;
    if (!box || box.id === 'write' || box.id === 'write_wrap' || /btn_box/.test(box.className)) return false;
    if (!st) {
      st = document.createElement('style'); st.id = 'dcapp-pc-ts-css';
      st.textContent = '.dcapp-pc-ts-card{position:fixed!important;top:42%!important;left:calc((100% - var(--dcapp-bar-r,0px) + var(--dcapp-bar-l,0px)) / 2)!important;transform:translate(-50%,-50%)!important;' +
        'z-index:2147483646!important;box-sizing:content-box!important;width:300px!important;margin:0!important;padding:8px!important;text-align:center!important;border-radius:14px!important;' +
        'background:#fff!important;box-shadow:0 0 0 200vmax #f2f2f7!important}' +
        '.dcapp-pc-ts-card>*{margin:0 auto!important}';
      document.head.appendChild(st);
    }
    box.classList.add('dcapp-pc-ts-card');
    return true;
  }
  function pcCancelSubmit() {
    pcManual = false;
    pcUnplaceSubmit();
    pcManualCardOff();
    clearInterval(pcSubmitWatch); pcSubmitWatch = null;
    pcTsCard(false);
    return true;
  }

  // 기다리는 동안 디시 등록 버튼을 직접 누르면 디시와 앱이 둘 다 보내 글이 두 번 올라갈 수 있음 → 그 누름은 무시 (체크하면 앱이 누름)
  window.addEventListener('click', function (e) {
    if (pcSubmitWatch && e.isTrusted && e.target.closest && e.target.closest('#write_wrap button.write, button.btn_svc.write')) {
      e.preventDefault(); e.stopImmediatePropagation();
    }
  }, true);

  // ---------- PC 글쓰기 진단: 등록·사진 업로드 때 오간 것을 기록 (듣기만 함, 바꾸지 않음). 값 대신 길이·상태만 — 비밀번호·닉네임·본문·IP·토큰은 안 담음 ----------
  var PC_LOG_KEY = 'dcapp_wr_log';
  function pcLogRead() { try { return JSON.parse(sessionStorage.getItem(PC_LOG_KEY) || '[]'); } catch (e) { return []; } }
  function pcLog(text) {
    try {
      var list = pcLogRead();
      list.push(new Date().toTimeString().slice(0, 8) + ' ' + location.pathname + ' ' + String(text).replace(/\n/g, ' ').slice(0, 900));
      sessionStorage.setItem(PC_LOG_KEY, JSON.stringify(list.slice(-30)));
    } catch (e) {}
  }
  function pcState() {
    var i = pcTsInput(), g = document.getElementById('gall_nick_name');
    return '열림=' + Math.round(performance.now() / 1000) + '초 ' + document.readyState +
      ' 닉네임칸=' + (document.getElementById('name') ? 'Y' : '없음') + ' 코드칸=' + (document.getElementById('code') ? 'Y' : 'N') +
      ' 갤닉칸=' + (!g ? '없음' : (g.value === g.getAttribute('value') ? '원본' : '바뀜')) +
      ' service_code=' + typeof document.service_code + ' ts=' + (pcTsNeeded() ? '필요' : '불필요') + '/' + (i ? '토큰' + i.value.length : '칸없음');
  }
  var PC_TRACE_PLAIN = /^(id|_GALLTYPE_|use_headtext|headtext|upload_status|use_gall_nick|clickbutton|mode|bwa|bgm|pumx|enc_after|use_html|ts_state|ts_focus_ms|ts_token_ms|file_write.*)$/;
  function pcTraceFields(data) {
    var out = [];
    if (typeof data === 'string') {
      new URLSearchParams(data).forEach(function (v, k) {
        if (PC_TRACE_PLAIN.test(k)) out.push(k + '=' + v.slice(0, 30));
        else if (k === 'memo') out.push('memo=len' + v.length + ',img' + (v.match(/<img/g) || []).length + ',tempno' + (v.match(/data-tempno/g) || []).length);
        else out.push(k + '=len' + v.length);
      });
    } else if (data && data.forEach) {
      data.forEach(function (v, k) { out.push(k + '=' + (v && v.size != null ? 'file(' + v.size + ',' + v.type + ')' : 'len' + String(v).length)); });
    }
    return out.join(' ');
  }
  var pcLast = null;      // 마지막으로 보낸 요청 (안내창이 응답 처리 도중에 뜨므로 그때 응답을 읽음)
  (function pcTraceInstall(n) {
    if (!isPCWrite() && !(location.hostname === 'm.dcinside.com' && /\/write/.test(location.pathname))) return;
    var $ = window.jQuery;
    if (!$) { if (n < 40) setTimeout(function () { pcTraceInstall(n + 1); }, 250); return; }
    pcLog('페이지 열림 ' + location.search.replace(/[^?&=a-zA-Z0-9_$]/g, ''));
    $(document).on('ajaxSend.dcapptr', function (e, xhr, opt) {
      var m = String((opt && opt.url) || '').match(/upimg_file|block\/block|article_submit|modify_submit|w_filter|write_new|mupload|ajax\/access/);
      if (!m) return;
      pcLast = { what: m[0], xhr: xhr };
      pcLog('보냄 ' + m[0] + (m[0] === 'block/block' ? '' : ' ' + pcTraceFields(opt.data)));
    });
    $(document).on('ajaxComplete.dcapptr', function (e, xhr, opt) {
      var m = String((opt && opt.url) || '').match(/upimg_file|block\/block|article_submit|modify_submit|w_filter|write_new|mupload|ajax\/access/);
      if (m) {
        pcLog('응답 ' + m[0] + ' → ' + pcTraceReply({ what: m[0], xhr: xhr }));
        if (/article_submit|modify_submit|write_new/.test(m[0])) {
          [60, 250, 600].forEach(function (ms) { setTimeout(function () { try { checkIpPopup(); } catch (x) {} }, ms); });
        }
      }
    });
    var alert0 = window.alert;
    window.alert = function (msg) {
      if (pcRevealTimer) pcDismissRejectedSubmit(msg);
      pcLog('안내창 "' + String(msg).slice(0, 80) + '" ' + pcState() + (pcLast ? ' · 마지막 요청 ' + pcLast.what + ' → ' + pcTraceReply(pcLast) : ' · 보낸 요청 없음'));
      try { post('pcwrtrace', { trace: pcWriteTrace() }); } catch (e) {}      // 안내창보다 먼저 앱에 넘김
      return alert0.apply(window, arguments);
    };
    window.addEventListener('beforeunload', function () { pcLog('페이지를 벗어남 ' + pcState()); });
    document.addEventListener('click', function (e) {
      if (e.target.closest && e.target.closest('#write_wrap button.write, button.btn_svc')) pcLog('등록 누름 (' + (e.isTrusted ? '손' : '앱') + ') ' + pcState());
    }, true);
  })(0);
  // 디시는 글쓰기 양식을 AJAX로만 보냄. 일반 전송이 일어나면 service_code·보안 확인 없이 나가 '올바른 방법으로…'로 거절되므로 막고 기록
  window.addEventListener('submit', function (e) {
    var f = e.target;
    if (location.hostname !== 'gall.dcinside.com' || !f || !f.getAttribute || f.getAttribute('id') !== 'write' || !isPCWrite()) return;
    if (!e.defaultPrevented) pcLog('일반 전송을 막음 ' + pcState());
    e.preventDefault();
  });
  function pcTraceReply(row) {
    var x = row.xhr || {}, t = '';
    try { t = String(x.responseText || ''); } catch (e) {}
    if (row.what === 'upimg_file') {
      try { var f = JSON.parse(t).files[0]; t = f.error ? 'error: ' + f.error : 'ok file_temp_no=' + (f.file_temp_no ? 'Y' : 'N'); } catch (e) { t = t.slice(0, 200); }
    } else if (row.what === 'block/block') t = 'len' + t.length;
    return (x.status || 0) + ' ' + t.slice(0, 260);
  }
  function pcWriteTrace() {
    return ['platform=' + navigator.platform + ' touch=' + navigator.maxTouchPoints, '지금: ' + location.pathname + ' ' + pcState()]
      .concat(pcLogRead()).join('\n');
  }

  // ---------- PC 글쓰기: 채운 화면에서 사용자가 직접 등록 ----------
  var pcManual = false;
  // 편집기는 감추고 확인 칸·'등록'만 카드처럼 가운데에. 디시 요소는 옮기지 않고 모양만 바꿈 (옮기면 확인 위젯이 다시 불려옴)
  var pcCardTimer = 0, pcRevealTimer = 0;
  var pcAutoSubmitTimer = null, pcAutoSubmitUntil = 0, pcAutoSubmitting = false, pcNativeTapSent = false;
  function pcStopAutoSubmit() {
    if (pcAutoSubmitTimer) { clearInterval(pcAutoSubmitTimer); pcAutoSubmitTimer = null; }
  }
  function pcManualCardOff() {
    pcStopAutoSubmit(); pcAutoSubmitting = false; pcNativeTapSent = false;
    clearInterval(pcCardTimer); pcCardTimer = 0;
    clearTimeout(pcRevealTimer); pcRevealTimer = 0;
    document.documentElement.classList.remove('dcapp-pcm');
    document.querySelectorAll('.dcapp-pcm-ui').forEach(function (e) { e.remove(); });
    document.querySelectorAll('.dcapp-pcm-keep').forEach(function (e) { e.classList.remove('dcapp-pcm-keep', 'dcapp-pcm-ts', 'dcapp-pcm-go'); });
  }
  function pcCardText(text) { var h = document.querySelector('.dcapp-pcm-head'); if (h) h.textContent = text; }
  function pcManualReady(button) {
    pcManualCardOff();
    pcManual = true;
    var st = document.getElementById('dcapp-pcm-css');
    if (!st) {
      var x = 'left:calc(50% - var(--dcapp-bar-r,0px) / 2 + var(--dcapp-bar-l,0px) / 2)!important;transform:translateX(-50%)!important;';
      st = document.createElement('style'); st.id = 'dcapp-pcm-css';
      st.textContent = [
        'html.dcapp-pcm,html.dcapp-pcm body{background:#f2f2f7!important;overflow:hidden!important}',
        'html.dcapp-pcm body *{visibility:hidden!important}',
        'html.dcapp-pcm .dcapp-pcm-keep,html.dcapp-pcm .dcapp-pcm-keep *{visibility:visible!important}',
        'html.dcapp-pcm .dcapp-pcm-head{position:fixed!important;top:26%!important;' + x + 'width:min(316px, calc(100% - var(--dcapp-bar-r,0px) - var(--dcapp-bar-l,0px) - 24px))!important;box-sizing:border-box!important;margin:0!important;padding:0!important;right:auto!important;float:none!important;text-indent:0!important;letter-spacing:normal!important;white-space:pre-line!important;word-break:keep-all!important;overflow-wrap:anywhere!important;text-align:center!important;font-size:16px!important;line-height:1.45!important;font-weight:700!important;color:#222!important;z-index:2147483646!important}',
        'html.dcapp-pcm .dcapp-pcm-ts{position:fixed!important;top:38%!important;' + x + 'width:min(300px, calc(100% - var(--dcapp-bar-r,0px) - var(--dcapp-bar-l,0px) - 24px))!important;margin:0!important;padding:8px!important;box-sizing:content-box!important;background:#fff!important;border-radius:14px!important;text-align:center!important;z-index:2147483646!important}',
        'html.dcapp-pcm .dcapp-pcm-ts>*{margin:0 auto!important}',
        'html.dcapp-pcm .dcapp-pcm-go{position:fixed!important;top:calc(38% + 100px)!important;' + x + 'width:min(316px, calc(100% - var(--dcapp-bar-r,0px) - var(--dcapp-bar-l,0px) - 24px))!important;box-sizing:border-box!important;height:52px!important;margin:0!important;padding:0!important;border:0!important;border-radius:14px!important;background:#3b4890!important;color:#fff!important;font-size:17px!important;font-weight:700!important;line-height:52px!important;z-index:2147483646!important}',
        'html.dcapp-pcm .dcapp-pcm-back{position:fixed!important;top:calc(38% + 166px)!important;' + x + 'width:min(316px, calc(100% - var(--dcapp-bar-r,0px) - var(--dcapp-bar-l,0px) - 24px))!important;box-sizing:border-box!important;height:44px!important;margin:0!important;border:0!important;background:transparent!important;color:#3b4890!important;font-size:15px!important;font-weight:600!important;z-index:2147483646!important}',
        'html.darkmode.dcapp-pcm,html.darkmode.dcapp-pcm body{background:#000!important}',
        'html.darkmode.dcapp-pcm .dcapp-pcm-head{color:#f2f2f7!important}',
        'html.darkmode.dcapp-pcm .dcapp-pcm-ts{background:#1c1c1e!important}',
        'html.darkmode.dcapp-pcm .dcapp-pcm-back{color:#a9b4f0!important}'
      ].join('');
      (document.head || document.documentElement).appendChild(st);
    }
    var head = document.createElement('div');
    head.className = 'dcapp-pcm-ui dcapp-pcm-keep dcapp-pcm-head';
    head.textContent = "내용을 채웠어요.\n아래 '등록'을 눌러 주세요";      // 두 줄 고정: 글꼴이 넓어 한 줄이 넘치면 한쪽으로 쏠려 보임
    var back = document.createElement('button');
    back.type = 'button'; back.className = 'dcapp-pcm-ui dcapp-pcm-keep dcapp-pcm-back'; back.textContent = '앱 화면으로';
    back.addEventListener('click', function (e) { e.preventDefault(); pcStopAutoSubmit(); post('pcmanual', { state: 'back' }); });
    document.body.appendChild(head); document.body.appendChild(back);
    button.classList.add('dcapp-pcm-keep', 'dcapp-pcm-go');
    function placeWidget() {      // 확인 위젯은 늦게 생길 수 있음
      var w = pcTsInput(), box = w && w.parentElement && w.parentElement.parentElement;
      if (!box || box.id === 'write' || box.id === 'write_wrap' || box.contains(button)) return;
      // 확인 칸이 펼쳐져 있을 때만 흰 칸으로 (확인이 필요 없으면 빈 알약이 남지 않게)
      var shown = w.parentElement.getBoundingClientRect().height > 30;
      box.classList.toggle('dcapp-pcm-keep', shown);
      box.classList.toggle('dcapp-pcm-ts', shown);
    }
    placeWidget();
    pcCardTimer = setInterval(placeWidget, 300);
    if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
    document.documentElement.classList.add('dcapp-pcm');
    pcLog('직접 등록 대기 ' + pcState());
    pcPrepareCardCheck();
    return 'manual';
  }
  // ----- 쓰는 동안 미리 채우기 -----
  var pcImgCache = {};        // 올린 사진: 앱의 키 → 디시 편집기의 <p><img …></p>
  var pcFillChain = Promise.resolve();      // 채우기와 등록 채우기가 겹치지 않게 차례로
  function pcChain(job) { var next = pcFillChain.then(job, job); pcFillChain = next.catch(function () {}); return next; }
  /// 아직 안 올린 사진만 디시 업로더로 한 장씩 (본문 순서를 지킴). 실패하면 이유, 성공하면 ''
  async function pcUploadImages(ed, images) {
    var fresh = images.filter(function (b) { return !pcImgCache[b.key]; });
    if (!fresh.length) return '';
    if (typeof window.imageUploader !== 'function') return 'noinput';
    ed.summernote('code', '<p><br></p>');
    // 끝났는지는 디시의 첨부 목록(attachments)으로 판단. 디시가 편집기에 끼워 넣는 것(summernote insertNode)은 아이폰에서
    // 가려진 페이지에 커서 선택이 없으면 오류가 나서, 편집기에 사진이 생기기를 기다리면 끝나지 않았음 → 사진 태그는 디시와 같은 속성으로 직접 만듦
    var stage = '', failed = '', reply = '';
    var onSend = function (e, xhr, opt) { if (/upimg_file/.test(String(opt && opt.url))) stage = '업로드 중(응답 대기)'; };
    var onDone = function (e, xhr, opt) {
      if (!/upimg_file/.test(String(opt && opt.url))) return;
      stage = '응답 받음'; reply = 'HTTP ' + (xhr.status || 0) + ' ' + String(xhr.responseText || '').replace(/\s+/g, ' ').replace(/(https?:\/\/)[^"\\]+/g, '$1…').slice(0, 120);
      if (!xhr.status || xhr.status >= 400) { failed = 'HTTP ' + (xhr.status || 0); return; }
      try { var f = JSON.parse(xhr.responseText).files[0]; if (f.error) failed = String(f.error).slice(0, 60); } catch (x) { failed = '응답을 읽지 못함'; }
    };
    window.jQuery(document).on('ajaxSend.dcappup', onSend).on('ajaxComplete.dcappup', onDone);
    function fail(why) { pcLog('사진 업로드 실패 단계=' + stage + ' ' + why + ' ' + reply); return 'imgerror:' + why; }
    try {
      for (var i = 0; i < fresh.length; i++) {
        if (!fresh[i].b64) return 'imgmissing:cache';
        post('pcupload', { done: i, total: fresh.length });
        var list = window.attachments, seen = list ? list.length : 0;
        stage = '업로드 요청 전'; failed = ''; reply = '';
        try { window.imageUploader(pcImageFile(fresh[i]), ed[0]); } catch (e) { return fail(e.message); }
        var got = null, noted = false, began = Date.now(), answered = 0;
        while (!got && Date.now() - began < 90000) {      // 큰 원본·느린 망: 장당 90초까지 (가려진 페이지는 타이머가 늦어져 시각으로 셈)
          await sleep(100);
          list = window.attachments;
          if (list && list.length > seen) { got = list[list.length - 1]; break; }
          if (failed) return fail(failed);
          if (stage === '응답 받음' && !answered) answered = Date.now();
          if (answered && Date.now() - answered > 6000) return fail('응답은 왔는데 디시 첨부 목록에 안 들어감');
          if (!noted && Date.now() - began >= 20000) {      // 20초째: 어디서 멈췄는지 바로 알림 (기다리기는 계속)
            noted = true;
            pcLog('사진 업로드 20초째 단계=' + stage + ' ' + reply);
            post('pcupload', { done: i, total: fresh.length, note: '사진 ' + (i + 1) + '번이 20초째: ' + stage });
          }
          var pop = submitPopupText(); if (pop) return 'blocked:' + pop;
        }
        if (!got) return fail('90초 동안 끝나지 않음(' + stage + ')');
        if (!got.imageurl || !got.file_temp_no) return fail('첨부 정보가 비어 있음');
        var im = document.createElement('img');
        im.setAttribute('src', got.imageurl); im.setAttribute('data-tempno', got.file_temp_no);
        if (got.phash) im.setAttribute('data-phash', got.phash);
        if (got.mp4 === 'gif-mp4' || got.mp4 === 'webp-mp4') im.className = got.mp4;
        pcImgCache[fresh[i].key] = '<p>' + im.outerHTML + '</p>';
      }
      return '';
    } finally {
      window.jQuery(document).off('.dcappup');
      post('pcupload', { done: fresh.length, total: 0 });
    }
  }
  var pcLiveReady = false;
  /// 앱에서 쓰는 중인 내용을 PC 양식에 채워 둠 (누르지 않음)
  function liveSync(p) {
    return pcChain(async function () {
      // 채우지 않는 것은 '등록' 카드가 떠 있을 때뿐. pcManual은 버튼을 놓기만 해도 켜지므로 그걸로 막으면 두 번째 채우기부터 모두 빠짐
      if (!isPCWrite()) return { result: 'PC 글쓰기 화면이 아님', uploaded: [] };
      if (document.documentElement.classList.contains('dcapp-pcm')) return { result: '등록 카드가 떠 있음', uploaded: [] };
      pcUnplaceSubmit();
      pcManual = false;
      pcLiveReady = false;
      p.manual = 'live';
      var r = await pcNativeSubmitRun(p);
      pcLiveReady = r === 'filled';      // 사진까지 다 들어간 경우만 버튼을 놓을 수 있음
      return { result: r, uploaded: Object.keys(pcImgCache) };
    });
  }
  var pcPlaced = null;
  // 새 글(#write_wrap)과 글 수정(#modify)의 '등록'
  function pcSubmitButton() { return document.querySelector('#write_wrap button.write, button.btn_svc.write, #modify button[type="image"], #modify button[type="submit"]'); }
  function pcUnplaceSubmit() {
    document.documentElement.classList.remove('dcapp-pcm-live');
    document.querySelectorAll('.dcapp-pcm-livekeep').forEach(function (e) { e.classList.remove('dcapp-pcm-livekeep'); });
    if (!pcPlaced) return;
    pcPlaced.passed.forEach(function (x) { if (x.style == null) x.el.removeAttribute('style'); else x.el.setAttribute('style', x.style); });
    var b = pcPlaced.button;
    if (pcPlaced.style == null) b.removeAttribute('style'); else b.setAttribute('style', pcPlaced.style);
    pcPlaced = null;
  }
  /// 디시의 '등록' 버튼을 앱 '등록'과 같은 자리에 둠 (r: 페이지 좌표). 'ok'가 아니면 왜 못 뒀는지
  function placeSubmit(r) {
    var button = pcSubmitButton();
    function no(why) { pcUnplaceSubmit(); return why; }
    if (!button || !isPCWrite()) return no('디시 등록 버튼 없음');
    if (!pcLiveReady) return no('PC 양식 채우기가 끝나지 않음');
    // 토큰이 아직 없어도 버튼을 놓아 둔다. 사용자가 누르면 디시의 turnstile_write.js가
    // 대기 타이머를 걸고, 토큰이 생기면 그 스크립트가 등록 버튼을 이어서 누른다.
    pcUnplaceSubmit();
    pcPlaced = { button: button, style: button.getAttribute('style'), passed: [] };
    // 놓아 둔 동안 나머지 페이지는 감춤: 앱 글쓰기 화면에 가려 안 보이고, 감춘 요소는 터치 판정에서 빠져 '등록'을 덮지 못함
    var st = document.getElementById('dcapp-pcm-livecss');
    if (!st) {
      st = document.createElement('style'); st.id = 'dcapp-pcm-livecss';
      st.textContent = 'html.dcapp-pcm-live body *{visibility:hidden!important}html.dcapp-pcm-live .dcapp-pcm-livekeep,html.dcapp-pcm-live .dcapp-pcm-livekeep *{visibility:visible!important}';
      (document.head || document.documentElement).appendChild(st);
    }
    button.classList.add('dcapp-pcm-livekeep');
    var wi = pcTsInput(); if (wi && wi.parentElement) wi.parentElement.classList.add('dcapp-pcm-livekeep');      // 확인 토큰이 갱신되게
    document.documentElement.classList.add('dcapp-pcm-live');
    // 페이지 화면 한가운데 (늘 화면 안). 앱이 가려진 웹뷰를 옮겨 이 자리를 앱 '등록' 밑에 둠
    var x = Math.max(0, Math.round((window.innerWidth - r.w) / 2)), y = Math.max(0, Math.round((window.innerHeight - r.h) / 2));
    var css = { position: 'fixed', left: x + 'px', top: y + 'px', width: r.w + 'px', height: r.h + 'px', margin: '0', padding: '0', 'min-width': '0',
                opacity: '0.01', 'z-index': '2147483647', visibility: 'visible', transform: 'none', 'pointer-events': 'auto', display: 'block' };
    Object.keys(css).forEach(function (k) { button.style.setProperty(k, css[k], 'important'); });
    // 위 조상에 변형(transform)이 있으면 fixed 자리가 어긋나므로, 실제로 놓인 자리를 재서 씀
    var q = button.getBoundingClientRect();
    if (Math.abs(q.left - x) > 1 || Math.abs(q.top - y) > 1) {      // 어긋난 만큼 되돌려 화면 가운데로
      button.style.setProperty('left', (x + (x - q.left)) + 'px', 'important');
      button.style.setProperty('top', (y + (y - q.top)) + 'px', 'important');
      q = button.getBoundingClientRect();
    }
    var cx = q.left + q.width / 2, cy = q.top + q.height / 2;
    var at = null;
    for (var n = 0; n < 6; n++) {
      at = document.elementFromPoint(cx, cy);
      if (!at || at === button || button.contains(at) || at === document.body || at === document.documentElement) break;
      // 감춰도 남는 것(스스로 보이게 못 박은 레이어)은 터치만 통과시키고 다시 확인 (놓은 것을 거둘 때 되돌림)
      pcPlaced.passed.push({ el: at, style: at.getAttribute('style') });
      at.style.setProperty('pointer-events', 'none', 'important');
    }
    if (!at || !(at === button || button.contains(at))) {
      var cls = at && typeof at.className === 'string' ? at.className.trim().split(/\s+/).join('.') : '';
      return no('그 자리를 다른 요소가 덮음(' + (at ? at.tagName + (at.id ? '#' + at.id : '') + (cls ? '.' + cls : '') +
        (at.parentElement && at.parentElement.id ? ' <' + at.parentElement.id : '') : '없음 ' + Math.round(cx) + ',' + Math.round(cy)) + ')');
    }
    pcManual = true;
    return 'ok:' + (cx + window.scrollX) + ',' + (cy + window.scrollY);
  }
  function noteWrite(text) { pcLog(String(text)); return true; }

  function requestTsSolve() { try { if (window.__machuplugin001RequestSolve) window.__machuplugin001RequestSolve(); else if (window.__machuplugin001MarkSubmit) window.__machuplugin001MarkSubmit(); } catch (e) {} }
  var pcSubmitSerial = 0;
  function pcDismissRejectedSubmit(msg) {
    if (String(msg).indexOf('사람인지 확인') >= 0) return;
    clearTimeout(pcRevealTimer);
    pcRevealTimer = 0;
    pcUnplaceSubmit();
    pcManualCardOff();
  }
  // 알림창 대신 페이지 안에 오류가 표시되는 경우. 보안 확인을 요청하는 안내 자체는 거부가 아니다.
  var pcInputRejection = /적합한\s*단어가\s*아닙|금칙|금지(?:된)?\s*(?:단어|어)|도배|(?:제목|내용|본문|비밀번호|닉네임).{0,20}(?:입력|필수|틀렸|일치하지|확인해|사용할\s*수\s*없)|권한.{0,6}(?:없|필요|부족)/;
  function pcManualPopup() {
    var msg = submitPopupText();
    return { msg: msg, rejected: pcInputRejection.test(msg) || /차단|이용\s*정지|(?:등록|글쓰기|작성|이용|비회원)\s*제한/.test(msg) };
  }
  function pcWatchManualSubmit() {
    // 넘어가지 않으면 디시가 띄운 IP 제한 팝업을 먼저 확인해 앱에서 처리하고, 팝업 없이 멈춘 경우에만 화면을 다시 보임
    clearTimeout(pcRevealTimer);
    var attempt = Date.now() + '-' + (++pcSubmitSerial);
    (function watchSubmitPopup(left) {
      var timer = pcRevealTimer = setTimeout(function () {
        if (pcRevealTimer !== timer) return;
        if (checkIpPopup()) return;
        var popup = pcManualPopup(), pop = popup.msg;
        if (pcRevealTimer !== timer) return;
        if (pop && /\[통신사\s*IP\s*제한\]|통신사\s*(?:IP|아이피)|VPN\s*IP|IP\s*오류\s*신고|(?:\bIP\b|아이피)\s*(?:차단|제한|금지|불가)/i.test(pop)) {
          pcRevealTimer = 0;
          post('banned', { msg: pop });
          return;
        }
        if (popup.rejected) {
          pcDismissRejectedSubmit(pop);
          post('pcmanual', { state: 'rejected', attempt: attempt, msg: pop });
          return;
        }
        if (left > 1) { watchSubmitPopup(left - 1); return; }
        pcUnplaceSubmit(); pcManualCardOff(); post('pcmanual', { state: 'revealed', attempt: attempt });
      }, 250);
    })(32);
    var s = document.getElementById('subject'), n = document.getElementById('name');
    post('pcmanual', { state: 'submit', attempt: attempt, title: s ? s.value : '', nick: n ? n.value : '' });
  }
  // 디시는 '사람이 누른' 클릭(신뢰된 클릭)을 행동 분석에 쓰므로 최종 등록은 자동 클릭하지 않음.
  // 대신 보안 확인만 미리 풀어 두고, 사용자가 카드의 '등록'을 한 번 누르면 바로 전송되게 한다.
  function pcRequestNativeTap() {
    if (pcNativeTapSent) return;
    var button = pcSubmitButton();
    if (!button) return;
    var r = button.getBoundingClientRect();
    if (!(r.width > 4 && r.height > 4)) return;
    pcNativeTapSent = true;
    post('pcautotap', { x: r.left + r.width / 2, y: r.top + r.height / 2, w: r.width, h: r.height });
  }
  function pcPrepareCardCheck() {
    pcStopAutoSubmit();
    pcAutoSubmitUntil = Date.now() + 240000;
    if (!pcTsNeeded()) { pcCardText("보안 확인이 필요 없어요.\n아래 '등록'을 눌러 주세요"); setTimeout(pcRequestNativeTap, 250); return; }
    if (pcTsToken()) { pcCardText("보안 확인이 끝났어요.\n아래 '등록'을 눌러 주세요"); setTimeout(pcRequestNativeTap, 250); return; }
    requestTsSolve();
    pcCardText("보안 확인 중이에요.\n끝나면 '등록'을 눌러 주세요");
    pcAutoSubmitTimer = setInterval(function () {
      if (!pcManual || !document.documentElement.classList.contains('dcapp-pcm')) { pcStopAutoSubmit(); return; }
      if (Date.now() > pcAutoSubmitUntil) {
        pcStopAutoSubmit();
        pcCardText("보안 확인 시간이 초과됐어요.\n'등록'을 누르면 다시 시도해요");
        return;
      }
      if (pcTsNeeded() && !pcTsToken()) return;
      pcStopAutoSubmit();
      pcCardText("보안 확인이 끝났어요.\n아래 '등록'을 눌러 주세요");
      setTimeout(pcRequestNativeTap, 250);
    }, 250);
  }
  // 사용자가 누른 '등록'만 앱에 알림. 확인 토큰이 나오기 전에 누르면 디시가 20초 뒤 빈 토큰으로 보내 거절되므로 막음
  window.addEventListener('click', function (e) {
    if (!pcManual || !e.isTrusted || !e.target.closest || !e.target.closest('#write_wrap button.write, button.btn_svc.write, #modify button[type="submit"], #modify button[type="image"]')) return;
    if (pcAutoSubmitting) { e.preventDefault(); e.stopImmediatePropagation(); return; }
    if (pcTsNeeded() && !pcTsToken()) {
      if (document.documentElement.classList.contains('dcapp-pcm-live')) {
        // 실제 등록 버튼을 누른 경우: 자동 체크(직접 클릭→2captcha)만 시작하고 대기·재클릭은 디시 스크립트에 맡김
        requestTsSolve();
        return;
      }
      e.preventDefault(); e.stopImmediatePropagation();
      requestTsSolve();
      post('pcmanual', { state: 'needcheck' });
      pcPrepareCardCheck();
      return;
    }
    pcStopAutoSubmit();
    pcAutoSubmitting = true;
    pcCardText('등록 중…');
    pcWatchManualSubmit();
  }, true);

  function pcNativeSubmit(p) { return pcChain(function () { return pcNativeSubmitLogged(p); }); }
  async function pcNativeSubmitLogged(p) {
    pcUnplaceSubmit();
    pcLog('앱 등록 시작 ' + pcState() + ' 사진=' + (p.blocks || []).filter(function (b) { return b.t === 'image'; }).length);
    var result = await pcNativeSubmitRun(p);
    pcLog('앱 등록 결과 ' + result);
    return result;
  }
  async function pcNativeSubmitRun(p) {
    if (p.manual !== 'live') pcCancelSubmit();
    if (!(await pcEditorReady(10000))) return 'nofield';
    pcMarkWriteFocus();
    var $ = window.jQuery, ed = $('#memo');
    var name = document.getElementById('name'), pw = document.getElementById('password');
    var gall = document.getElementById('gall_nick_name'), use = document.getElementById('use_gall_nick');
    // 닉네임: 갤닉네임 사용(use_gall_nick = Y)이면 적은 값 대신 갤닉으로 올라감 → 다르면 끄고 적음
    if (name && p.nick != null && !name.disabled && !name.readOnly) {
      var useGall = gall && gall.value && (p.useGalleryNick === true || !String(p.nick).trim() ||
        (p.useGalleryNick == null && gall.value === p.nick)) ? 'Y' : 'N';
      if (gall && typeof window.use_gall_nick_name === 'function') { try { window.use_gall_nick_name(useGall, 'write', null, false); } catch (e) {} }
      if (use) use.value = useGall;
      // 갤닉으로 올릴 때는 실제 브라우저처럼 숨은 닉네임 칸을 비워 둠
      setField(name, useGall === 'Y' ? '' : p.nick); name.setAttribute('data-dcapp-user', '1');
    }
    if (pw && p.pw != null) { setField(pw, p.pw); pw.setAttribute('data-dcapp-user', '1'); }
    var code = document.getElementById('code');
    if (code && p.captcha != null) setField(code, p.captcha);
    // 말머리: li를 누르면 디시가 편집기에 안내 글을 덮어쓰므로 값과 표시만 바꿈
    var headInput = document.getElementById('headtext');
    if (headInput && p.head != null && p.head !== '') {
      headInput.value = p.head;
      document.querySelectorAll('.subject_list li[data-no]').forEach(function (li) { li.classList.toggle('sel', li.getAttribute('data-no') === String(p.head)); });
    }
    var subj = document.getElementById('subject');
    setField(subj, p.title || '');

    var blocks = p.blocks || [];
    applyMovieMarkers(blocks);
    var images = blocks.filter(function (b) { return b.t === 'image'; });
    pcDropGuide();
    var fail = await pcUploadImages(ed, images);
    if (fail) return fail;
    var imgHTML = images.map(function (b) { return pcImgCache[b.key] || ''; }).filter(Boolean);
    var html = '', k = 0;
    blocks.forEach(function (b) {
      if (b.t === 'raw') html += b.html;                       // 수정: 원래 있던 사진·디시콘 등은 그대로
      else if (b.t === 'youtube') html += '<p>https://youtu.be/' + b.id + '</p>';   // 디시가 등록할 때 영상으로 바꿈
      else if (b.t === 'image') { if (k < imgHTML.length) html += imgHTML[k++] + '<p><br></p>'; }
      else html += b.html ? b.html : String(b.text || '').split('\n').map(function (l) { return l.length ? '<p>' + escHTML(l) + '</p>' : '<p><br></p>'; }).join('');
    });
    while (k < imgHTML.length) html += imgHTML[k++] + '<p><br></p>';
    pcDropGuide();
    ed.summernote('code', html || '<p><br></p>');
    if (images.length && pcEditable().querySelectorAll('img[data-tempno]').length < images.length) {
      return 'imgmissing:' + pcEditable().querySelectorAll('img[data-tempno]').length + '/' + images.length;
    }
    if (document.activeElement && document.activeElement.blur) document.activeElement.blur();

    var button = pcSubmitButton();
    if (!button) return 'nobutton';
    // 카드·1탭 모두 칸에 실제로 들어간 것을 확인한 뒤에만
    if (p.manual) {
      if (!subj || subj.value !== (p.title || '')) return 'notfilled:제목';
      var body = pcEditable();
      if (blocks.length && !(body && (body.textContent.trim() || body.querySelector('img,video,iframe')))) return 'notfilled:본문';
    }
    if (p.manual === 'live') { document.body.scrollTop; return 'filled'; }
    if (p.manual) return pcManualReady(button);      // PC 글쓰기: 여기까지만. 누르는 것은 사용자
    // 유튜브 링크를 영상으로 바꿀지 묻는 창은 앱에서 이미 정한 것이라 '확인'
    var pageConfirm = window.confirm, sent = false;
    window.confirm = function (m) { return String(m).indexOf('유튜브') >= 0 ? true : pageConfirm.apply(window, arguments); };
    setTimeout(function () { window.confirm = pageConfirm; }, 60000);
    $(document).off('.dcappwr').on('ajaxSend.dcappwr', function (e, xhr, opt) {
      if (/article_submit|modify_submit/.test(String(opt && opt.url))) sent = true;
    });
    // 보안 확인 토큰이 나오기 전에는 누르지 않음
    if (pcTsNeeded()) {
      for (var w2 = 0; w2 < 16 && !pcTsToken(); w2++) await sleep(250);   // 저절로 통과하는 경우를 잠깐 기다림
      if (!pcTsToken()) {
        requestTsSolve();
        if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
        if (!pcTsCard(true)) button.scrollIntoView({ block: 'center' });
        var until = Date.now() + 600000;
        pcSubmitWatch = setInterval(function () {
          if (sent || Date.now() > until) { pcCancelSubmit(); return; }
          if (!pcTsToken()) { pcTsCard(true); return; }
          pcCancelSubmit();
          post('nativewrite', { state: 'resumed' });
          button.click();
        }, 300);
        return 'needcheck';
      }
    }
    button.click();
    for (var t = 0; t < 40 && !sent; t++) await sleep(250);
    return 'submitted';      // 검증에 걸렸으면 디시 안내창을 앱이 띄움
  }
  // PC 글쓰기: .img_dccon의 실제 클릭 처리기가 요청·권한 확인·대왕콘 키를 담당한다.
  // insert_icon에 전달되는 HTML이 이미 완성본이다. 가려진 편집기의 포커스, 10ms 뒤
  // pasteHTML 두 번, DOM 폴링에 의존하지 않고 이 HTML을 네이티브 본문 칸으로 넘긴다.
  var dcconJob = null;
  function dcconReset(id) {
    var job = dcconJob;
    if (!job || job.id !== id) return '';
    var stage = job.stage;
    dcconJob = null;
    if (job.cancel) job.cancel();
    if (job.release) job.release();
    return stage;
  }
  function dcconRequest(job, side, start) {
    return new Promise(function (resolve) {
      var done = false;
      var timer = setTimeout(function () { finish({ error: side + '-timeout' }, true); }, 10000);
      function finish(value, abort) {
        if (done) return;
        done = true;
        clearTimeout(timer);
        job.cancel = null;
        job.prepare = null;
        if (abort && job.xhr) { try { job.xhr.abort(); } catch (e) {} }
        job.xhr = null;
        if (value.error) value.stage = job.stage;
        resolve(value);
      }
      job.cancel = function () { finish({ error: 'cancelled' }, true); };
      function fail(xhr, reason) {
        finish({ error: side + '-' + (reason === 'timeout' ? 'timeout' : xhr.status >= 400 ? 'http-' + xhr.status :
          reason === 'parsererror' ? 'response' : 'network') });
      }
      try { start(finish, fail); }
      catch (e) { finish({ error: side + '-js-' + e.name }, true); }
    });
  }

  // jQuery는 ajaxSend 전에 success/error를 등록한다. prefilter는 페이지당 한 번 설치하고
  // 현재 앱이 누른 글쓰기 버튼의 패키지·상세 번호까지 일치하는 요청에만 적용한다.
  var dcconFilterOwner;
  function watchPcDccon($) {
    if (dcconFilterOwner === $) return;
    $.ajaxPrefilter(function (options, original, xhr) {
      var job = dcconJob;
      if (!job || !job.prepare || !/\/dccon\/insert_icon(?:\?|$)/.test(options.url)) return;
      if (new URL(options.url, location.href).origin !== location.origin) return;
      var data = new URLSearchParams(options.data);
      if (data.get('input_type') !== 'write' || data.get('package_idx') !== job.item.pkg ||
          data.get('detail_idx') !== job.item.detail) return;
      job.prepare(options, xhr);
    });
    dcconFilterOwner = $;
  }
  function pcDcconResponse(success, context, args, item, big) {
    var insert = window.insert_icon, pageAlert = window.alert, html = '', msg = '';
    try {
      // 디시의 동기 success 콜백 안에서만 수집. 네트워크 대기 중에는 페이지 함수를 바꾸지 않는다.
      window.insert_icon = function (value) { html = value; };
      window.alert = function (value) { msg = String(value || '').trim().slice(0, 160); };
      success.apply(context, args);
    } catch (e) {
      return { error: 'pc-response' };
    } finally {
      window.insert_icon = insert;
      window.alert = pageAlert;
    }
    if (msg) return { error: 'denied', msg: msg };
    var template = document.createElement('template');
    template.innerHTML = html;
    var img = template.content.querySelector('img.written_dccon');
    if (!img || !img.getAttribute('src')) return { error: 'pc-response' };
    if (img.getAttribute('detail') !== item.detail) return { error: 'editor-detail' };
    if (big && !img.classList.contains('bigdccon')) return { error: 'big-unavailable' };
    return { t: 'raw', html: img.outerHTML, src: new URL(img.getAttribute('src'), location.href).href, label: '디시콘' };
  }
  async function pcDcconMake(items, big, job) {
    var $ = window.jQuery;
    if (!$ || !document.getElementById('memo') || !document.getElementById('subject')) return { error: 'pc-form' };
    if (!$.ajaxPrefilter || typeof window.insert_icon !== 'function') return { error: 'pc-editor' };
    var dbl = document.getElementById('double_dcon'), king = document.getElementById('big_dcon');
    if (big && !king) return { error: 'big-unavailable' };
    if ($('#div_con').data('processing')) return { error: 'busy' };
    watchPcDccon($);
    job.release = function () { $('#div_con').data('processing', false); };
    var blocks = [];
    for (var k = 0; k < items.length; k++) {
      if (dcconJob !== job) return { error: 'cancelled' };
      var item = job.item = items[k];
      job.stage = 'pc-click-' + (k + 1);
      var result = await dcconRequest(job, 'pc', function (finish, fail) {
        job.prepare = function (options, xhr) {
          job.prepare = null;
          job.xhr = xhr;
          job.stage = 'pc-xhr-' + (k + 1);
          var success = options.success;
          options.timeout = 10000;
          // jQuery의 timeout도 DOM 타이머이므로 XHR 자체에도 상한을 둔다.
          options.xhrFields = Object.assign({}, options.xhrFields, { timeout: 10000 });
          options.error = fail;
          options.success = function () {
            if (dcconJob !== job || job.xhr !== xhr) return;
            job.stage = 'pc-html-' + (k + 1);
            try { finish(pcDcconResponse(success, this, arguments, item, big)); }
            catch (e) { finish({ error: 'pc-response' }); }
          };
        };
        var button = document.createElement('button');
        button.type = 'button'; button.className = 'img_dccon'; button.hidden = true;
        button.setAttribute('package_idx', item.pkg);
        button.setAttribute('detail_idx', item.detail);
        var wasDouble = dbl && dbl.checked, wasBig = king && king.checked;
        document.body.appendChild(button);
        try {
          if (dbl) dbl.checked = false;
          if (king) king.checked = big;
          button.click();
          if (job.prepare && typeof window.ts_cmt_wait !== 'function') finish({ error: 'pc-click' });
        } finally {
          button.remove();
          if (dbl) dbl.checked = wasDouble;
          if (king) king.checked = wasBig;
        }
      });
      if (dcconJob !== job) return { error: 'cancelled' };
      job.release();
      if (result.error) return result;
      blocks.push(result);
    }
    // PC에서는 권한을 각각 확인하지만 네이티브 본문·임시저장·등록에는 한 문단으로 전달한다.
    blocks[0].html = '<p>' + blocks.map(function (b) { return b.html; }).join('') + '</p>';
    return { blocks: [blocks[0]] };
  }

  function prepareDcconEditor(editor, box) {
    editor.summernote('code', '<p><br></p>');
    editor.summernote('focus');
    var range = document.createRange(), sel = window.getSelection();
    range.selectNodeContents(box.firstElementChild || box);
    range.collapse(true);
    sel.removeAllRanges();
    sel.addRange(range);
    editor.summernote('editor.saveRange');
  }
  function dcconBlocks(box, items, big) {
    var media = box.querySelectorAll('img.written_dccon, video.written_dccon');
    if (media.length !== items.length) return { error: 'editor-count' };
    for (var i = 0; i < media.length; i++) {
      if (media[i].getAttribute('detail') !== String(items[i].detail) || !media[i].getAttribute('src')) return { error: 'editor-detail' };
      if (big && !media[i].classList.contains('bigdccon')) return { error: 'big-unavailable' };
    }
    var blocks = editorBlocks(box).filter(function (b) { return b.t === 'raw' && b.label === '디시콘'; });
    blocks.forEach(function (b) { if (b.src && b.src.indexOf('//') === 0) b.src = 'https:' + b.src; });
    return blocks.length ? { blocks: blocks } : { error: 'editor-empty' };
  }
  async function writeInfo() {
    if (!isWritePage()) return null;
    if (isPCWrite()) return pcWriteInfo();
    for (var t = 0; t < 20 && !document.getElementById('subject'); t++) await sleep(250);
    // 글쓰기 양식이 없고 갤러리에서 차단됐다는 안내만 있으면 → 앱이 차단 안내를 띄우고 글쓰기를 막음
    if (!document.getElementById('subject')) {
      var bodyTxt = (document.body ? document.body.innerText : '').replace(/\s+/g, ' ').trim();
      if (bodyTxt.length < 700 && /차단|이용\s?제한/.test(bodyTxt) && !/cloudflare|보안|verify|확인하는 중/i.test(bodyTxt)) {
        return { ok: false, banned: true, msg: bodyTxt.slice(0, 200) };
      }
    }
    var name = document.getElementById('name'), pw = document.getElementById('password');
    var heads = [];
    document.querySelectorAll('#swiper-headtxt li[data-no], .malwrt-lst li[data-no]').forEach(function (li) {
      var a = li.querySelector('a');
      var oc = a && a.getAttribute('onclick') || '';
      if (!/head_select/.test(oc)) return;                       // 관리자 전용 말머리 등은 못 고름
      var no = String(li.getAttribute('data-no'));
      // 말머리별 안내 문구: 디시 head_select()가 #placeholder{말머리번호} 값을 편집기에 넣음 (값에 <br> 같은 HTML이 올 수 있어서 원문 그대로 넘기고 앱이 정리)
      var phEl = document.getElementById('placeholder' + no);
      heads.push({ no: no, name: txt(a), ph: phEl ? phEl.value : '' });
    });
    // 기본 안내 문구(말머리가 없거나 안내가 비어 있을 때): #placeholder0, 없으면 본문 칸의 data-ph
    var ph0 = document.getElementById('placeholder0'), textboxEl = document.getElementById('textbox');
    var phDefault = ph0 ? ph0.value : (textboxEl ? (textboxEl.getAttribute('data-ph') || '') : '');
    var ht = document.getElementById('headtext');
    var cap = document.getElementById('dcblock'), capImg = null;
    var capInput = cap ? (document.querySelector('#dcblock input, .code-img input, input[name="code"], #code') || null) : null;
    var capPh = capInput ? (capInput.getAttribute('placeholder') || '') : '';
    var capLen = capInput ? (parseInt(capInput.getAttribute('maxlength'), 10) || 0) : 0;
    if (cap) {
      var im = document.querySelector('.code-img img');
      if (im && im.src) {
        try {
          var blob = await (await fetch(im.src, { credentials: 'include' })).blob();
          capImg = await new Promise(function (res) { var r = new FileReader(); r.onload = function () { res(r.result); }; r.readAsDataURL(blob); });
        } catch (e) {}
      }
    }
    var gname = document.querySelector('.gall-tit-lnk, .gall-tit');
    // 글 수정 화면: 원래 내용을 글자 칸 / 그대로 둘 칸(사진·디시콘·동영상 등)으로 나눠 앱에 넘김
    var mode = (document.getElementById('mode') || {}).value || '';
    var blocks = [];
    if (mode === 'modify') {
      var ed = null;
      for (var w = 0; w < 20 && !ed; w++) { ed = document.querySelector('.note-editable'); if (!ed) await sleep(250); }
      if (ed) blocks = editorBlocks(ed);
    }
    var subjEl = document.getElementById('subject');
    return {
      mode: mode, title: subjEl ? subjEl.value : '', blocks: blocks,
      ok: !!document.getElementById('subject'),
      anon: !!(name || pw),
      galleryNick: name && pw && mode !== 'modify' ? mobileGalleryNick() : '',
      nick: name ? name.value : '', nickLocked: !!(name && (name.disabled || name.readOnly)),
      pw: pw ? pw.value : '',
      heads: heads, head: ht ? String(ht.value) : '', phDefault: phDefault,
      captcha: !!cap, captchaImg: capImg, captchaPh: capPh, captchaLen: capLen,
      gallery: gname ? txt(gname).trim() : ''
    };
  }
  async function refreshCaptcha() {
    if (isPCWrite()) return pcRefreshCaptcha();
    function image() { return document.querySelector('.code-img img'); }
    return refreshCodeImage(document, image, document.getElementById('captcha_reload') || image());
  }
  // 디시 편집기 내용 → 글자 칸 / 그대로 둘 칸(사진·디시콘·동영상·유튜브·투표 등)
  function mediaLabel(n) {
    var html = n.outerHTML || '';
    var media = n.matches('img, iframe, video, embed, object') ? n : n.querySelector('img, iframe, video, embed, object');
    var src = media ? (media.getAttribute('src') || media.getAttribute('data-src') || '') : '';
    if (/dccon/i.test(src) || /written_dccon/.test(html)) return { label: '디시콘', src: src };   // 미리보기용 주소
    if (/youtube|youtu\.be|ytimg/i.test(src + html)) {
      // 미리보기: 영상 ID로 유튜브 썸네일 주소 만들기
      var m = (src + ' ' + html).match(/(?:embed\/|watch\?v=|youtu\.be\/|\/vi\/|[?&]v=)([A-Za-z0-9_-]{11})/);
      return { label: '유튜브', src: m ? 'https://i.ytimg.com/vi/' + m[1] + '/hqdefault.jpg' : '' };
    }
    if (/series/i.test(n.className || '') || /order-series/.test(html.slice(0, 200))) return { label: '시리즈', src: '' };
    if (/vote|poll/i.test(src + ' ' + (n.className || '') + html.slice(0, 300))) return { label: '투표', src: '' };
    if (/movie|video/i.test(src + html.slice(0, 300)) || (media && media.tagName === 'VIDEO')) {
      // 디시가 만든 동영상 칸에 썸네일 그림이 있으면 그걸로 미리보기
      var th = n.querySelector('img') || (media && media.getAttribute('poster') ? { src: media.getAttribute('poster') } : null);
      return { label: '동영상', src: th && th.src ? th.src : '' };
    }
    if (media && media.tagName === 'IMG') return { label: '사진', src: src };
    if (n.matches('table') || n.querySelector('table')) return { label: '표 (원본 그대로)', src: '' };
    if (n.matches('ul, ol')) return { label: '목록 (원본 그대로)', src: '' };
    var words = (n.textContent || '').replace(/\s+/g, ' ').trim();
    if (words) return { label: '원본: ' + words.slice(0, 30), src: '' };
    return { label: '첨부', src: '' };
  }
  // 앱에서 글자로 고칠 수 있는 문단: 글자와 아래 꾸밈 태그만 든 것. 그 밖(표·목록·인용·카드·첨부 칸 등)은 원본 칸으로 그대로 둠
  var RICH_INLINE = /^(SPAN|B|STRONG|I|EM|U|INS|S|STRIKE|DEL|A|FONT|BR)$/;
  function richOnly(el) {
    return Array.prototype.every.call(el.childNodes, function (c) {
      if (c.nodeType === 3 || c.nodeType === 8) return true;
      return c.nodeType === 1 && RICH_INLINE.test(c.tagName) && !c.getAttribute('contenteditable') && richOnly(c);
    });
  }
  var colorProbe = null;
  function hexColor(value) {      // 색 이름·#abc·rgb() → #rrggbb. 검정에 가까운 색은 기본색으로 (어두운 화면에서 안 보이지 않게, 손대지 않은 문단은 원본 그대로 나감)
    if (!value) return null;
    colorProbe = colorProbe || document.createElement('span');
    colorProbe.style.color = ''; colorProbe.style.color = value;
    if (!colorProbe.style.color) return null;
    document.body.appendChild(colorProbe);
    var m = getComputedStyle(colorProbe).color.match(/\d+/g);
    colorProbe.remove();
    if (!m || (+m[0] < 64 && +m[1] < 64 && +m[2] < 64)) return null;
    return '#' + m.slice(0, 3).map(function (n) { return ('0' + (+n).toString(16)).slice(-2); }).join('');
  }
  var FONT_TAG_PX = { '1': 10, '2': 13, '3': 16, '4': 18, '5': 24, '6': 32, '7': 48 };
  var SIZE_WORD_PX = { 'x-small': 10, 'small': 13, 'medium': 16, 'large': 18, 'x-large': 24, 'xx-large': 32, 'xxx-large': 48 };
  // 바깥 태그부터 차례로 덧입힘 (안쪽이 이김)
  function applyRich(f, el) {
    var tag = el.tagName, st = el.style;
    if (tag === 'B' || tag === 'STRONG') f.bold = true;
    if (tag === 'I' || tag === 'EM') f.italic = true;
    if (tag === 'U' || tag === 'INS') f.underline = true;
    if (tag === 'S' || tag === 'STRIKE' || tag === 'DEL') f.strike = true;
    if (tag === 'A' && el.getAttribute('href')) f.link = el.getAttribute('href');
    if (tag === 'FONT') {
      var fs = FONT_TAG_PX[el.getAttribute('size')]; if (fs) f.size = fs;
      var fc = hexColor(el.getAttribute('color')); if (fc) f.color = fc;
    }
    if (st.fontWeight) f.bold = /bold/.test(st.fontWeight) || parseInt(st.fontWeight, 10) >= 600;
    if (st.fontStyle) f.italic = /italic|oblique/.test(st.fontStyle);
    var deco = st.textDecorationLine || st.textDecoration || '';
    if (/underline/.test(deco)) f.underline = true;
    if (/line-through/.test(deco)) f.strike = true;
    var z = st.fontSize;
    if (z) {
      var px = /px$/.test(z) ? parseFloat(z) : (/pt$/.test(z) ? parseFloat(z) * 4 / 3 : SIZE_WORD_PX[z]);
      if (px) f.size = Math.round(px);
    }
    if (st.color) f.color = hexColor(st.color);
  }
  // 문단 하나 → { text, runs } (runs의 자리는 UTF-16 단위, 앱의 글자 칸과 같음)
  function richParagraph(el) {
    var chars = [], fmts = [];
    (function walk(n, f) {
      Array.prototype.forEach.call(n.childNodes, function (c) {
        if (c.nodeType === 3) {
          var t = c.textContent.replace(/[\t\r\n ]+/g, ' ').replace(/\u00a0/g, ' ').replace(/[\u200b\ufeff]/g, '');
          for (var i = 0; i < t.length; i++) { chars.push(t[i]); fmts.push(f); }
        } else if (c.nodeType === 1) {
          if (c.tagName === 'BR') { chars.push('\n'); fmts.push({}); return; }
          var g = {}; for (var k in f) g[k] = f[k];
          applyRich(g, c);
          walk(c, g);
        }
      });
    })(el, (function () { var f = {}; if (RICH_INLINE.test(el.tagName) || el.style) applyRich(f, el); return f; })());
    if (chars[chars.length - 1] === '\n') { chars.pop(); fmts.pop(); }      // 빈 줄·문단 끝 자리용 <br>
    while (chars[0] === ' ') { chars.shift(); fmts.shift(); }
    while (chars[chars.length - 1] === ' ') { chars.pop(); fmts.pop(); }
    var runs = [], last = null, lastKey = '';
    fmts.forEach(function (f, i) {
      var key = (f.bold || f.italic || f.underline || f.strike || f.size || f.color || f.link) ? JSON.stringify(f) : '';
      if (!key) { last = null; lastKey = ''; return; }
      if (last && key === lastKey) { last.length++; return; }
      last = { start: i, length: 1 };
      for (var k in f) if (f[k]) last[k] = f[k];
      lastKey = key; runs.push(last);
    });
    return { text: chars.join(''), runs: runs };
  }
  function editorBlocks(ed) {
    var blocks = [], parts = [];
    var flush = function () {
      if (!parts.length) return;
      blocks.push({ t: 'text', text: parts.map(function (p) { return p.text; }).join('\n'), parts: parts });
      parts = [];
    };
    var para = function (p, html) { p.html = html; parts.push(p); };
    var rawBlock = function (n) {
      flush();
      var m = mediaLabel(n);
      blocks.push({ t: 'raw', html: n.outerHTML, src: m.src, label: m.label });
    };
    (function visit(root) {
      Array.prototype.forEach.call(root.childNodes, function (n) {
        if (n.nodeType === 3) {
          var t = n.textContent.trim();
          if (t) para({ text: t, runs: [] }, '<p>' + escHTML(t) + '</p>');
          return;
        }
        if (n.nodeType !== 1) return;
        if (n.tagName === 'BR') { para({ text: '', runs: [] }, '<p><br></p>'); return; }
        var media = n.matches('img, iframe, video, embed, object') || !!n.querySelector('img, iframe, video, embed, object');
        var special = /vote|poll|movie|series|block|card|og-/i.test(n.className || '') || !!n.getAttribute('contenteditable');
        if (media || special) {
          // 속성 없는 감싸개(div) 안에 문단과 첨부가 섞여 있으면 풀어서 문단은 고칠 수 있게
          if (n.tagName === 'DIV' && !n.attributes.length && n.querySelector(':scope > p, :scope > div')) { visit(n); return; }
          rawBlock(n); return;
        }
        if ((n.tagName === 'P' || n.tagName === 'DIV') && richOnly(n)) { para(richParagraph(n), n.outerHTML); return; }
        if (RICH_INLINE.test(n.tagName) && richOnly(n)) {
          var box = document.createElement('p'); box.appendChild(n.cloneNode(true));
          para(richParagraph(box), box.outerHTML); return;
        }
        if (n.tagName === 'DIV' && !n.attributes.length) { visit(n); return; }
        rawBlock(n);      // 표·목록·인용·제목 등 앱 글자 칸으로 옮길 수 없는 것
      });
    })(ed);
    flush();
    return blocks;
  }

  // 동영상·디시콘·유튜브·투표: 디시 기능을 그대로 써서 편집기에 넣게 한 뒤, 넣은 것을 앱 글쓰기로 가져옴
  function editorEl() { return document.querySelector('.note-editable') || document.getElementById('textbox'); }

  function clearEditor() {
    var $ = window.jQuery, ed = $ && $('#textbox');
    if (ed && ed.length && ed.summernote) ed.summernote('code', ''); else { var b = editorEl(); if (b) b.innerHTML = ''; }
  }
  function openWebFeature(kind) {
    if (!isWritePage()) return 'notwrite';
    clearEditor();                                  // 앱 글쓰기 내용은 앱이 들고 있음 → 편집기는 비워 두고 새로 넣은 것만 가져감
    try {
      var $ = window.jQuery, ed = $ && $('#textbox');
      if (ed && ed.summernote) { ed.summernote('focus'); ed.summernote('editor.saveRange'); }
      if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
    } catch (e) {}
    try {
      if (kind === 'dccon') { if (typeof window.show_dccon !== 'function') return 'nofeature'; window.show_dccon('writeContent'); }
      else if (kind === 'youtube') { if (typeof window.youtube_search_on !== 'function') return 'nofeature'; window.youtube_search_on(); }
      else if (kind === 'vote') { if (typeof window.show_vote !== 'function') return 'nofeature'; window.show_vote(1); }
      else return 'nofeature';
    } catch (e) { return 'error:' + e.message; }
    return 'opened';
  }
  // ---------- 동영상 (앱이 파일을 올리고, 정보 등록·본문 삽입은 이 글쓰기 페이지의 요청·코드를 그대로 씀) ----------
  function ajaxP(o) {
    return new Promise(function (resolve) {
      o.success = function (d) { resolve({ data: d }); };
      o.error = function (x) { resolve({ error: (x && x.status) || 0 }); };
      if (!o.timeout) o.timeout = 20000;
      window.jQuery.ajax(o);
    });
  }
  function fieldValue(sel) { var e = document.querySelector(sel); return e ? String(e.value || '') : ''; }
  // 올리기 전에: 비회원 시간 제한과 IP 확인을 디시 글쓰기 창과 같게 하고, 업로드에 필요한 값을 돌려줌
  async function movieContext(p) {
    if (!isWritePage() || !window.jQuery) return { msg: '글쓰기 화면이 아직 준비되지 않았어요' };
    var pc = isPCWrite();
    if (p && p.anon) {
      var now = new Date(), closed = now.getDay() === 0 || now.getDay() === 6 || now.getHours() <= 8 || now.getHours() >= 18;
      if (!closed) {
        var ymd = '' + now.getFullYear() + ('0' + (now.getMonth() + 1)).slice(-2) + ('0' + now.getDate()).slice(-2);
        var h = await ajaxP({ url: 'https://json.dcinside.com/json3/getHoliday.php', dataType: 'jsonp', jsonp: 'jsoncallback', timeout: 6000 });
        if (h.data) window.jQuery.each(h.data, function (i, e) { if (String(e.date) === ymd) closed = true; });
      }
      if (closed) return { msg: '비회원은 당분간 평일 9시~18시에만 동영상 등록이 가능합니다.' };
      if (!pc) {
        var f = await ajaxP({ type: 'POST', url: '/ajax/i_filter', data: { id: fieldValue('#gall_id') }, dataType: 'json' });
        if (f.data && f.data.result === false) return { msg: String(f.data.cause || '지금은 동영상을 올릴 수 없어요') };
      }
    }
    var id, rkey;
    if (pc) {
      id = fieldValue('#id'); rkey = fieldValue('#r_key');
      var type = fieldValue('#_GALLTYPE_');
      if (type === 'MI') id = 'mi$' + id;
      if (type === 'PR') id = 'pr$' + id;
    } else {
      id = fieldValue('#ImgFree input[name=id]'); rkey = fieldValue('#ImgFree input[name=r_key]');
      if (!document.getElementById('upload_mov')) return { msg: '이 갤러리에서는 동영상을 쓸 수 없어요' };
    }
    if (!id || !rkey) return { msg: '글쓰기 화면에서 업로드 값을 읽지 못했어요' };
    return { ok: true, isPC: pc, id: id, rkey: rkey, ua: navigator.userAgent };
  }
  // 대표 이미지는 서버가 늦게 만들 수 있음 → 디시 창처럼 열릴 때까지 기다림
  async function waitImage(url) {
    for (var i = 0; url && i < 15; i++) {
      var ok = await new Promise(function (resolve) { var im = new Image(); im.onload = function () { resolve(true); }; im.onerror = function () { resolve(false); }; im.src = url; });
      if (ok) return true;
      await sleep(2000);
    }
    return false;
  }
  async function movieRegister(p) {
    if (!isWritePage() || !window.jQuery) return { msg: '글쓰기 화면이 아니에요' };
    var $ = window.jQuery, pc = isPCWrite(), found, no;
    if (!(await waitImage(p.thumb))) return { msg: '영상 대표 이미지를 만들지 못했어요' };
    if (pc) {
      var galleryID = fieldValue('#id');
      var r = await ajaxP({ type: 'POST', url: '/ajax/movie_ajax/regist_movie', dataType: 'json', cache: false, data: {
        gallery_id: galleryID, thum_url: encodeURIComponent(p.thumb), movie_comment: String(p.desc || '').trim(), download_y: p.download ? '1' : '0',
        tags: p.tags || [], file_no: p.fileNo, o_width: p.width, o_height: p.height, _GALLTYPE_: fieldValue('#_GALLTYPE_') } });
      if (!r.data) return { msg: '영상 등록 응답이 없어요 (' + r.error + ')' };
      if (r.data.result !== 'success' || !r.data.no) return { msg: String(r.data.msg || '영상을 등록하지 못했어요') };
      no = String(r.data.no);
      no = no.replace(/\D/g, '');
      // 디시 글쓰기 창이 편집기에 넣는 것과 같은 영상 칸. 편집기에 붙여 넣었다가 가져오면 시점에 따라 비어서, 칸을 그대로 만듦
      // (디시가 함께 보내는 movieIdx_arr는 등록 직전에 applyMovieMarkers가 맞춤)
      var frame = '<p><iframe src="https://' + location.host + '/board/movie/movie?no=' + no + '" name="movieIcon" id="movieIcon' + no +
        '" frameborder="0" style="display:block; width:100vw; height: 100vh" scrolling="no"></iframe></p>';
      return { ok: true, html: movieMarker(p, no) + frame };
    } else {
      clearEditor();
      var csrf = (document.querySelector('meta[name="csrf-token"]') || {}).content || '';
      var tags = (p.tags || []).join('|');
      var m = await ajaxP({ type: 'POST', url: '/movie/insert-mvinfo', dataType: 'json', headers: { 'X-CSRF-TOKEN': csrf }, data:
        'mv_thumb=' + encodeURIComponent(p.thumb) + '&mv_width=' + encodeURIComponent(p.width) + '&mv_height=' + encodeURIComponent(p.height) +
        '&mv_desc=' + encodeURIComponent(String(p.desc || '')) + '&mv_allow_down=' + (p.download ? '1' : '0') + '&mv_tag=' + encodeURIComponent(tags) +
        '&id=' + encodeURIComponent(fieldValue('#gall_id')) });
      if (!m.data) return { msg: '영상 등록 응답이 없어요 (' + m.error + ')' };
      if (m.data.result !== true) return { msg: String(m.data.cause || '영상을 등록하지 못했어요') };
      var ed = $('#textbox');
      if (!ed.length || !ed.summernote) return { msg: '편집기를 찾지 못했어요' };
      no = String(m.data.mv_no);
      ed.summernote('focus'); ed.summernote('editor.saveRange');
      ed.summernote('insertMovie', m.data.mv_thumb, p.fileNo + '|' + m.data.mv_no + '|' + m.data.mv_token, String(p.desc || ''));
      found = '.mv';
    }
    var box = null;
    for (var i = 0; i < 40 && !box; i++) { await sleep(150); box = pcOrMobileEditor() && pcOrMobileEditor().querySelector(found); }
    if (!box) return { msg: '영상 칸이 편집기에 들어가지 않았어요' };
    await sleep(200);
    var html = collectWebInserts().filter(function (b) { return b.t === 'raw'; }).map(function (b) { return b.html; }).join('');
    if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
    if (!html) return { msg: '영상 칸을 가져오지 못했어요' };
    return { ok: true, html: movieMarker(p, no) + html };
  }
  function movieMarker(p, no) { return '<!--dcapp-movie:' + String(p.fileNo).replace(/\D/g, '') + ':' + String(no).replace(/\D/g, '') + ':' + (p.full ? 1 : 0) + '-->'; }
  function pcOrMobileEditor() { return document.querySelector('.note-editable'); }
  // 본문을 편집기에 채우기 직전: 영상 칸의 표시를 떼고, 디시가 등록할 때 함께 보내는 숨은 값을 맞춤
  function applyMovieMarkers(blocks) {
    var found = [];
    (blocks || []).forEach(function (b) {
      var m = b.t === 'raw' && /^<!--dcapp-movie:(\d+):(\d+):([01])-->/.exec(b.html || '');
      if (m) { found.push(m); b.html = b.html.slice(m[0].length); }
    });
    if (!found.length) return;
    var enc = found[found.length - 1][3];
    ['enc_after', 'movie_upload_type_val', 'movieData'].forEach(function (id) {
      var e = document.getElementById(id);
      if (e) e.value = id === 'movieData' ? '1' : enc;
    });
    if (window.movieIdx_arr) found.forEach(function (m) {
      if (!window.movieIdx_arr.some(function (x) { return String(x[1]) === m[2]; })) window.movieIdx_arr.push([m[1], m[2]]);
    });
  }
  // ---------- 투표 만들기 (앱 화면에서 쓴 것을 디시 투표 양식에 채워 등록) ----------
  // 디시 투표 창(#votePopup)은 띄우지 않는다. 디시 양식(#voteUpload)의 칸을 채우고 디시 vote_submit을 그대로 불러서
  // 디시가 투표를 만들고 편집기에 투표 칸을 넣게 한다. 결과는 기존처럼 collectWebInserts로 앱이 가져간다.
  // 보기 사진 한 장을 디시 투표 사진 올리기(uploadVote)로 올림. 끝나면 보기 칸에 주소가 들어가고 'ok', 실패면 'fail'
  function voteUploadImage(sort, o) {
    return new Promise(function (resolve) {
      var $ = window.jQuery;
      var input = document.querySelector('#vote_img_form input[name=vote_img]');
      if (!input || typeof window.uploadVote !== 'function') return resolve('nofeature');
      var bin = atob(o.b64), bytes = new Uint8Array(bin.length);
      for (var k = 0; k < bin.length; k++) bytes[k] = bin.charCodeAt(k);
      var dt = new DataTransfer();
      dt.items.add(new File([bytes], 'vote_' + sort + '.' + o.ext, { type: o.mime }));
      $('input[name=vote_img_sort]').val(String(sort));
      $('input[name=vote_img_' + sort + ']').val('');
      input.files = dt.files;
      input.dispatchEvent(new Event('change', { bubbles: true }));    // 디시 인라인 onchange → uploadVote
      var waited = 0, timer = setInterval(function () {
        waited += 200;
        if ($('input[name=vote_img_' + sort + ']').val()) { clearInterval(timer); resolve('ok'); }
        else if (input.value === '' && waited > 400) { clearInterval(timer); resolve('fail'); }   // 디시가 응답 뒤 파일 칸을 비움
        else if (waited >= 60000) { clearInterval(timer); resolve('timeout'); }
      }, 200);
    });
  }
  // 디시 투표 폼에 값을 채워 등록 (디시 투표 창은 띄우지 않음). 보기 사진·기간·공개·권한까지 디시 폼 칸과 같은 값
  async function submitVote(p) {
    if (!isWritePage()) return 'notwrite';
    var $ = window.jQuery;
    if (!$ || typeof window.vote_submit !== 'function' || !$('#voteUpload').length) return 'nofeature';
    if ($('#poll_no').val()) return 'hasPoll';     // 글 하나에 투표는 하나
    var title = String(p.title || '').trim();
    var opts = (p.options || []).map(function (o) {
      return { text: String(o.text || '').trim(), b64: o.b64 || '', mime: o.mime || 'image/jpeg', ext: o.ext || 'jpg' };
    });
    if (!title || title.length > 40 || opts.length < 2 || opts.length > 20 ||
        opts.some(function (o) { return !o.text || o.text.length > 30; })) return 'invalid';
    // 이전 시도의 보기·사진·설정을 디시 초기화 함수로 지운 뒤 채움
    if (typeof window.resetVote === 'function') { try { window.resetVote(); } catch (e) {} }
    var guard = 0;
    while ($('#voteList > li > .item > input').length < opts.length && guard++ < 25) {
      if (typeof window.addVote !== 'function') return 'nofeature';
      window.addVote();                            // 디시 '보기 추가' (보기 칸과 복수 선택 개수 칸을 함께 늘림)
    }
    var inputs = $('#voteList > li > .item > input');
    if (inputs.length !== opts.length) return 'nofeature';
    inputs.each(function (i) { $(this).val(opts[i].text); });
    // 보기 사진: 한 장씩 올림 (올라가면 보기 칸에 디시 주소가 들어감)
    for (var i = 0; i < opts.length; i++) {
      if (!opts[i].b64) continue;
      var r = await voteUploadImage(inputs.eq(i).data('sort'), opts[i]);
      if (r !== 'ok') return 'imgfail:' + (i + 1);
    }
    var form = $('#voteUpload');
    function setCheck(el, on) { if (el.is(':checked') !== !!on) el.prop('checked', !!on).trigger('change'); }
    function selectVal(sel, v) { if (v != null && sel.find('option[value="' + v + '"]').length) sel.val(String(v)); }
    form.find('input[name=vote_title]').val(title);
    setCheck(form.find('input[name=vote_multi]'), p.multi);
    if (p.multi) selectVal(form.find('select[name=vote_multi_cnt]'), Math.max(2, Math.min(opts.length, parseInt(p.multiCount, 10) || 2)));
    setCheck(form.find('input[name=end_date]'), p.endDate);                 // 종료 시간 설정 (끄면 작성자가 종료할 때까지)
    if (p.endDate) {
      if (p.date) form.find('input[name=vote_date]').val(String(p.date));
      selectVal(form.find('select[name=vote_hour]'), p.hour);
      selectVal(form.find('select[name=vote_minute]'), p.minute);
    }
    setCheck(form.find('input[name=vote_preview]'), p.preview);             // 종료 전 결과 미리보기 (결과 공개)
    selectVal(form.find('#vote_permission'), p.permission);                 // A: 모두 · M: 고정닉만
    // 디시 팝업은 숨기고, 편집기에 투표 칸을 넣을 자리를 잡음 (openWebFeature와 같은 준비)
    try { $('#votePopup').hide(); } catch (e) {}
    clearEditor();
    try {
      $('#textbox').summernote('focus');
      $('#textbox').summernote('editor.saveRange');
    } catch (e) {}
    try { window.vote_submit(); } catch (e) { return 'error:' + e.message; }   // 동기 요청이라 끝나면 바로 결과가 보임
    return $('#poll_no').val() ? 'ok' : 'failed';
  }
  // ---------- 시리즈 만들기 (앱 화면에서 쓴 제목·게시물 주소를 디시 시리즈 창에 채워 디시 함수로 만듦) ----------
  // 디시 시리즈 창(#seriesPopup)은 띄우지 않는다. 주소 확인(addSeries)과 저장(saveSeries('insert'))은 디시 함수 그대로,
  // 저장되면 편집기에 시리즈 칸이 들어가고 기존처럼 collectWebInserts로 앱이 가져간다. 등록은 write_submit이 디시 양식에 넣음.
  function submitSeries(p) {
    if (!isWritePage()) return 'notwrite';
    var $ = window.jQuery;
    if (!$ || typeof window.addSeries !== 'function' || typeof window.saveSeries !== 'function' || !$('#seriesPopup').length) return 'nofeature';
    var title = String(p.title || '').trim();
    var urls = (p.urls || []).map(function (u) { return String(u).trim(); }).filter(function (u) { return u !== ''; });
    if (!title || title.length > 20 || urls.length < 1 || urls.length > 50) return 'invalid';
    if ((p.existing || 0) >= 5) return 'limit';                  // 디시: 시리즈는 글 하나에 5개까지
    if (window.series_order_no < 1) { try { localStorage.removeItem('upload_series'); } catch (e) {} }   // 처음 만드는 시리즈: 옛 목록 지움 (seriesPop과 같음)
    $('#seriesBoxBottom').html('').show();
    $('#seriesTitle').val(title);
    $('#urlText').val(urls.join('\n'));
    try { window.addSeries(); } catch (e) { return 'error:' + e.message; }   // 디시 서버에서 게시물 주소 확인 (동기)
    if (!$('#seriesBoxBottom > li').length) { $('#seriesBoxBottom').html(''); return 'nourl'; }
    var bad = $('#seriesBoxBottom input[name=is_allowed_series]').filter(function () { return $(this).val() == '0'; }).length;
    if (bad > 0) { $('#seriesBoxBottom').html(''); return 'notallowed'; }
    clearEditor();                                              // openWebFeature와 같은 준비: 편집기에는 새로 넣은 시리즈만
    try {
      $('#textbox').summernote('focus');
      $('#textbox').summernote('editor.saveRange');
    } catch (e) {}
    try { window.saveSeries('insert'); } catch (e) { return 'error:' + e.message; }   // 제목·주소 저장 + 편집기에 시리즈 칸
    return $('.note-editable .block.series').length ? 'ok' : 'failed';
  }
  // ---------- 디시콘 바로 넣기 (앱 화면에서 고름) ----------
  // 디시 웹이 쓰는 그대로 목록을 받아(getDccon / getDccon_tab) 앱에 넘기고, 고르면 디시 방식(dccon_chk + insertDccon)으로 칸을 만듦
  function dcconAjax(url, data) {
    return new Promise(function (res) {
      if (!window.jQuery) return res('');
      window.jQuery.ajax({ type: 'POST', url: url, data: data || {}, dataType: 'html' })
        .done(function (h) { res(h || ''); }).fail(function () { res(''); });
    });
  }
  function parseDcconItems(root) {
    var out = [];
    root.querySelectorAll('a[data-dccon-detail][data-dccon-package]').forEach(function (a) {
      var im = a.querySelector('img');
      var src = im ? (im.getAttribute('data-src') || im.getAttribute('data-original') || '') : '';
      if (/dccon_loading/.test(src)) src = '';
      out.push({ pkg: String(a.getAttribute('data-dccon-package')), detail: String(a.getAttribute('data-dccon-detail')),
                 src: src, alt: im ? (im.getAttribute('alt') || '') : '' });
    });
    return out;
  }
  var dcconBoxes = {};
  var RECENT_DCCON_KEY = 'dcapp_pc_recent_dccon';
  function readLocalRecentDccon() {
    try {
      var arr = JSON.parse(localStorage.getItem(RECENT_DCCON_KEY) || '[]');
      return Array.isArray(arr) ? arr.filter(function (x) { return x && x.pkg && x.detail && x.src; }) : [];
    } catch (e) { return []; }
  }
  function recordLocalRecentDccon(pkg, detail) {
    try {
      var found = null;
      Object.keys(dcconBoxes).some(function (k) {
        var list = dcconBoxes[k] || [];
        for (var i = 0; i < list.length; i++) {
          if (String(list[i].pkg) === pkg && String(list[i].detail) === detail) { found = list[i]; return true; }
        }
        return false;
      });
      if (!found) return;
      var cur = readLocalRecentDccon().filter(function (x) { return !(String(x.pkg) === pkg && String(x.detail) === detail); });
      cur.unshift({ pkg: String(found.pkg), detail: String(found.detail), src: String(found.src), title: String(found.title || '') });
      if (cur.length > 24) cur = cur.slice(0, 24);
      localStorage.setItem(RECENT_DCCON_KEY, JSON.stringify(cur));
      delete dcconBoxes['0'];
    } catch (e) {}
  }
  var dcconMemCache = null;
  var dcconAccountSig = '';
  var DCCON_CACHE_KEY = 'dcapp_pc_dccon_cache_v1';
  var DCCON_CACHE_TTL = 5 * 60 * 1000;
  function clearDcconCache(clearRecent) {
    dcconMemCache = null;
    dcconBoxes = {};
    try { sessionStorage.removeItem(DCCON_CACHE_KEY); } catch (e) {}
    if (clearRecent) {
      try { localStorage.removeItem(RECENT_DCCON_KEY); } catch (e) {}
    }
    try {
      for (var i = localStorage.length - 1; i >= 0; i--) {
        var k = localStorage.key(i);
        if (k && /^show_dccon_layer/.test(k)) localStorage.removeItem(k);
      }
    } catch (e) {}
    return true;
  }
  function pcDcconCacheSig() {
    var st = loginState();
    var uid = (document.getElementById('user_id') || {}).value || '';
    var isLogin = (document.getElementById('is_login') || {}).value || '';
    var ci = dcconCsrf().slice(0, 12);
    return dcconAccountSig + '|' + st + '|' + uid + '|' + isLogin + '|' + ci;
  }
  // 디시콘 목록이 안 뜰 때 원인을 볼 수 있게 실패만 기록 (진단과 최근 요청 기록에 남음)
  var dcconErrors = [];
  function dcconFail(body, status, why) {
    var q = new URLSearchParams(body || '');
    var what = 'target=' + (q.get('target') || '') + ' page=' + (q.get('page') || '') + (q.get('ci_t') ? '' : ' ci_t없음');
    var line = new Date().toISOString().slice(11, 19) + ' ' + what + ' HTTP ' + status + ' ' + String(why).replace(/\s+/g, ' ').slice(0, 120);
    dcconErrors.push(line);
    if (dcconErrors.length > 8) dcconErrors.shift();
    try { window.dispatchEvent(new CustomEvent('dcapp-netlog', { detail: { url: '/dccon/lists ' + what + ' (실패)', status: status, body: line } })); } catch (e) {}
  }
  var pcDcconStatus = 0;     // 마지막 요청의 HTTP 상태 (0 = 연결 실패·시간 초과)
  async function pcDcconPost(body, timeoutMs) {
    var ctrl = typeof AbortController === 'function' ? new AbortController() : null;
    var limit = timeoutMs || 8000;
    var timer = ctrl ? setTimeout(function () { try { ctrl.abort(); } catch (e) {} }, limit) : null;
    var status = 0;
    try {
      var res = await fetch('/dccon/lists', {
        method: 'POST',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', 'X-Requested-With': 'XMLHttpRequest' },
        body: body,
        signal: ctrl ? ctrl.signal : undefined
      });
      status = pcDcconStatus = res.status;
      var text = (await res.text() || '').trim();
      if (!res.ok) { dcconFail(body, status, text.slice(0, 80) || '빈 응답'); return ''; }
      if (!text) dcconFail(body, status, '빈 응답');
      return text;
    } catch (e) {
      pcDcconStatus = status;
      dcconFail(body, status, e && e.name === 'AbortError' ? '시간 초과(' + limit / 1000 + '초)' : (e && (e.name + ': ' + e.message)));
      return '';
    }
    finally { if (timer) clearTimeout(timer); }
  }
  // 목록 응답(JSON, list 배열)만 인정. 아니면 앞 80자를 남김
  function parseDcconList(body, txt) {
    if (!txt) return null;
    try {
      var j = JSON.parse(txt);
      if (j && Array.isArray(j.list)) return j;
    } catch (e) {}
    dcconFail(body, pcDcconStatus, '목록이 아님: ' + txt.slice(0, 80));
    return null;
  }
  function mergeRecentDccon(serverList) {
    var normURL = function (u) { return !u ? '' : (u.indexOf('//') === 0 ? 'https:' + u : u); };
    var out = [], seen = {};
    var add = function (it) {
      if (!it || !it.pkg || !it.detail || !it.src) return;
      var k = String(it.pkg) + ':' + String(it.detail);
      if (seen[k]) return;
      seen[k] = true;
      out.push({ pkg: String(it.pkg), detail: String(it.detail), src: normURL(String(it.src)), title: String(it.title || '') });
    };
    readLocalRecentDccon().forEach(add);
    (serverList || []).forEach(add);
    return out.slice(0, 24);
  }
  function parseServerRecentText(txt) {
    var out = [];
    if (!txt || (txt.charAt(0) !== '{' && txt.charAt(0) !== '[')) return out;
    try {
      var json = JSON.parse(txt);
      var arr = Array.isArray(json) ? json : (json.list || json.recent || json.detail || []);
      arr.forEach(function (entry) {
        if (Array.isArray(entry.detail)) {
          entry.detail.forEach(function (it) {
            out.push({ pkg: it.package_idx || entry.package_idx, detail: it.detail_idx, src: it.list_img || it.path, title: it.title || '' });
          });
        } else {
          out.push({ pkg: entry.package_idx || entry.pkg, detail: entry.detail_idx || entry.detail, src: entry.list_img || entry.path || entry.src, title: entry.title || '' });
        }
      });
    } catch (e) {}
    return out;
  }
  function loadPCDcconCache() {
    var sig = pcDcconCacheSig(), now = Date.now();
    if (dcconMemCache && dcconMemCache.sig === sig && (now - dcconMemCache.at) < DCCON_CACHE_TTL) return dcconMemCache;
    try {
      var raw = sessionStorage.getItem(DCCON_CACHE_KEY);
      if (!raw) return null;
      var c = JSON.parse(raw);
      if (c && c.sig === sig && (now - c.at) < DCCON_CACHE_TTL && Array.isArray(c.tabs) && c.boxes) {
        dcconMemCache = c;
        return c;
      }
    } catch (e) {}
    return null;
  }
  function savePCDcconCache(tabs, boxes, serverRecent) {
    var c = { sig: pcDcconCacheSig(), at: Date.now(), tabs: tabs, boxes: boxes, serverRecent: serverRecent || [] };
    dcconMemCache = c;
    try { sessionStorage.setItem(DCCON_CACHE_KEY, JSON.stringify(c)); } catch (e) {}
  }
  // 디시콘을 새로 구매하면 보관해 둔 목록을 버림
  window.addEventListener('dcapp-dccon-changed', function () {
    dcconMemCache = null; dcconBoxes = {};
    try { sessionStorage.removeItem(DCCON_CACHE_KEY); } catch (e) {}
  });
  async function fetchPCRecentDccon() {
    var cached = loadPCDcconCache();
    if (cached) return mergeRecentDccon(cached.serverRecent);
    var ciMatch = document.cookie.match(/(?:^|;\s*)ci_c=([^;]+)/);
    var ci = (typeof window.get_cookie === 'function' ? window.get_cookie('ci_c') : '') || (ciMatch ? decodeURIComponent(ciMatch[1]) : '');
    var txt = await pcDcconPost('ci_t=' + encodeURIComponent(ci) + '&target=recent&page=0', 8000);
    return mergeRecentDccon(parseServerRecentText(txt));
  }
  // 대왕콘 사용권 상태 (디시 PC /dccon/lists의 bigcon: 로그인한 식별 코드에게만 내려옴)
  function dcconCsrf() {
    var m = document.cookie.match(/(?:^|;\s*)ci_c=([^;]+)/);
    return (typeof window.get_cookie === 'function' ? window.get_cookie('ci_c') : '') || (m ? decodeURIComponent(m[1]) : '');
  }
  async function dcconBig() {
    if (location.hostname === 'm.dcinside.com') {
      var uid = (document.getElementById('user_id') || {}).value || '';
      var loggedIn = !!uid || loginState() === 'in';
      if (!loggedIn) return { has: false, login: false };
      try {
        var meta = document.querySelector('meta[name="csrf-token"]');
        var headers = { 'X-Requested-With': 'XMLHttpRequest' };
        if (meta && meta.content) headers['X-CSRF-TOKEN'] = meta.content;
        var res = await fetch('/ajax/chk_bigdccon', { method: 'GET', credentials: 'same-origin', headers: headers });
        if (!res.ok) return null;
        var d = await res.json();
        if (!d || !d.result) return { has: false, login: true };
        var exp = Number(d.expire || 0);
        return {
          has: true, login: true,
          status: exp > Date.now() / 1000 ? 'enabled' : '',
          expire: exp,
          article: Number(d.article_cnt || 0),
          comment: Number(d.comment_cnt || 0)
        };
      } catch (e) { return null; }
    }
    if (location.hostname !== 'gall.dcinside.com') return null;
    var txt = await pcDcconPost('ci_t=' + encodeURIComponent(dcconCsrf()) + '&target=icon&page=0', 6000);
    var j = null;
    try { j = JSON.parse(txt); } catch (e) { return null; }
    var b = j && j.bigcon, login = (document.getElementById('is_login') || {}).value === 'Y';
    if (!b || typeof b !== 'object') return { has: false, login: login };
    return { has: true, login: login, status: String(b.status || ''), expire: Number(b.expire || 0), article: Number(b.article || 0), comment: Number(b.comment || 0) };
  }
  // 조건(글 2개·댓글 4개)을 채웠을 때 사용권 발급. 성공하면 만료 시각(초), 아니면 0
  async function dcconBigIssue() {
    try {
      if (location.hostname === 'm.dcinside.com') {
        var meta = document.querySelector('meta[name="csrf-token"]');
        var headers = { 'X-Requested-With': 'XMLHttpRequest' };
        if (meta && meta.content) headers['X-CSRF-TOKEN'] = meta.content;
        var mres = await fetch('/ajax/chk_bigdccon', { method: 'GET', credentials: 'same-origin', headers: headers });
        if (!mres.ok) return 0;
        var md = await mres.json();
        var exp = Number((md && md.expire) || 0);
        return (md && md.result && exp > Date.now() / 1000) ? exp : 0;
      }
      var res = await fetch('/dccon/set_bigcon', { method: 'POST', credentials: 'same-origin',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', 'X-Requested-With': 'XMLHttpRequest' },
        body: 'ci_t=' + encodeURIComponent(dcconCsrf()) });
      var n = Number((await res.text()).trim());
      return res.ok && n > 1 ? n : 0;
    } catch (e) { return 0; }
  }
  /// 디시콘 정보 창: 이미 가진 패키지인지 (true / false, 확인하지 못하면 null). 디시콘 창이 쓰는 목록과 캐시를 그대로 씀
  /// (캐시 이름에 로그인 상태·세션이 들어 있어 계정이 바뀌면 다시 받음). fresh = 캐시를 버리고 다시 받음
  async function dcconOwned(pkg, fresh) {
    if (loginState() === 'out') return false;
    if (fresh) { dcconMemCache = null; dcconBoxes = {}; try { sessionStorage.removeItem(DCCON_CACHE_KEY); } catch (e) {} }
    var list = loadPCDcconCache();
    if (!list) {
      list = await dcconTabs();
      if (!list) return null;
    }
    return (list.tabs || []).some(function (t) { return String(t.idx) === String(pkg); });
  }
  // ---------- 디시콘 설정 (구입 목록 전체: 사용 중 + 미사용) — 디시 PC 디시콘 창의 '설정'과 같은 요청 ----------
  async function dcconForm(path, pairs) {
    var body = new URLSearchParams();
    body.append('ci_t', dcconCsrf());
    pairs.forEach(function (p) { body.append(p[0], p[1]); });
    var res = await fetch(path, { method: 'POST', credentials: 'same-origin',
      headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', 'X-Requested-With': 'XMLHttpRequest' }, body: body.toString() });
    return res.ok ? (await res.text() || '').trim() : '';
  }
  /// 설정 HTML: #setting_use = 사용 중(체크됨, 화면 순서), #setting_notuse = 구입했지만 안 쓰는 것. PC 디시도 이 체크·순서를 그대로 저장함
  /// (실기기 진단으로 확인: 사용 칸 106개 전부 체크, 미사용 36개. 50개가 넘는 계정이 실제로 있음)
  function parseDcconSetting(html) {
    var doc = new DOMParser().parseFromString('<div>' + html + '</div>', 'text/html');
    var owned = [], seen = {};
    doc.querySelectorAll('.package_check').forEach(function (cb) {
      var idx = String(cb.value || '').trim();
      if (!/^\d+$|^[a-z]\d+$/i.test(idx) || seen[idx]) return;
      seen[idx] = 1;
      var row = cb.closest('tr') || cb.closest('li') || cb.parentNode;
      var img = row.querySelector('.storage_img img') || row.querySelector('img'), named = row.querySelector('.storage_name, .dcon_name, .dccon_name, .dccon_tit, .tit, .name');
      var src = img ? (img.getAttribute('data-src') || img.getAttribute('data-original') || img.getAttribute('src') || '') : '';
      if (src.indexOf('//') === 0) src = 'https:' + src;
      var name = (named ? named.textContent : (img && (img.getAttribute('alt') || img.getAttribute('title'))) || row.textContent) || '';
      // 미사용 칸이 사용 칸 안에 중첩돼도 구입 목록에만 남김
      var inUse = !!cb.closest('#setting_use') && !cb.closest('#setting_notuse') && cb.checked;
      owned.push({ idx: idx, name: name.replace(/\s+/g, ' ').trim().slice(0, 60), thumb: src, inUse: inUse });
    });
    var limit = doc.querySelector('[data-max_cnt]'), max = limit ? parseInt(limit.getAttribute('data-max_cnt'), 10) : 0;
    var counter = doc.querySelector('[data-use_cnt]'), count = counter ? parseInt(counter.getAttribute('data-use_cnt'), 10) : NaN;
    // 상한은 화면에 적혀 있을 때만 (0 = 모름). PC 디시도 이 값이 없으면 막지 않고 서버의 list_over에 맡김
    return { owned: owned, max: max > 0 ? max : 0, count: count, doc: doc, hasUseBox: !!doc.querySelector('#setting_use .package_check') };
  }
  /// 저장이 막혔을 때 보내 줄 구조 요약 (이름·번호·주소는 지움)
  function dcconSettingShape(parsed, used, usedComplete) {
    var doc = parsed.doc;
    function box(sel) {
      var el = doc.querySelector(sel);
      if (!el) return sel + ': 없음';
      var cbs = el.querySelectorAll('.package_check');
      var data = Array.prototype.filter.call(el.attributes, function (a) { return /^data-/.test(a.name); }).map(function (a) { return a.name + '=' + a.value; }).join(' ');
      return sel + ': ' + el.tagName + ' ' + data + ' 체크박스 ' + cbs.length + ' (checked 속성 ' + el.querySelectorAll('.package_check[checked]').length + ')';
    }
    var first = doc.querySelector('.package_check'), row = first && (first.closest('tr') || first.closest('li') || first.parentNode), sample = '';
    if (row) {
      var copy = row.cloneNode(true), walk = [copy].concat(Array.prototype.slice.call(copy.querySelectorAll('*')));
      walk.forEach(function (el) {
        ['value', 'src', 'data-src', 'data-original', 'alt', 'title', 'href', 'onclick', 'id'].forEach(function (n) { if (el.hasAttribute(n)) el.setAttribute(n, '…'); });
        Array.prototype.forEach.call(el.childNodes, function (n) { if (n.nodeType === 3 && n.textContent.trim()) n.textContent = '…'; });
      });
      sample = copy.outerHTML.replace(/\s+/g, ' ').slice(0, 900);
    }
    var nested = doc.querySelector('#setting_use #setting_notuse') ? '예' : '아니오';
    return ['디시콘 설정 진단', '사용 목록(/dccon/lists) ' + used + '개' + (usedComplete ? '' : ' (일부만)'), '구입 목록 ' + parsed.owned.length + '개, 설정 화면의 사용 개수 ' + parsed.count + ', 최대 ' + (parsed.max || '없음'),
      box('#setting_use'), box('#setting_notuse'), '미사용이 사용 칸 안에 있음: ' + nested, sample].join('\n');
  }
  async function dcconSetting() {
    try {
      var text = await dcconForm('/dccon/setting', []);
      if (!text || text === 'not_login' || text === 'fail') return null;
      var parsed = parseDcconSetting(text);
      if (!parsed.owned.length) return null;
      // 사용 중: PC 디시가 저장할 때 보내는 것과 같은 '#setting_use에 체크된 것, 화면 순서'
      var use, usedComplete = true;
      if (parsed.hasUseBox) {
        use = parsed.owned.filter(function (p) { return p.inUse; });
      } else {
        // 사용 칸이 없는 모양이면 디시콘 창 목록으로 (모든 쪽을 다 받았을 때만 캐시에 남음)
        dcconMemCache = null; dcconBoxes = {}; try { sessionStorage.removeItem(DCCON_CACHE_KEY); } catch (e) {}
        var fresh = await dcconTabs();
        if (!fresh) return null;
        var byIdx = {};
        parsed.owned.forEach(function (p) { byIdx[p.idx] = p; });
        use = (fresh.tabs || []).filter(function (t) { return t.idx !== '0'; }).map(function (t) {
          var row = byIdx[t.idx] || {};
          return { idx: t.idx, name: t.name || row.name || '', thumb: t.thumb || row.thumb || '' };
        });
        usedComplete = !!loadPCDcconCache();
      }
      if (!use.length) return null;
      var using = {};
      use.forEach(function (p) { using[p.idx] = 1; });
      var notuse = parsed.owned.filter(function (p) { return !using[p.idx]; });
      // 읽은 것이 앞뒤가 맞지 않으면 저장을 막음. 사용 개수가 상한보다 많은 것은 막지 않음 (디시에서 이미 그렇게 쓰는 계정이 있음)
      var complete = usedComplete && !(parsed.count >= 0 && parsed.count !== use.length);
      return { use: use, notuse: notuse, max: parsed.max, complete: complete, shape: dcconSettingShape(parsed, use.length, usedComplete) };
    } catch (e) { return null; }
  }
  // 편집용 토큰만 Swift로 보낸다. 세션 쿠키는 페이지 내부에서만 비교한다.
  var dcconEdit = null, dcconSaving = false;
  function dcconSession() {
    return pcDcconCacheSig() + '|' + (document.cookie.match(/(?:^|;\s*)PHPSESSID=([^;]+)/) || [])[1];
  }
  async function dcconBeginEdit() {
    var session = dcconSession(), state = await dcconSetting();
    if (!state || session !== dcconSession() || dcconSaving) return null;
    state.edit = crypto.randomUUID();
    dcconEdit = { token: state.edit, session: session };
    return state;
  }
  async function dcconSaveSetting(want, initial, token) {
    var conflict = '계정이나 목록이 바뀌었어요. 설정을 다시 열어 확인해 주세요.';
    function valid() { return dcconEdit && dcconEdit.token === token && dcconEdit.session === dcconSession(); }
    function same(a, b) { return a.length === b.length && a.every(function (id, i) { return id === b[i]; }); }
    function ids(state) { return state.use.map(function (p) { return String(p.idx); }); }
    if (dcconSaving || !valid() || !Array.isArray(initial) || !Array.isArray(want)) return conflict;
    dcconSaving = true;
    var wrote = false, expected = initial.slice();
    async function step(mode, list) {
      if (!valid()) throw new Error(conflict);
      wrote = true;
      var reply = await dcconForm('/dccon/save_setting', list.map(function (i) { return ['arr_idx[]', i]; }).concat([['list_opt', mode]]));
      if (reply === 'list_over') throw new Error('디시의 사용 개수 제한을 넘었어요.');
      if (!reply || reply === 'fail' || reply === 'not_login') throw new Error('디시콘을 저장하지 못했어요.');
      // PC 웹처럼 응답 형식에 의존하지 않고 실제 목록으로 판정한다. 다음 변경 직전에 최신 상태를 읽는다.
      await new Promise(function (resolve) { setTimeout(resolve, 150); });
      if (!valid()) throw new Error(conflict);
      var check = await dcconSetting();
      if (!valid() || !check || !check.complete) throw new Error('저장 결과를 확인하지 못했어요.');
      var got = ids(check);
      // 추가는 서버가 앞/뒤 어디에 넣어도 기존 순서와 추가된 집합을 검증. 최종 use는 순서까지 일치해야 함.
      if (mode === 'use' ? !same(got, list) :
          got.length !== expected.length + list.length || !list.every(function (id) { return got.includes(id); }) ||
          !same(got.filter(function (id) { return !list.includes(id); }), expected)) throw new Error(conflict);
      expected = got;
    }
    try {
      var now = await dcconSetting();
      if (!valid() || !now || !now.complete || !same(ids(now), initial)) return conflict;
      if (!want.length || new Set(want).size !== want.length) return '중복 없이 1개 이상 골라 주세요';
      var add = want.filter(function (id) { return !initial.includes(id); });
      if (!add.every(function (id) { return now.notuse.some(function (p) { return p.idx === id; }); })) return conflict;
      if (add.length && now.max && want.length > now.max) return now.max + '개 이하여야 해요';
      if (add.length && now.max && initial.length > now.max) return '현재 상한을 초과했어요. 해제만 먼저 저장한 뒤 설정을 다시 열어 추가해 주세요.';
      // 상한 미표시 시 순증분부터 시도한다. 거절돼도 기존 항목은 그대로 남는다.
      // 한 개뿐이면 빈 목록으로 만들 수 없으므로 먼저 하나 추가한다. 실제 상한이 1이면 기존 항목을 보존한다.
      var limit = now.max || Math.max(2, initial.length, want.length);
      while (add.length) {
        var room = limit - expected.length;
        if (room <= 0) {
          var drop = expected.filter(function (id) { return !want.includes(id); })
            .slice(0, Math.min(5, add.length - room, Math.floor(expected.length / 2)));
          if (!drop.length) throw new Error('안전하게 교체할 공간이 없어요.');
          await step('use', expected.filter(function (id) { return !drop.includes(id); }));
        } else {
          await step('notuse', add.splice(0, Math.min(room, 5)));
        }
      }
      if (!same(expected, want)) await step('use', want);
      return 'ok';
    } catch (e) {
      if (!wrote) return e.message || conflict;
      var after = await dcconSetting();
      if (!valid() || !after || !after.complete) return '저장 결과를 확인하지 못했어요. 일부만 반영됐을 수 있어요. 계정과 웹 설정을 확인해 주세요.';
      if (same(ids(after), initial)) return (e.message || '저장하지 못했어요.') + ' 기존 목록은 유지됐어요.';
      return '일부 반영 또는 다른 기기 변경이 감지됐어요. 자동 복구하지 않았어요. 설정을 다시 열고 기존 목록과 대조해 복구해 주세요.';
    } finally {
      dcconSaving = false;
      if (wrote) window.dispatchEvent(new CustomEvent('dcapp-dccon-changed'));
    }
  }
  async function dcconTabs(acc) {
    if (acc !== undefined) {
      var nextAcc = String(acc || '');
      if (nextAcc !== dcconAccountSig) {
        clearDcconCache(true);
        dcconAccountSig = nextAcc;
      }
    }
    // PC 웹(gall.dcinside.com): /dccon/lists 병렬 로딩 + 메모리/sessionStorage 5분 캐시 + 최근 사용 탭(idx: '0')
    if (location.hostname === 'gall.dcinside.com') {
      try {
        var cached = loadPCDcconCache();
        if (cached) {
          dcconBoxes = Object.assign({}, cached.boxes);
          var recent0 = mergeRecentDccon(cached.serverRecent);
          dcconBoxes['0'] = recent0;
          var cur0 = recent0.length ? '0' : ((cached.tabs[1] && cached.tabs[1].idx) || '0');
          return { tabs: cached.tabs, current: cur0, items: dcconBoxes[cur0] || [] };
        }
        var ciMatch = document.cookie.match(/(?:^|;\s*)ci_c=([^;]+)/);
        var ci = (typeof window.get_cookie === 'function' ? window.get_cookie('ci_c') : '') || (ciMatch ? decodeURIComponent(ciMatch[1]) : '');
        // page=0과 target=recent를 병렬로 요청 (각 8초 타임아웃)
        var pair = await Promise.all([
          pcDcconPost('ci_t=' + encodeURIComponent(ci) + '&target=icon&page=0', 8000),
          pcDcconPost('ci_t=' + encodeURIComponent(ci) + '&target=recent&page=0', 8000)
        ]);
        var firstBody = 'ci_t=' + encodeURIComponent(ci) + '&target=icon&page=0';
        var json = parseDcconList(firstBody, pair[0]);
        if (!json) {
          // 첫 쪽만 혼자 더 길게 한 번 더 (요청 제한 429면 조금 더 쉬었다가)
          await sleep(pcDcconStatus === 429 ? 3000 : 800);
          ci = dcconCsrf();
          firstBody = 'ci_t=' + encodeURIComponent(ci) + '&target=icon&page=0';
          json = parseDcconList(firstBody, await pcDcconPost(firstBody, 15000));
        }
        if (!json) return null;
        var list = json.list;
        var maxPage = Math.min((json && json.max_page) || 0, 20);
        // 2쪽 이후도 Promise.all로 병렬 요청 (8초 타임아웃). 한 쪽이라도 실패하면 부분 목록이므로 캐시에 저장하지 않음
        var partialPages = false;
        if (maxPage >= 1) {
          var reqs = [];
          for (var pageNo = 1; pageNo <= maxPage; pageNo++) {
            reqs.push(pcDcconPost('ci_t=' + encodeURIComponent(ci) + '&target=icon&page=' + pageNo, 8000));
          }
          var pages = await Promise.all(reqs);
          pages.forEach(function (ptxt) {
            if (!ptxt) { partialPages = true; return; }
            try { var more = JSON.parse(ptxt); if (more && Array.isArray(more.list)) list = list.concat(more.list); else partialPages = true; }
            catch (e) { partialPages = true; }
          });
        }
        var tabs = [{ idx: '0', folder: '', name: '최근', thumb: '' }], current = '';
        dcconBoxes = {};
        var normURL = function (u) {
          if (!u) return '';
          if (u.indexOf('//') === 0) return 'https:' + u;
          return u;
        };
        list.forEach(function (pkg) {
          var pid = String(pkg.package_idx || '');
          if (!pid) return;
          var details = Array.isArray(pkg.detail) ? pkg.detail : [];
          var firstImg = details.length ? normURL(details[0].list_img || '') : '';
          // 팩의 대표 이미지(따로 지정한 그림)가 있으면 그것, 없으면 첫 번째 디시콘
          var main = pkg.main_img_url || pkg.main_img || (pkg.main_img_path ? 'https://dcimg5.dcinside.com/dccon.php?no=' + pkg.main_img_path : '');
          var thumb = normURL(main) || firstImg;
          var name = (pkg.title || (details[0] && details[0].package_title) || '');
          tabs.push({ idx: pid, folder: '', name: name, thumb: thumb });
          if (!current) current = pid;
          dcconBoxes[pid] = details.map(function (it) {
            return {
              pkg: String(it.package_idx || pid),
              detail: String(it.detail_idx || ''),
              src: normURL(it.list_img || ''),
              title: String(it.title || '')
            };
          });
        });
        var serverRecent = parseServerRecentText(pair[1]);
        var recentItems = mergeRecentDccon(serverRecent);
        dcconBoxes['0'] = recentItems;
        if (!partialPages) savePCDcconCache(tabs, dcconBoxes, serverRecent);   // 부분 목록은 저장하지 않아 다음에 다시 받음
        if (recentItems.length) current = '0';
        return { tabs: tabs, current: current || '0', items: dcconBoxes[current || '0'] || [] };
      } catch (e) { dcconFail('target=icon&page=0', pcDcconStatus, '처리 중 오류 ' + e.name + ': ' + e.message); return null; }
    }
    var html = typeof window.getDccon === 'function'
      ? await new Promise(function (res) { window.getDccon({}).done(function (h) { res(h || ''); }).fail(function () { res(''); }); })
      : await dcconAjax('/dccon/getDccon', {});
    if (!html) return null;
    var d = new DOMParser().parseFromString('<div>' + html + '</div>', 'text/html');
    var tabs = [], current = '';
    d.querySelectorAll('#swiper-dccon-tab li a[onclick*="getDccon_tab"]').forEach(function (a) {
      var m = (a.getAttribute('onclick') || '').match(/getDccon_tab\(this,\s*'([^']*)'(?:,\s*'([^']*)')?/);
      if (!m) return;
      var im = a.querySelector('img');
      var thumb = im ? (im.getAttribute('data-original') || im.getAttribute('src') || '') : '';
      tabs.push({ idx: m[1], folder: m[2] || '', name: im ? (im.getAttribute('alt') || '') : '', thumb: thumb });
      if (a.closest('li').classList.contains('on')) current = m[1];
    });
    dcconBoxes = {};
    d.querySelectorAll('[id^="d_box_"]').forEach(function (box) { dcconBoxes[box.id.replace('d_box_', '')] = parseDcconItems(box); });
    return { tabs: tabs, current: current, items: dcconBoxes[current] || [] };
  }
  async function dcconItems(idx, folder) {
    if (location.hostname === 'gall.dcinside.com' && String(idx) === '0') {
      dcconBoxes['0'] = await fetchPCRecentDccon();
      return dcconBoxes['0'];
    }
    if (dcconBoxes[idx]) return dcconBoxes[idx];
    var data = { idx: idx };
    if (folder) data.folderName = folder;
    var html = await dcconAjax('/dccon/getDccon_tab', data);
    if (!html) return [];
    var d = new DOMParser().parseFromString('<div>' + html + '</div>', 'text/html');
    dcconBoxes[idx] = parseDcconItems(d);
    return dcconBoxes[idx];
  }
  // 디시콘 패키지 찾기: 디시 '디시콘 정보' 창이 쓰는 getDcconDetail(mode=u)에 디시콘 번호(dccon.php?no=)를 보내면 그 디시콘의 패키지 창이 옴
  // → 패키지 번호(data-package-idx)·이름·패키지 안 디시콘 번호 전부를 읽음. 글·댓글의 어떤 디시콘이든 됨 (2026-11-25 확인). 못 찾으면 null
  function dcconNoOf(src) {
    var q = /[?&]no=([^&#"'\s]+)/.exec(src || '');
    return q ? q[1] : '';
  }
  async function dcconPackageFor(key) {
    var k = String(key || '');
    if (!/^[0-9a-zA-Z]{20,}$/.test(k)) return null;
    var html = '';
    try {
      var res = await fetch('/dccon/getDcconDetail', {
        method: 'POST',
        credentials: 'same-origin',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', 'X-Requested-With': 'XMLHttpRequest' },
        body: 'dcconInfo=' + encodeURIComponent(k) + '&mode=u'
      });
      if (res.ok) html = await res.text();
    } catch (e) { return null; }
    var page = new DOMParser().parseFromString(html || '', 'text/html');
    var pop = page.querySelector('[data-package-idx]');
    var pkg = pop ? String(pop.getAttribute('data-package-idx') || '') : '';
    var keys = [];
    page.querySelectorAll('.dccon-img-lst img, .dccon-img-lst video, .dccon-img-lst source').forEach(function (m) {
      ['data-src', 'src', 'ori-data', 'data-gif', 'poster'].forEach(function (attr) {
        var no = dcconNoOf(m.getAttribute(attr));
        if (no && keys.indexOf(no) < 0) keys.push(no);
      });
    });
    if (!/^\d+$/.test(pkg) || !keys.length) return null;
    if (keys.indexOf(k) < 0) keys.push(k);   // 누른 디시콘의 번호도 함께
    var name = page.querySelector('.top-tit .name') || page.querySelector('.dccon-caption-box .name');
    return { pkg: pkg, name: name ? (name.textContent || '').trim() : '', keys: keys };
  }
  // 고른 디시콘을 디시 방식 그대로 편집기에 넣어 칸(HTML)을 만들고 가져옴 (더블콘·대왕콘 지원)
  async function mobileDcconCheck(pkg, detail, job) {
    // chk_dccon_insert와 같은 jQuery/CSRF 설정. 동기 검사 실패 뒤 재전송하지 않고 한 번만 요청한다.
    var gid = String(window.jQuery('#id').val() || window.jQuery('#gall_id').val() || location.pathname.split('/')[2] || '').replace(/mi\$|pr\$/, '');
    if (!gid) return { error: 'mobile-form' };
    var meta = document.querySelector('meta[name="csrf-token"]');
    return dcconRequest(job, 'mobile', function (resolve, fail) {
      job.xhr = window.jQuery.ajax({
        type: 'POST', url: '/dccon/dccon_chk', dataType: 'json', timeout: 10000, xhrFields: { timeout: 10000 }, cache: false,
        headers: meta && meta.content ? { 'X-CSRF-TOKEN': meta.content } : {},
        data: { detail_idx: detail, package_idx: pkg, gall_id: gid, mode: 'write' },
        success: function (j) {
          if (!j || typeof j.result === 'undefined') return resolve({ error: 'mobile-response' });
          if (j.result !== 'ok') return resolve({ error: 'denied', msg: String(j.cause || j.msg || j.message || '').slice(0, 160) });
          if (!j.img_src || (j.detail_idx && String(j.detail_idx) !== String(detail))) return resolve({ error: 'mobile-response' });
          resolve({ result: 'ok', img_src: j.img_src, alt: j.alt || '', img_tag: j.img_tag, detail_idx: String(detail) });
        },
        error: fail
      });
    });
  }
  async function dcconMake(pkg, detail, opt) {
    if (dcconJob) return { error: 'busy' };
    var big = !!(opt && opt.big), items = [{ pkg: pkg, detail: detail }];
    if (opt && opt.first) items.unshift(opt.first);
    if (items.some(function (it) { return !/^[1-9]\d*$/.test(it.pkg) || !/^[1-9]\d*$/.test(it.detail); })) return { error: 'invalid-id' };
    var job = dcconJob = { id: opt && opt.requestId, stage: 'form' };
    try {
      if (isPCWrite()) return await pcDcconMake(items, big, job);
      var $ = window.jQuery, editor = $ && $('#textbox'), box = document.querySelector('.note-editable');
      if (location.hostname !== 'm.dcinside.com' || !isWritePage() || !editor || !editor.length || !box) return { error: 'mobile-form' };
      if (!editor.summernote) return { error: 'mobile-editor' };
      var checked = [];
      for (var i = 0; i < items.length; i++) {
        job.stage = 'mobile-xhr-' + (i + 1);
        var chk = await mobileDcconCheck(items[i].pkg, items[i].detail, job);
        if (dcconJob !== job) return { error: 'cancelled' };
        if (chk.error) return chk;
        checked.push(chk);
      }
      job.stage = 'mobile-editor';
      var mode = window.dcconMode;
      try {
        window.dcconMode = 'writeContent';
        prepareDcconEditor(editor, box);
        editor.summernote('insertDccon', checked, checked.length, big ? 'bigdccon' : '');
        $(box).find('.written_dccon:not(.txtdccon)').addClass('dccon-img');
        if (typeof window.setDoubleDccon === 'function') window.setDoubleDccon();
        return dcconBlocks(box, items, big);
      } finally {
        window.dcconMode = mode;
        box.blur();
        editor.summernote('code', '<p><br></p>');
      }
    } catch (e) {
      return { error: (isPCWrite() ? 'pc-js-' : 'mobile-js-') + e.name };
    } finally { if (dcconJob === job) dcconJob = null; }
  }

  function collectWebInserts() {
    var ed = editorEl();
    if (!ed) return [];
    var out = editorBlocks(ed).filter(function (b) { return b.t === 'raw' || (b.text || '').trim(); });
    clearEditor();
    return out;
  }
  function escHTML(t) { return String(t).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
  var nativeWait = null;
  // 앱에서 쓴 내용을 디시 양식에 채우고 등록 (사진은 업로드 칸에 넣어 디시가 올리게 한 뒤 글 앞쪽에)
  // 디시가 유튜브 검색 결과를 고를 때 쓰는 것과 같은 방식(summernote insertYt)으로 영상 칸을 만들고 그 HTML을 돌려줌.
  // 편집기는 호출하기 전 상태로 되돌리지 않음 (호출하는 쪽이 본문 HTML을 새로 넣음). 실패하면 ''
  function captureYtBlock(id) {
    var $ = window.jQuery, ed = $ && $('#textbox');
    if (!ed || !ed.length || !ed.summernote || !/^[A-Za-z0-9_-]{11}$/.test(id)) return '';
    try {
      ed.summernote('code', '');
      ed.summernote('focus');
      ed.summernote('editor.saveRange');
      ed.summernote('insertYt', id);
      var out = String(ed.summernote('code') || '');
      return out.indexOf(id) >= 0 ? out : '';
    } catch (e) { return ''; }
  }
  async function nativeSubmit(p) {
    if (!isWritePage()) return 'notwrite';
    if (isPCWrite()) return pcNativeSubmit(p);
    var $ = window.jQuery;
    var name = document.getElementById('name'), pw = document.getElementById('password');
    // 앱이 정한 값은 '직접 입력한 칸'으로 표시 → 유동 닉네임 자동 채우기가 옛 값으로 덮어쓰지 않게
    if (name && p.nick != null && !applyMobileNick(name, p, true) && !name.disabled && !name.readOnly) { setField(name, p.nick); name.setAttribute('data-dcapp-user', '1'); }
    if (pw && p.pw != null) { setField(pw, p.pw); pw.setAttribute('data-dcapp-user', '1'); }
    var cap = document.getElementById('dcblock');
    if (cap && p.captcha != null) setField(cap, p.captcha);
    // 사진 크기: 디시 '이미지 크기 일괄 설정'과 같은 칸 (기본 850px로 줄어드는 것 방지)
    if (p.imgSize) {
      try { localStorage.setItem('imgSizeSetting', p.imgSize); } catch (e) {}
      var isz = document.getElementById('imgSize');
      if (isz) isz.value = p.imgSize;
    }
    var ht = document.getElementById('headtext');
    if (ht && p.head != null && p.head !== '') {
      if (typeof window.head_select === 'function') window.head_select(p.head); else ht.value = p.head;
      document.querySelectorAll('#swiper-headtxt li[data-no]').forEach(function (li) { li.classList.toggle('on', String(li.getAttribute('data-no')) === String(p.head)); });
    }
    var subj = document.getElementById('subject');
    if (!subj) return 'nofield';
    setField(subj, p.title || '');
    var ed = $ && $('#textbox');
    var useSN = !!(ed && ed.length && ed.summernote);
    // 디시는 summernote 편집기를 써서 #textbox는 숨겨지고 실제 내용은 .note-editable에 있음
    var box = document.querySelector('.note-editable') || document.getElementById('textbox');
    if (useSN) ed.summernote('code', ''); else if (box) box.innerHTML = '';
    var blocks = p.blocks || [];
    applyMovieMarkers(blocks);
    var imgs = blocks.filter(function (b) { return b.t === 'image'; });
    // 사진: 한꺼번에 업로드 칸에 넣어 디시가 올리게 함 (디시가 편집기에 넣은 사진 칸을 나중에 순서대로 다시 배치)
    if (imgs.length) {
      var input = null;
      for (var t = 0; t < 15 && !input; t++) { input = document.getElementById('upload') || findFileInput(); if (!input) await sleep(300); }
      if (!input) return 'noinput';
      var before = box ? box.querySelectorAll('img').length : 0;
      try {
        var dt = new DataTransfer();
        imgs.forEach(function (im, i) {
          var bin = atob(im.b64), bytes = new Uint8Array(bin.length);
          for (var k = 0; k < bin.length; k++) bytes[k] = bin.charCodeAt(k);
          dt.items.add(new File([bytes], (Math.floor(Math.random() * 10000000000) + 1) + '.' + (im.ext || 'jpg'), { type: im.mime || 'image/jpeg' }));
        });
        input.files = dt.files;
        input.dispatchEvent(new Event('change', { bubbles: true }));
      } catch (e) { return 'imgerror:' + e.message; }
      // 디시가 다 올리고 본문에 넣을 때까지 기다림 (최대 60초 — 차단 팝업이나 페이지 이탈이 생기면 즉시 중단)
      var okImgs = false, imgBlockMsg = '';
      for (var w = 0; w < 240; w++) {
        await sleep(250);
        if (!isWritePage()) return 'notwrite';
        var popMsg = submitPopupText();
        if (popMsg) { imgBlockMsg = popMsg; break; }
        if (box && box.querySelectorAll('img').length >= before + imgs.length) { okImgs = true; break; }
      }
      if (imgBlockMsg) return 'blocked:' + imgBlockMsg;
      if (!okImgs) return 'imgtimeout';
      // 디시의 업로드 로딩 표시가 사라지고 사진 수가 더 변하지 않을 때까지 잠깐 더 기다림 (올라가는 도중에 본문을 덮어쓰지 않게)
      var lastCnt = -1, stable = 0;
      for (var w2 = 0; w2 < 40 && stable < 3; w2++) {
        await sleep(250);
        var lb = document.querySelector('.loading-box');
        var busy = !!(lb && lb.getBoundingClientRect().height > 0 && getComputedStyle(lb).display !== 'none');
        var cnt = box ? box.querySelectorAll('img').length : 0;
        if (!busy && cnt === lastCnt) stable++; else stable = 0;
        lastCnt = cnt;
      }
    }
    // 디시가 만든 사진 칸(업로드 순서대로)
    var imgHTML = [];
    if (box) box.querySelectorAll('img').forEach(function (im) {
      var blk = im.closest('div.block') || im;
      if (box.contains(blk) && imgHTML.indexOf(blk.outerHTML) < 0) imgHTML.push(blk.outerHTML);
    });
    // 본문의 유튜브 영상 칸: 디시 방식으로 만들어 둠 (실패한 것은 아래에서 디시 영상 목록으로 붙임)
    var ytHTML = {}, ytFallback = [];
    blocks.forEach(function (b) {
      if (b.t !== 'youtube' || Object.prototype.hasOwnProperty.call(ytHTML, b.id)) return;
      ytHTML[b.id] = captureYtBlock(String(b.id));
      if (!ytHTML[b.id]) ytFallback.push(String(b.id));
    });
    // 앱에서 정한 순서대로 다시 짜기: 글자 칸은 줄마다 문단, 사진 칸은 디시가 만든 칸 그대로
    var html = '', k = 0;
    blocks.forEach(function (b) {
      if (b.t === 'raw') {
        html += b.html;                                   // 수정: 원래 있던 사진·디시콘 등은 그대로
      } else if (b.t === 'youtube') {
        html += ytHTML[b.id] || '';                       // 유튜브 영상 칸 (순서 그대로)
      } else if (b.t === 'image') {
        if (k < imgHTML.length) html += imgHTML[k++] + '<p><br></p>';
      } else {
        html += b.html ? b.html : String(b.text || '').split('\n').map(function (l) { return l.length ? '<p>' + escHTML(l) + '</p>' : '<p><br></p>'; }).join('');
      }
    });
    while (k < imgHTML.length) html += imgHTML[k++] + '<p><br></p>';   // 혹시 남은 사진
    if (useSN) { ed.summernote('code', html); try { ed.val(html); } catch (e) {} }
    else if (box) box.innerHTML = html;
    if (box) box.dispatchEvent(new Event('input', { bubbles: true }));
    // 사진이 빠진 채 등록되지 않게: 올린 사진 수만큼 본문에 들어갔는지 확인
    if (imgs.length) {
      var inBody = box ? Array.prototype.filter.call(box.querySelectorAll('img'), function (im) { return /viewimage/.test(im.getAttribute('src') || ''); }).length : 0;
      var rawImgs = blocks.filter(function (b) { return b.t === 'raw' && /viewimage/.test(b.html || ''); }).length;
      if (inBody < imgs.length + rawImgs) return 'imgmissing:' + inBody + '/' + (imgs.length + rawImgs);
    }
    // 본문의 유튜브 링크 → 영상으로 첨부 (디시 '유튜브 추가'와 같은 함수. 같은 영상이 이미 붙어 있으면 건너뜀)
    ytFallback.forEach(function (id) {
      if (!/^[A-Za-z0-9_-]{11}$/.test(String(id))) return;
      if (($('#yData').val() || '').indexOf('|' + id) >= 0) return;
      if (typeof window.insertChagneThum === 'function') { try { window.insertChagneThum('yt', id); } catch (e) {} }
    });
    // 유튜브 영상만 첨부하는 글: 링크 글자를 뗐으니 본문이 비어 디시가 '내용을 입력해 주세요'라며 막음 → 안 보이는 글자 한 칸을 넣어 채움
    if ((Array.isArray(p.youtube) ? p.youtube.length : 0) > 0) {
      var bodyText = String(box ? (box.textContent || '') : '').replace(/[\u200B\u00A0\s]/g, '');
      var hasMedia = !!(box && box.querySelector('img, video, iframe, embed, object'));
      if (!bodyText && !hasMedia) {
        var filler = '<p>&nbsp;</p>';
        if (useSN) { ed.summernote('code', filler); try { ed.val(filler); } catch (e) {} } else if (box) box.innerHTML = filler;
        if (box) box.dispatchEvent(new Event('input', { bubbles: true }));
      }
    }
    // Cloudflare 체크박스가 떠 있으면 → 앱이 디시 화면을 보여주고, 체크되면 여기서 이어서 등록
    if (tsNeedsCheck()) {
      requestTsSolve();
      clearInterval(nativeWait);
      try { dcTs.host.scrollIntoView({ block: 'center' }); } catch (e) {}
      nativeWait = setInterval(function () {
        if (tsNeedsCheck()) return;
        clearInterval(nativeWait); nativeWait = null;
        post('nativewrite', { state: 'resumed' });
        if (typeof window.write_submit === 'function') window.write_submit(); else submitWrite();
      }, 200);
      return 'needcheck';
    }
    if (typeof window.write_submit === 'function') window.write_submit(); else submitWrite();
    clearDCTmpSave();
    return 'submitted';
  }

  function submitPopupText() {
    // #ip_not_popup은 CSS로 display:none!important라 인라인 display로 먼저 확인
    var ipPop = document.getElementById('ip_not_popup');
    if (ipPop && ipPop.style.display && ipPop.style.display !== 'none') {
      var ipt = Array.prototype.map.call(ipPop.querySelectorAll('.txt'), function (e) { return (e.innerText || e.textContent || '').trim(); })
        .filter(Boolean).join(' ').replace(/IP 오류 신고/g, '').replace(/\s+/g, ' ').trim();
      if (ipt) return ipt.slice(0, 240);
    }
    var carrier = carrierBlockBox(), carrierMsg = carrier && ipBlockPopupMsg(carrier);
    if (carrierMsg) return carrierMsg.slice(0, 240);
    var pcm = document.documentElement.classList.contains('dcapp-pcm') || document.documentElement.classList.contains('dcapp-pcm-live');
    var sels = ['.pop_content.error_report .box.t .txtbox', '.pop_content.error_report', '.ip-report-layer', '.layer-center-popup', '.pop-wrap', '.pop_wrap', '#alert_pop', '.alert_box', '.block-pop', '#block_pop'];
    var blockRe = /\[통신사\s*IP\s*제한\]|통신사\s*(?:IP|아이피)|VPN\s*IP|IP\s*오류\s*신고|(?:\bIP\b|아이피)\s*(?:차단|제한|금지|불가)|차단|제한|이용\s*정지|권한이\s*없|금칙어|도배|보안|올바른\s*방법|실패|오류|로그인|업로드|용량|형식|확장자|허용되지/i;
    for (var i = 0; i < sels.length; i++) {
      var els = document.querySelectorAll(sels[i]);
      for (var j = 0; j < els.length; j++) {
        var el = els[j];
        if (!el || (el.closest && el.closest('#dcapp-style, [id^="dcapp-"], [id*="alarm"], [class*="alarm"], [id*="noti"], [class*="noti"]'))) continue;
        var cs = getComputedStyle(el);
        var r = el.getBoundingClientRect();
        if (cs.display !== 'none' && (pcm || cs.visibility !== 'hidden') && r.width > 40 && r.height > 20) {
          var t = (el.innerText || el.textContent || '').replace(/IP 오류 신고/g, '').replace(/\s+/g, ' ').trim();
          if (!t) continue;
          // 디시 자체 임시저장 이어쓰기 팝업·실시간 댓글/답글 알림 팝업은 차단 안내가 아니므로 제외
          if (t.indexOf('작성 중이던 글이 있습니다') >= 0 || t.indexOf('이어서 작성하시겠습니까') >= 0) continue;
          if (/^\[(?:댓글|답글|대댓글|내\s*글|알림|추천|쪽지)\]/.test(t)) continue;
          if (!blockRe.test(t) && i >= 3 && !(isPCWrite() && pcInputRejection.test(t))) continue;
          return t.slice(0, 240);
        }
      }
    }
    return '';
  }

  // ---------- 글 내용 찾기 (페이지에서 찾기) ----------
  var findState = { marks: [], cur: -1 };
  function findClear() {
    findState.marks.forEach(function (m) {
      var p = m.parentNode;
      if (!p) return;
      p.replaceChild(document.createTextNode(m.textContent), m);
      p.normalize();
    });
    findState.marks = []; findState.cur = -1;
    return true;
  }
  function findVisible(n) {
    var el = n.parentElement;
    if (!el || el.closest('script,style,noscript,template,textarea,input,select,mark.dcapp-find,.dcapp-hide,#dcapp-style,#dcapp-headbar,#dcapp-pager')) return false;
    if (el.getClientRects().length === 0) return false;
    var cs = getComputedStyle(el);
    return cs.visibility !== 'hidden' && cs.display !== 'none';
  }
  /// 검색어(대소문자 무시)를 본문·댓글에서 찾아 <mark class="dcapp-find">로 감쌈. 첫 결과를 고르고 {count, index}를 돌려줌
  function findInPage(query) {
    findClear();
    var q = String(query || '');
    if (!q.trim()) return { count: 0, index: 0 };
    var lq = q.toLowerCase();
    var roots = Array.prototype.slice.call(document.querySelectorAll('.gallview-tit-box, .thum-txt, #comment_box, .gallview_head, .write_div, .comment_wrap'));
    if (!roots.length) roots = [document.body];
    var nodes = [];
    roots.forEach(function (r) {
      var w = document.createTreeWalker(r, NodeFilter.SHOW_TEXT, null);
      var n;
      while ((n = w.nextNode())) {
        if (n.nodeValue && n.nodeValue.toLowerCase().indexOf(lq) >= 0 && findVisible(n)) nodes.push(n);
      }
    });
    var total = 0, MAX = 1000;
    nodes.forEach(function (n) {
      if (total >= MAX) return;
      var text = n.nodeValue, low = text.toLowerCase(), from = 0, idxs = [], i;
      while ((i = low.indexOf(lq, from)) >= 0 && total + idxs.length < MAX) { idxs.push(i); from = i + lq.length; }
      var node = n, base = 0;
      idxs.forEach(function (pos) {
        var mid = node.splitText(pos - base);
        var rest = mid.splitText(lq.length);
        var mk = document.createElement('mark');
        mk.className = 'dcapp-find';
        mid.parentNode.replaceChild(mk, mid);
        mk.appendChild(mid);
        findState.marks.push(mk);
        node = rest; base = pos + lq.length;
      });
      total += idxs.length;
    });
    findState.cur = -1;
    if (findState.marks.length) return findStep(1);
    return { count: 0, index: 0 };
  }
  /// 다음(+1)·이전(-1) 결과로 이동해 화면 가운데로 스크롤
  function findStep(delta) {
    var n = findState.marks.length;
    if (!n) return { count: 0, index: 0 };
    if (findState.cur >= 0 && findState.marks[findState.cur]) findState.marks[findState.cur].classList.remove('dcapp-find-cur');
    findState.cur = findState.cur < 0 ? (delta < 0 ? n - 1 : 0) : (findState.cur + delta + n) % n;
    var m = findState.marks[findState.cur];
    m.classList.add('dcapp-find-cur');
    try { m.scrollIntoView({ block: 'center', behavior: 'smooth' }); } catch (e) { m.scrollIntoView(); }
    return { count: n, index: findState.cur + 1 };
  }

  // ---------- 구조 진단 ----------
  function diagnose() {
    var out = ['script: v584-manager-images','URL: ' + location.href, 'UA: ' + navigator.userAgent];
    if (dcconErrors.length) out.push('디시콘 목록 실패:\n  ' + dcconErrors.join('\n  '));
    out.push(tsDiag());
    out.push('댓글 등록: ' + (bgCommentOn() ? '앱이 보냄' : '페이지가 보냄') + ' · 보내는 중 ' + Object.keys(cmtJobs).length + '건');
    out.push(tsHostDiag());
    var up = pcLogRead().filter(function (l) { return l.indexOf('사진 업로드') >= 0 || l.indexOf('댓글 등록') >= 0; });
    if (up.length) out.push(up.slice(-5).join('\n'));
    // 화면 폭·안전 영역·본문 컨테이너 폭 (아이패드 가로 양옆 여백 확인용)
    try {
      var probe = document.createElement('div');
      probe.style.cssText = 'position:fixed;left:0;top:0;visibility:hidden;padding:env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) env(safe-area-inset-left)';
      document.body.appendChild(probe);
      var pcs = getComputedStyle(probe);
      var safe = pcs.paddingTop + ' ' + pcs.paddingRight + ' ' + pcs.paddingBottom + ' ' + pcs.paddingLeft;
      document.body.removeChild(probe);
      var vv = window.visualViewport;
      var vp = document.querySelector('meta[name="viewport"]');
      out.push('screen: inner=' + innerWidth + 'x' + innerHeight + ' client=' + document.documentElement.clientWidth + ' screen=' + screen.width + 'x' + screen.height +
        ' vv=' + (vv ? Math.round(vv.width) + 'x' + Math.round(vv.height) + ' scale=' + vv.scale : '-') + ' dpr=' + devicePixelRatio);
      out.push('viewport meta: ' + (vp ? vp.content : '(없음)') + ' | safe-area(t r b l): ' + safe);
      ['html', 'body', '.container', '.gall-detail-lst', '.sec-wrap', '.main-wrapping'].forEach(function (sel) {
        var el = document.querySelector(sel);
        if (!el) return;
        var r = el.getBoundingClientRect(), cs = getComputedStyle(el);
        out.push('box ' + sel + ': left=' + Math.round(r.left) + ' width=' + Math.round(r.width) + ' margin=' + cs.marginLeft + '/' + cs.marginRight +
          ' padding=' + cs.paddingLeft + '/' + cs.paddingRight + ' bg=' + cs.backgroundColor + ' maxW=' + cs.maxWidth);
      });
    } catch (e) { out.push('layout diag error: ' + e.message); }
    // 뒤로가기 흰 공백 진단: 헤드바 위치·스크롤, 헤드바 바로 앞 형제 요소의 태그·클래스·높이
    try {
      var hb = document.getElementById('dcapp-headbar');
      if (!hb) out.push('headbar: (없음)');
      else {
        var hr = hb.getBoundingClientRect();
        var hps = hb.previousElementSibling;
        var hpr = hps ? hps.getBoundingClientRect() : null;
        out.push('headbar: top=' + Math.round(hr.top) + ' scrollY=' + Math.round(window.scrollY) +
          ' prev=' + (hps ? hps.tagName + '.' + clsOf(hps) + ' top=' + Math.round(hpr.top) + ' bottom=' + Math.round(hpr.bottom) + ' h=' + Math.round(hpr.height) : '(없음)'));
      }
    } catch (e) { out.push('headbar diag error: ' + e.message); }
    var units = findUnits();
    var counts = {};
    units.forEach(function (u) { counts[u.kind] = (counts[u.kind] || 0) + 1; });
    out.push('units: ' + JSON.stringify(counts));
    units.slice(0, 4).forEach(function (u) { out.push('identity[' + u.kind + ']: ' + JSON.stringify(identity(u))); });
    var dory = doryItems();
    out.push('댓글돌이(아이콘 기준): ' + dory.length + '개');
    // 아이콘 이름 확인용: 닉네임이 '댓글돌이'인 칸의 HTML (숨기지는 않음)
    var named = Array.prototype.filter.call(document.querySelectorAll('.nick, [class*="nick"], button, strong, b, span'), function (n) {
      return /^댓글\s*돌이$/.test(txt(n));
    }).map(function (n) { return n.closest('li') || n.parentElement; })[0];
    if (named) out.push('닉네임 댓글돌이 칸: ' + named.outerHTML.replace(/\s+/g, ' ').slice(0, 500));
    function snap(label, el, max) {
      out.push('--- ' + label + ' ---');
      out.push(el ? el.outerHTML.replace(/\s+/g, ' ').slice(0, max || 2000) : '(없음)');
    }
    if (isHomePage()) {
      var rt = rankTab();
      out.push('--- 홈 순위 --- tab=' + (rt ? rt.tagName + '.' + clsOf(rt) : '(못 찾음)') + ' open=' + rankIsOpen() +
               ' opened=' + homeOpened + ' tries=' + homeTries + ' rankopen_tap=' + (typeof window.rankopen_tap));
      var cl = rankToggles().filter(function (a) { return /닫기/.test(txt(a)); })[0];
      var pn = rt && cl ? commonAncestor(rt, cl) : null;
      out.push('panel: ' + (pn ? pn.tagName + '.' + clsOf(pn) + ' #' + (pn.id || '') : '(없음)'));
      out.push('toggles: ' + rankToggles().map(function (a) { return txt(a) + (isShown(a) ? '(보임)' : '(숨김)'); }).join(', '));
    }
    snap('list li', document.querySelector('ul.gall-detail-lst > li'));
    var cm = units.filter(function (u) { return u.kind === 'comment'; })[0];
    snap('comment li', cm && cm.el);
    var cul = document.querySelector('[class*="comment"]');
    snap('first [class*=comment]', cul, 1500);
    snap('article head', articleHead());
    var dc = Array.prototype.filter.call(document.querySelectorAll('img, video'), dcconKey)[0];
    snap('dccon', dc, 600);
    var fixed = [];
    document.querySelectorAll('body *').forEach(function (el) {
      if (fixed.length >= 20) return;
      var p = getComputedStyle(el).position;
      if (p === 'fixed' || p === 'sticky') fixed.push(el.tagName + '.' + clsOf(el) + ' #' + (el.id || '') + ' [' + p + '] ' + txt(el).slice(0, 60));
    });
    out.push('--- fixed/sticky ---');
    out = out.concat(fixed);
    var rb = commentRefreshButton();
    out.push('--- comment refresh --- ' + (rb ? rb.tagName + '.' + clsOf(rb) + ' onclick=' + (rb.getAttribute('onclick') || '') : '(못 찾음)'));
    out.push('--- 알림 원본 (마지막으로 받은 것) ---');
    var alarmRaw = window.__dcappAlarmRaw;
    if (!alarmRaw) { try { alarmRaw = sessionStorage.getItem('dcappAlarmRaw'); } catch (e) {} }
    out.push(alarmRaw || '(아직 없음 — 알림을 하나 받은 뒤 다시 진단해주세요)');
    out.push('--- 디시로 나간 요청 최근 20건 (시각 방식 상태 주소) ---');
    var all = window.__dcappNetAll || [];
    if (!all.length) out.push('(아직 없음)');
    all.slice(-20).forEach(function (n) { out.push('[' + n.t + '] ' + n.kind + ' ' + n.method + ' ' + n.status + ' ' + n.url); });
    out.push('--- 알림·댓글 등록 요청 (최근) ---');
    var net = window.__dcappNet || [];
    if (!net.length) out.push('(아직 없음 — 로그인 상태에서 알림 종을 누르거나 잠시 기다린 뒤 다시 진단해주세요)');
    net.slice(-15).forEach(function (n) {
      out.push('[' + n.t + '] ' + n.kind + ' ' + n.method + ' ' + n.status + ' ' + n.url);
      if (n.body) out.push('    → ' + n.body);
    });
    // 글 아래 수정·삭제 버튼: 위치, 그 자리 맨 위에 있는 요소, 감싼 칸들의 구조 (세로 줄 터치 차단막·덧씌운 칸에 가려졌는지 확인용)
    try {
      var sai = document.getElementById('dcapp-sideprobe');
      var saiCS = sai ? getComputedStyle(sai) : null;
      var saiR = saiCS ? (parseFloat(saiCS.paddingRight) || 0) : 0;
      out.push('--- 글 아래 버튼 ---  html클래스=' + document.documentElement.className.split(/\s+/).filter(function (c) { return /^dcapp-duo/.test(c); }).join(',') +
               ' 안전영역(좌,우)=' + (saiCS ? saiCS.paddingLeft + ',' + saiCS.paddingRight : '?') + ' 화면폭=' + innerWidth);
      var barea = document.querySelector('.gall-thum-btm') || document.body;
      Array.prototype.forEach.call(barea.querySelectorAll('button, a'), function (b) {
        if (!/^(수정|삭제|목록보기|글쓰기)$/.test(txt(b))) return;
        var r = b.getBoundingClientRect();
        var top = r.width ? document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2) : null;
        out.push('  [' + txt(b) + '] ' + b.tagName + '.' + clsOf(b).slice(0, 30) + ' 좌=' + Math.round(r.left) + ' 우=' + Math.round(r.right) + ' 폭=' + Math.round(r.width) +
                 ' 맨위요소=' + (top ? (top.tagName + (top.id ? '#' + top.id : '') + '.' + String(top.className).slice(0, 30)) : '(안 보임)') +
                 (top && (top === b || b.contains(top)) ? ' (버튼 자신)' : (top ? ' (다른 요소가 덮고 있음)' : '')) +
                 (r.width && r.right > innerWidth - saiR + 1 ? ' ★세로 줄 안에 걸쳐 있음' : ''));
        var e = b.parentElement, depth = 0;
        while (e && e !== barea && depth < 5 && r.width) {
          var cs = getComputedStyle(e), er = e.getBoundingClientRect();
          out.push('      ↑ ' + e.tagName + (e.id ? '#' + e.id : '') + '.' + clsOf(e).slice(0, 30) + ' 폭=' + Math.round(er.width) + ' 높이=' + Math.round(er.height) +
                   ' disp=' + cs.display + ' pos=' + cs.position + ' 오른쪽테두리=' + cs.borderRightWidth + ' 오른쪽안쪽여백=' + cs.paddingRight);
          e = e.parentElement; depth++;
        }
      });
    } catch (e0) {}
    var bp = document.getElementById('board_pw');      // 글 수정·삭제 비밀번호 확인 페이지
    if (bp) out.push('board_pw: 글자수=' + (bp.value || '').length + ' 직접입력표시=' + (bp.getAttribute('data-dcapp-user') || '0') +
                     ' readonly=' + !!bp.readOnly + ' disabled=' + !!bp.disabled + ' 채우기시도=' + (bp.getAttribute('data-dcapp-anon-tries') || '0'));
    if (isLoginPage() || pwNagButton()) {
      out.push('--- 로그인/비번 페이지 --- ' + txt(document.body).slice(0, 300));
      out.push('buttons: ' + Array.prototype.filter.call(document.querySelectorAll('button, a, input[type="button"], input[type="submit"], [role="button"]'), visible)
        .map(function (b) { return (txt(b) || b.value || '').slice(0, 20) + '(' + b.tagName + '.' + clsOf(b) + ')'; }).slice(0, 30).join(' , '));
      out.push('skip 후보: ' + pwSkipButtons().map(function (b) { return txt(b) || b.value; }).join(' / ') +
               ' → 누를 것: ' + (pwNagButton() ? txt(pwNagButton()) : '(없음)'));
    }
    out.push('--- 알림 관련 링크/요소 ---');
    Array.prototype.slice.call(document.querySelectorAll('a[href*="alarm"], a[href*="noti"], [class*="alarm"], [class*="bell"], [onclick*="alarm"], [onclick*="noti"]'), 0, 12).forEach(function (el) {
      out.push(el.tagName + '.' + clsOf(el) + ' #' + (el.id || '') + ' href=' + (el.getAttribute('href') || '') +
               ' onclick=' + (el.getAttribute('onclick') || '').slice(0, 80) + ' : ' + txt(el).slice(0, 40));
    });
    out.push('--- 고정 줄 (공지/개념) ---');
    pinnedRows().slice(0, 4).forEach(function (el) {
      out.push((el.parentElement ? el.parentElement.tagName + '.' + clsOf(el.parentElement) + ' > ' : '') + el.outerHTML.replace(/\s+/g, ' ').slice(0, 400));
    });
    Array.prototype.filter.call(document.querySelectorAll('body *'), function (el) {
      return /^공지\s*아이패드|^공지\s/.test(txt(el)) && txt(el).length < 80 && el.children.length < 6;
    }).slice(0, 4).forEach(function (el) {
      out.push('  후보 ' + el.tagName + '.' + clsOf(el) + ' / 부모 ' + (el.parentElement ? el.parentElement.tagName + '.' + clsOf(el.parentElement) : '') + ' : ' + el.outerHTML.replace(/\s+/g, ' ').slice(0, 300));
    });
    out.push('--- 말머리 --- ' + JSON.stringify(headTabs()).slice(0, 3000));
    if (typeof window.headText_change === 'function') {
      out.push('headText_change: ' + String(window.headText_change).replace(/\s+/g, ' ').slice(0, 600));
    }
    tabRows().slice(0, 6).forEach(function (r) {
      // 첫 칸은 HTML 그대로, 나머지는 이름 → 주소/onclick 만 짧게 (전부 표시)
      out.push('row ' + r.el.tagName + '.' + clsOf(r.el) + ' (' + r.items.length + '): ' +
               r.items[0].outerHTML.replace(/\s+/g, ' ').slice(0, 200));
      out.push('   items: ' + r.items.map(function (x) {
        return txt(x) + '→' + ((x.getAttribute && x.getAttribute('href')) || '') + (x.getAttribute && x.getAttribute('onclick') ? ' {' + x.getAttribute('onclick').slice(0, 60) + '}' : '');
      }).join(' , '));
    });
    if (isWritePage()) {
      out.push('--- 등록 버튼 --- ' + submitButtons().map(function (b) {
        return b.tagName + '.' + clsOf(b) + ' "' + (txt(b) || b.value || '') + '" vis=' + visible(b);
      }).join(' / '));
    }
    out.push('--- dccon layers ---');
    Array.prototype.slice.call(document.querySelectorAll('[class*="dccon"], [id*="dccon"]'), 0, 12).forEach(function (el) {
      var r = el.getBoundingClientRect();
      out.push(el.tagName + '.' + clsOf(el) + ' #' + (el.id || '') + ' [' + getComputedStyle(el).position + ' z=' + getComputedStyle(el).zIndex + '] ' +
               Math.round(r.width) + 'x' + Math.round(r.height) + ' vis=' + visible(el));
    });
    var ct = document.querySelector('textarea');
    out.push('--- comment ---');
    out.push('first textarea: ' + (ct ? ct.outerHTML.slice(0, 200) + ' isComment=' + isCommentField(ct) : '(없음)'));
    out.push('유동 칸: ' + anonFields().map(function (f) {
      return f.kind + '=' + f.el.tagName + '#' + (f.el.id || '') + '[name=' + (f.el.name || '') + '] 값' + (f.el.value ? '있음' : '없음') + (f.el.value === 'ㅇㅇ' ? '(ㅇㅇ)' : '') + (f.el.readOnly ? ' 읽기전용' : '') + (f.el.disabled ? ' 비활성' : '');
    }).join(' / ') + ' | comment_nick: ' + (function () {
      var n = document.getElementById('comment_nick');
      if (!n) return '(없음)';
      return n.outerHTML.slice(0, 200) + ' disabled=' + n.disabled + ' readOnly=' + n.readOnly + ' 팝업안=' + !!(n.closest && n.closest('.layer-center-popup'));
    })() + ' | 버튼: ' + ['delete_nickname_btn', 'use_nickname_btn'].map(function (id) {
      var b = document.getElementById(id);
      return b ? b.outerHTML.replace(/\s+/g, ' ').slice(0, 160) + ' vis=' + visible(b) : id + '(없음)';
    }).join(' , ') + ' | 채우기 기록: ' + (anonLog.join(' → ') || '(없음)') + ' | 앱에 저장: 닉' + ((cfg.anon || {}).nick ? '있음' : '없음') + ' 비번' + ((cfg.anon || {}).pw ? '있음' : '없음'));
    var ml = manageLogLink();
    out.push('관리 내역 링크: ' + (ml ? ml.outerHTML.replace(/\s+/g, ' ').slice(0, 250) : '(없음)'));
    // 광고로 보이는 것 (차단 규칙을 늘릴 때 참고): iframe 주소, id·class에 ad/banner/광고가 든 큰 칸
    out.push('--- 페이지 맨 위 (화면 위쪽 200px 안의 칸) ---');
    Array.prototype.filter.call(document.querySelectorAll('body *'), function (el) {
      var r = el.getBoundingClientRect();
      return r.top < 200 && r.bottom > 0 && r.height > 20 && r.width > 200 && visible(el) && el.children.length < 15;
    }).slice(0, 20).forEach(function (el) {
      var r = el.getBoundingClientRect(), cs = getComputedStyle(el);
      out.push(el.tagName + '#' + (el.id || '') + '.' + clsOf(el).slice(0, 50) + ' y=' + Math.round(r.top) + ' ' + Math.round(r.width) + 'x' + Math.round(r.height) +
               ' bg=' + cs.backgroundColor + ' pad=' + cs.paddingTop + ' 글자=' + txt(el).slice(0, 20));
    });
    var hb = document.getElementById('dcapp-headbar');
    if (hb) {
      out.push('--- 말머리 탭 주변 ---');
      var chain = [];
      for (var c = hb; c && c !== document.body; c = c.parentElement) {
        var cr = c.getBoundingClientRect(), ccs = getComputedStyle(c);
        chain.push(c.tagName + '.' + clsOf(c).slice(0, 40) + ' x=' + Math.round(cr.left) + ' w=' + Math.round(cr.width) + ' pad=' + ccs.padding + ' mar=' + ccs.margin + ' bd=' + ccs.borderTopWidth + '/' + ccs.borderBottomWidth + ' ' + ccs.borderBottomColor);
      }
      out.push('조상: ' + chain.join('  <  '));
      var sib = [];
      for (var n = hb.parentElement ? hb.parentElement.firstElementChild : null; n; n = n.nextElementSibling) {
        sib.push(n.tagName + '#' + (n.id || '') + '.' + clsOf(n).slice(0, 40) + (getComputedStyle(n).display === 'none' ? '(숨김)' : ''));
      }
      out.push('형제: ' + sib.join(' , '));
      var lst = document.querySelector('ul.gall-detail-lst');
      if (lst) {
        var chain2 = [];
        for (var c2 = lst; c2 && c2 !== document.body && chain2.length < 6; c2 = c2.parentElement) {
          var r2 = c2.getBoundingClientRect(), s2 = getComputedStyle(c2);
          chain2.push(c2.tagName + '.' + clsOf(c2).slice(0, 40) + ' x=' + Math.round(r2.left) + ' y=' + Math.round(r2.top) + ' pad=' + s2.padding + ' mar=' + s2.margin + ' bdT=' + s2.borderTopWidth + ' ' + s2.borderTopColor);
        }
        out.push('글 목록: ' + chain2.join('  <  '));
        var prev = [];
        for (var p2 = lst.previousElementSibling; p2 && prev.length < 5; p2 = p2.previousElementSibling) {
          var r3 = p2.getBoundingClientRect(), s3 = getComputedStyle(p2);
          prev.push(p2.tagName + '#' + (p2.id || '') + '.' + clsOf(p2).slice(0, 40) + ' ' + Math.round(r3.width) + 'x' + Math.round(r3.height) + ' disp=' + s3.display + ' bd=' + s3.borderTopWidth + '/' + s3.borderBottomWidth);
        }
        out.push('목록 앞 형제: ' + prev.join(' , '));
        var li0 = lst.querySelector(':scope > li:not(.dcapp-pinned-off):not(.dcapp-hide)');
        if (li0) { var s4 = getComputedStyle(li0); out.push('첫 글 칸: ' + li0.outerHTML.replace(/\s+/g, ' ').slice(0, 150) + ' bdT=' + s4.borderTopWidth + ' ' + s4.borderTopColor + ' mar=' + s4.margin); }
      }
    }
    out.push('--- 광고 후보 ---');
    Array.prototype.forEach.call(document.querySelectorAll('iframe'), function (f) {
      var r = f.getBoundingClientRect();
      out.push('iframe ' + Math.round(r.width) + 'x' + Math.round(r.height) + ' src=' + (f.getAttribute('src') || '').slice(0, 120) + ' #' + (f.id || '') + '.' + clsOf(f));
    });
    Array.prototype.filter.call(document.querySelectorAll('div, section, aside, li, a'), function (el) {
      var k = ((el.id || '') + ' ' + clsOf(el)).toLowerCase();
      if (!/(^|[\s_-])(ad|ads|adv|advert|banner|bnr|sponsor|promotion|powerlink)([\s_-]|\d|$)|광고/.test(k)) return false;
      var r = el.getBoundingClientRect();
      return r.width > 80 && r.height > 30;
    }).slice(0, 25).forEach(function (el) {
      var r = el.getBoundingClientRect();
      out.push(el.tagName + '#' + (el.id || '') + '.' + clsOf(el).slice(0, 60) + ' ' + Math.round(r.width) + 'x' + Math.round(r.height) + ' vis=' + visible(el));
    });
    var mineLi = document.querySelector('li.comment.dcapp-mine');
    if (mineLi) {
      var cs = getComputedStyle(mineLi), ca = getComputedStyle(mineLi, '::before');
      out.push('내 댓글 칸 스타일: bg=' + cs.backgroundColor + ' img=' + cs.backgroundImage.slice(0, 60) + ' shadow=' + cs.boxShadow +
               ' border=' + cs.borderLeft + ' / ' + cs.borderTop + ' before=' + ca.content + ' ' + ca.backgroundColor +
               ' 부모 bg=' + getComputedStyle(mineLi.parentElement).backgroundColor + ' 보통 댓글 bg=' + normalCommentBg() +
               ' | 자식: ' + Array.prototype.map.call(mineLi.children, function (c) { return c.tagName + '.' + clsOf(c) + ' bg=' + getComputedStyle(c).backgroundColor; }).join(', '));
    }
    out.push('textareas: ' + Array.prototype.map.call(document.querySelectorAll('textarea'), function (t) {
      return '#' + (t.id || '') + '.' + clsOf(t) + ' h=' + Math.round(t.getBoundingClientRect().height) + ' cmt=' + isCommentField(t);
    }).join(' / '));
    if (ct && isCommentField(ct)) { var cc = commentContainer(ct); out.push('container: ' + cc.tagName + '.' + clsOf(cc) + ' #' + (cc.id || '')); }
    var wf = writeFields();
    out.push('--- write fields ---');
    out.push('title: ' + (wf.title ? wf.title.outerHTML.slice(0, 200) : '(없음)'));
    out.push('body: ' + (wf.body ? wf.body.tagName + '.' + clsOf(wf.body) + ' html=' + wf.html : '(없음)'));
    out.push('iframes: ' + document.querySelectorAll('iframe').length + ', textareas: ' + document.querySelectorAll('textarea').length);
    var files = document.querySelectorAll('input[type="file"]');
    if (files.length) {
      out.push('--- file inputs ---');
      Array.prototype.forEach.call(files, function (i) {
        out.push('name=' + i.name + ' id=' + i.id + ' accept=' + i.getAttribute('accept') + ' multiple=' + i.multiple + ' class=' + clsOf(i) + ' parent=' + (i.parentElement ? i.parentElement.tagName + '.' + clsOf(i.parentElement) : ''));
      });
    }
    var f = loginFields();
    if (f) {
      out.push('--- login ---');
      Array.prototype.forEach.call((f.form || document).querySelectorAll('input, button'), function (i) {
        out.push(i.tagName + ' type=' + i.type + ' name=' + i.name + ' id=' + i.id);
      });
    }
    return out.join('\n');
  }

  // ---------- 변화 감지 ----------
  var scheduled = false;
  function schedule() {
    if (scheduled) return;
    scheduled = true;
    setTimeout(function () { scheduled = false; try { apply(); } catch (e) {} }, 80);
  }
  new MutationObserver(schedule).observe(document.documentElement, { childList: true, subtree: true });
  // 본문에 새로 들어온 사진은 80ms 디바운스를 기다리면 그 사이에 원본이 보이므로, 변화가 생기는 즉시(그리기 전에) 차단 칸을 씌움
  new MutationObserver(function (muts) {
    var hit = false;
    for (var i = 0; i < muts.length && !hit; i++) {
      var added = muts[i].addedNodes;
      for (var j = 0; j < added.length && !hit; j++) {
        var n = added[j];
        if (n.nodeType === 1 && (/^(IMG|VIDEO)$/.test(n.tagName) || (n.querySelector && n.querySelector('img, video')))) hit = true;
      }
    }
    if (hit) { try { applyImageBlocks(cfg.enabled !== false); } catch (e) {} }
  }).observe(document.documentElement, { childList: true, subtree: true });
  document.addEventListener('load', function (e) {
    var t = e.target, body = articleBody();
    if (t && t.tagName === 'IMG' && ((body && body.contains(t)) || (cfg.imgSimilar && t.closest('[data-dcapp-unit="comment"]')))) schedule();
  }, true);

  window.__dcapp = {
    setConfig: function (c) {
      cfg = c || {};
      syncImgNum();
      runtimeImg = {};
      imgPending = {};
      imgChecked = {};
      // 탭해서 펼쳐 본 글도 차단 설정이 바뀌면 다시 접히게 (펼친 뒤 다시 차단했을 때 바로 가려지도록)
      document.querySelectorAll('[data-dcapp-revealed]').forEach(function (el) { el.removeAttribute('data-dcapp-revealed'); });
      clearSelection();
      tintFirstDone = false;
      apply();
      return true;
    },
    // 앱이 이 화면의 여백 설정(옆 세로 줄 쪽·뒤집힘·오른쪽 끝 닿음)을 다시 보냄 — 분할·회전으로 자리가 바뀔 때 페이지를 새로 불러오지 않고 맞춤
    // safeL·safeR: 이 웹 화면이 창의 옆 안전 영역과 겹치는 폭. env()가 0으로 읽히는 순간에도 여백이 유지되게 함
    setDuo: function (col, flip, flipR, safeL, safeR, full, splitDetail) {
      if (typeof splitDetail === 'boolean') cfg.splitDetail = splitDetail;
      cfg.duoCol = !!col; cfg.duoFlip = !!flip; cfg.duoFlipR = !!flipR; cfg.duoFull = !!full;
      var st = document.documentElement.style;
      st.setProperty('--dcapp-safe-l', (safeL || 0) + 'px');
      st.setProperty('--dcapp-safe-r', (safeR || 0) + 'px');
      markCommentFieldsReadonly();
      return true;
    },
    clearSelection: function () { clearSelection(); return true; },
    applyNow: function () { apply(); return true; },
    vpnGateDone: function (id, result) { if (!vpnWaits[id]) return false; vpnWaits[id](result); return true; },
    markBlockedImageKey: function (key) { if (key) { delete imgPending[key]; runtimeImg[key] = true; } apply(); return true; },
    finishImageCheck: function (key, blocked) { if (key) { delete imgPending[key]; if (blocked) runtimeImg[key] = true; } apply(); return true; },
    loginState: loginState,
    deferredImage: deferredImage,
    openGalleryInfo: openGalleryInfo,
    openManageLog: openManageLog,
    setPickMode: function (on) { pick.on = !!on; clearPick(); return true; },
    setBlockPickMode: function (on) {
      blockPick = !!on;
      document.documentElement.classList.toggle('dcapp-blockmode', blockPick);
      if (blockPick) findUnits();
      return true;
    },
    articleAuthor: function () {
      findUnits();
      var h = articleHead();
      return h ? describe(h, null, false) : null;
    },
    pickParent: function () {
      if (pick.el && pick.el.parentElement) choose(pick.el.parentElement, 400);
      return true;
    },
    clearPick: function () { clearPick(); return true; },
    cancelLogin: cancelLogin,
    fillLogin: fillLogin,
    attachImage: attachImage,
    getDraft: getDraft,
    setDraft: setDraft,
    startAutosave: startAutosave,
    undock: function () { undock(); return true; },
    lastTouchInHScroll: function () { return lastTouchInHScroll; },
    textSelecting: textSelecting,
    seekAt: seekAt,
    refreshComments: refreshComments,
    nativeCmtDone: nativeCmtDone,
    nativeVoteDone: nativeVoteDone,
    postAction: postAction,
    reportPost: reportPost,
    alarmAuthor: alarmAuthor,
    liveSync: liveSync,
    placeSubmit: placeSubmit,
    noteWrite: noteWrite,
    pcAlarms: pcAlarms,
    moveWriteFocus: moveWriteFocus,
    focusReply: focusReply,
    replyPending: replyPending,
    cmtSubmit: cmtSubmit,
    cmtRefreshCode: cmtRefreshCode,
    findPostByTitle: findPostByTitle,
    composeSync: composeSync,
    ensureReplyTarget: ensureReplyTarget,
    composeDcconSend: composeDcconSend,
    txtconOpen: txtconOpen,
    txtconSetText: txtconSetText,
    txtconSetColor: txtconSetColor,
    txtconSend: txtconSend,
    txtconClose: txtconClose,
    headTabs: headTabs,
    openNotice: openNotice,
    focusTitle: focusTitle,
    submitPopupText: submitPopupText,
    pcManualPopup: pcManualPopup,
    submitWrite: submitWrite,
    writeInfo: writeInfo,
    refreshCaptcha: refreshCaptcha,
    nativeSubmit: nativeSubmit,
    captureYtBlock: captureYtBlock,
    movieContext: movieContext,
    movieRegister: movieRegister,
    cancelSubmit: pcCancelSubmit,
    writeTrace: pcWriteTrace,
    // 컨트롤바 '댓글작성': 글 아래 댓글 칸을 누른 것과 같이 앱 댓글 입력창을 연다
    focusCommentInput: function () { focusCommentInput(); return true; },
    setReadPosts: setReadPosts,
    setListFilter: setListFilter,
    articleIdentity: articleIdentity,
    openWebFeature: openWebFeature,
    submitVote: submitVote,
    submitSeries: submitSeries,
    collectWebInserts: collectWebInserts,
    dcconTabs: dcconTabs,
    clearDcconCache: clearDcconCache,
    dcconOwned: dcconOwned,
    dcconSetting: dcconBeginEdit,
    dcconSaveSetting: dcconSaveSetting,
    dcconBig: dcconBig,
    dcconBigIssue: dcconBigIssue,
    dcconItems: dcconItems,
    dcconPackageFor: dcconPackageFor,
    dcconMake: dcconMake,
    dcconReset: dcconReset,
    scrollToComments: scrollToComments,
    prepareCapture: prepareCapture,
    diagnose: diagnose,
    findInPage: findInPage,
    findStep: findStep,
    findClear: findClear,
    setCmtBusy: setCmtBusy,
    _identity: function (el) { return identity({ el: el, kind: el.getAttribute('data-dcapp-unit') }); }
  };
  try { apply(); } catch (e) {}
})();
"""#

    /// 페이지 맨 처음(문서 시작)에 넣는 네트워크 기록 스크립트 — 알림 주소를 찾기 위한 진단용
    /// 문서 맨 처음(document-start)에 실행: 앱 스타일이 붙기 전 원본 디시 화면이 잠깐 보이는 것(깜빡임)을 막으려고 본문을 가려 둠.
    /// 본문 스타일 적용(apply)이 끝나면 풀고, 그래도 안 풀리면 시간이 지나 풀어서 원본 화면이 보이게 함 (화면이 멈추지 않게)
    static let preload = #"""
(function () {
  // 디시 자체 임시저장(tmpsave.js)이 이어쓰기 팝업을 띄우지 않도록 항상 비워 둠
  try {
    localStorage.removeItem('m_dc_tmpsave');
    localStorage.removeItem('m_dc_tmpsave_pending');
    sessionStorage.removeItem('m_dc_tmpsave_posted');
  } catch (e) {}
  // PC 글쓰기의 디시 자체 임시저장(dc_tmpsave)도 비움: 거절된 앱 글이 그대로 쌓여, 다음에 열면 원본 양식 위에
  // '작성 중이던 글이 있습니다' 창이 뜨고 옛 내용·사진이 섞임 (앱은 자체 임시저장을 씀)
  if (location.hostname === 'gall.dcinside.com' && /\/board\/(write|modify)\/?$/.test(location.pathname)) {
    try { localStorage.removeItem('dc_tmpsave'); sessionStorage.removeItem('dc_tmpsave_posted'); } catch (e) {}
  }
  var de = document.documentElement;
  if (!de) return;
  var st = document.createElement('style');
  st.id = 'dcapp-pending-style';
  st.textContent = 'html.dcapp-pending body{visibility:hidden!important}';
  de.appendChild(st);
  de.classList.add('dcapp-pending');
  setTimeout(function () {
    var h = document.documentElement;
    if (h) h.classList.remove('dcapp-pending');
  }, 5000);
})();
"""#

    static let netLog = #"""
// DCApp 네트워크 기록 — 페이지가 몰래 불러오는 주소 중 알림 관련(alarm/noti/push/alim/bell/memo) 것만 기록
(function () {
  if (window.__dcappNet) return;
  var log = window.__dcappNet = [];
  // 보안 확인(Cloudflare) 서버와 연결을 미리 맞춰 둠 — 스크립트(common.min.js)를 내려받는 동안 연결 설정을 끝내 두려고 (글·글쓰기 페이지에서만)
  (function () {
    if (!/\/(board|mini|person)\/[^\/]+\/\d+|\/write(mini|pr)?\//.test(location.pathname)) return;
    function add() {
      var p = document.head || document.documentElement;
      if (!p) return false;
      [null, 'anonymous'].forEach(function (cors) {   // 스크립트(무자격)와 fetch(CORS)는 연결 풀이 달라서 둘 다
        var l = document.createElement('link');
        l.rel = 'preconnect'; l.href = 'https://challenges.cloudflare.com';
        if (cors) l.crossOrigin = cors;
        p.appendChild(l);
      });
      return true;
    }
    if (!add()) document.addEventListener('DOMContentLoaded', add, { once: true });
  })();
  var RE = /alarm|noti|push|alim|bell|memo|recv|message|comment-write|ts_state|pwcheck|ajax\/access/i;
  // 댓글·글 등록 요청에 실린 Cloudflare 체크 상태만 뽑기 (비밀번호 등 다른 값은 안 뽑음)
  function tsSummary(body) {
    if (!body || body.indexOf('ts_state') < 0) return '';
    try {
      var q = new URLSearchParams(body);
      return '  <TS state=' + (q.get('ts_state') || '') +
        ' token=' + ((q.get('cf-turnstile-response') || '').length ? 'O' : 'X') +
        ' focus_ms=' + (q.get('ts_focus_ms') || '') + ' token_ms=' + (q.get('ts_token_ms') || '') + ' err=' + (q.get('ts_err') || '') + '>';
    } catch (e) { return ''; }
  }
  // 디시로 나간 모든 요청의 최근 기록 (429 원인 추적용: 어떤 요청이 몰리는지). 본문은 남기지 않고 시각·방식·주소(쿼리 제외)·상태만
  var allLog = window.__dcappNetAll = [];
  function addAll(kind, method, url, status) {
    try {
      var u = new URL(String(url), location.href);
      if (!/(^|\.)dcinside\.com$/.test(u.hostname)) return;
      allLog.push({ t: new Date().toISOString().slice(11, 19), kind: kind, method: String(method || 'GET').toUpperCase(), url: u.host + u.pathname, status: status });
      if (allLog.length > 20) allLog.shift();
    } catch (e) {}
  }
  try {   // 이 페이지 자체를 받은 기록
    var nav = performance.getEntriesByType && performance.getEntriesByType('navigation')[0];
    addAll('page', 'GET', location.href, nav && nav.responseStatus ? nav.responseStatus : 0);
  } catch (e) {}
  function add(kind, method, url, status, body) {
    try {
      addAll(kind, method, url, status);
      if (!RE.test(String(url))) return;
      log.push({ t: new Date().toISOString().slice(11, 19), kind: kind, method: method, url: String(url).slice(0, 300),
                 status: status, body: String(body || '').replace(/\s+/g, ' ').slice(0, 400) });
      if (log.length > 30) log.shift();
    } catch (e) {}
  }
  var XO = XMLHttpRequest.prototype.open, XS = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) { this.__dcapp = { m: m, u: u, h: '' }; return XO.apply(this, arguments); };
  var XH = XMLHttpRequest.prototype.setRequestHeader;
  XMLHttpRequest.prototype.setRequestHeader = function (k, v) {   // 알림 요청에 붙는 헤더(csrf 등)도 기록
    try { if (this.__dcapp) this.__dcapp.h += ' ' + k + '=' + String(v).slice(0, 24); } catch (e) {}
    return XH.apply(this, arguments);
  };
  XMLHttpRequest.prototype.send = function (b) {
    var x = this, info = x.__dcapp || {};
    // 분할 화면 오른쪽(글) 창: 알림 확인(/alarm/notification)은 왼쪽 창이 이미 보내므로 서버로 보내지 않고 빈 성공 응답을 돌려줌
    if (window.__dcappSplitDetail === true && /\/alarm\/notification/.test(String(info.u))) {
      var body0 = '{"result":true,"data":[]}';
      try {
        Object.defineProperties(x, {
          readyState: { value: 4, configurable: true }, status: { value: 200, configurable: true }, statusText: { value: 'OK', configurable: true },
          responseText: { value: body0, configurable: true }, response: { value: body0, configurable: true }, responseURL: { value: String(info.u), configurable: true }
        });
        x.getResponseHeader = function (n) { return /content-type/i.test(n) ? 'application/json' : null; };
        x.getAllResponseHeaders = function () { return 'content-type: application/json\r\n'; };
        setTimeout(function () {
          ['readystatechange', 'load', 'loadend'].forEach(function (t) { try { x.dispatchEvent(new Event(t)); } catch (e) {} });
          try { if (typeof x.onreadystatechange === 'function') x.onreadystatechange(); } catch (e) {}
          try { if (typeof x.onload === 'function') x.onload(); } catch (e) {}
        }, 0);
        return;
      } catch (e) {}
    }
    var reqBody = typeof b === 'string' ? b : '';
    x.addEventListener('loadend', function () {
      var text = '';
      try { text = (x.responseType === '' || x.responseType === 'text') ? x.responseText : '[' + x.responseType + ']'; } catch (e) {}
      var secret = /pwcheck/i.test(String(info.u));      // 비밀번호 확인 요청은 본문(비밀번호)을 기록하지 않음
      add('xhr', info.m, info.u + tsSummary(reqBody) + (reqBody && !secret ? '  <BODY ' + reqBody.slice(0, 200) + '>' : '') + (info.h ? '  <H' + info.h + '>' : ''), x.status, text);
      // 댓글 등록 결과 → content 스크립트(429 자동 재등록)로
      try {
        if (/\/ajax\/comment-write/.test(String(info.u))) {
          window.dispatchEvent(new CustomEvent('dcapp-cmtwrite', { detail: { status: x.status, body: reqBody, text: text } }));
        }
      } catch (e) {}
      // 댓글 목록을 다시 받음 → 429 자동 재등록이 목록 반영 뒤에 다음 누르기를 하도록
      try {
        if (/\/ajax\/response-comment/.test(String(info.u))) window.dispatchEvent(new CustomEvent('dcapp-cmtlist', { detail: { status: x.status } }));
      } catch (e) {}
      // 댓글 등록 요청이 끝남 → 댓글 쓰는 동안 꺼 둔 광고 차단을 다시 켜도록
      try {
        if (/\/ajax\/comment-write/.test(String(info.u))) {
          setTimeout(function () { window.webkit.messageHandlers.dcapp.postMessage({ type: 'cmtdone', status: x.status }); }, 0);
        }
      } catch (e) {}
      // 글 수정·삭제 비밀번호 확인이 429로 막히면 → 페이지 스크립트가 잠시 뒤 다시 시도
      try {
        if (x.status === 429 && /\/ajax\/pwcheck-board/.test(String(info.u))) window.dispatchEvent(new CustomEvent('dcapp-pw429'));
      } catch (e) {}
      // 댓글 등록이 429(Too Many Attempts)로 막히면 → 앱이 쓰던 내용을 복사
      try {
        if (x.status === 429 && /\/ajax\/comment-write/.test(String(info.u)) && reqBody) {
          var q429 = new URLSearchParams(reqBody);
          window.webkit.messageHandlers.dcapp.postMessage({ type: 'cmt429', memo: q429.get('comment_memo') || '',
                                                             mode: q429.get('mode') || '', reply: q429.get('comment_no') || '' });
        }
      } catch (e) {}
      // 디시 알림(내 글·댓글에 달린 댓글 등) → 앱의 알림 탭으로 전달
      try {
        if (/\/alarm\/notification(\?|$)/.test(String(info.u)) && text) {
          // 진단용: 알림 원본 (다른 페이지로 옮겨도 남게 sessionStorage에도)
          if (/"data"\s*:\s*\[\s*\{/.test(text)) {
            window.__dcappAlarmRaw = new Date().toISOString().slice(11, 19) + ' ' + text.slice(0, 3000);
            try { sessionStorage.setItem('dcappAlarmRaw', window.__dcappAlarmRaw); } catch (e) {}
          }
          var j = JSON.parse(text);
          if (j && j.result && j.data && j.data.length) {
            window.webkit.messageHandlers.dcapp.postMessage({ type: 'alarms', items: j.data });
          }
        }
      } catch (e) {}
    });
    return XS.apply(this, arguments);
  };
  // 앱이 대신 보낸 댓글 등록도 진단 기록에 남김
  window.addEventListener('dcapp-netlog', function (e) {
    var d = e.detail || {};
    add('app', 'POST', d.url || '', d.status || 0, d.body || '');
  });
  if (window.fetch) {
    var F = window.fetch;
    window.fetch = function (input, init) {
      var url = typeof input === 'string' ? input : (input && input.url) || '';
      var method = (init && init.method) || 'GET';
      return F.apply(this, arguments).then(function (res) {
        try { res.clone().text().then(function (t) { add('fetch', method, url, res.status, t); }); } catch (e) {}
        return res;
      });
    };
  }
  if (window.EventSource) {
    var ES = window.EventSource;
    window.EventSource = function (u, c) { add('sse', 'GET', u, 0, ''); return new ES(u, c); };
  }
  if (window.WebSocket) {
    var WS = window.WebSocket;
    window.WebSocket = function (u, p) {
      // 웹소켓은 주소와 상관없이 모두 기록 (실시간 알림에 쓰일 수 있음)
      log.push({ t: new Date().toISOString().slice(11, 19), kind: 'ws', method: 'WS', url: String(u).slice(0, 300), status: 0, body: '' });
      return p ? new WS(u, p) : new WS(u);
    };
  }
})();
"""#
}
