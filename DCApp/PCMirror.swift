import Foundation

// MARK: - PC 글목록·글 화면을 모바일 디시와 같은 DOM으로 다시 만듦 (외형을 원본 DCApp과 똑같이)
// PC 원본은 숨긴 채 그대로 두고(디시 PC 스크립트가 댓글을 불러오고 등록·추천·삭제를 처리), 그 내용을 모바일 마크업(#dcapp-m)으로 옮겨
// 디시 모바일 CSS를 입힌다. 꾸밈·차단·메모·길게 누르기·필터·사진 보기·댓글 입력창은 ContentScript가 모바일과 똑같이 처리한다.
enum PCMirror {
    /// documentStart에서 PC 목록/글 원본 번쩍임(FOUC)을 막고, PCMirror 렌더 완료(또는 최대 1.0초) 시 즉시 표시
    static let preload = #"""
(function () {
  if ((location.hostname || '').toLowerCase() !== 'gall.dcinside.com') return;
  if (!/\/board\/(lists|view)\/?$/.test(location.pathname)) return;
  var st = document.createElement('style');
  st.id = 'dcapp-mirror-preload';
  st.textContent = 'html:not(.dcapp-mirror-ready) body{opacity:0!important}';
  (document.head || document.documentElement).appendChild(st);
  // 덮개는 앱 화면이 다 된 뒤 PCMirror가 걷음. 아래는 그 스크립트가 실패했을 때만 쓰는 안전장치
  // (예전에는 1초 뒤 무조건 걷어서, 느리게 새로고침되면 원본 PC 화면이 비쳤음)
  function show() { document.documentElement.classList.add('dcapp-mirror-ready'); }
  document.addEventListener('DOMContentLoaded', function () { setTimeout(show, 3000); });
  setTimeout(show, 12000);
})();
"""#

    static let script = #"""
(function () {
  // 저장해 둔 유동 닉·비밀번호를 받아 두고 전역에서는 바로 지움
  var ANON = window.__DCAPP_ANON__ || {};
  try { delete window.__DCAPP_ANON__; } catch (e) {}
  var host = (location.hostname || '').toLowerCase();
  // 로그인(sign/msign) & PC 글쓰기/수정(/board/write, /board/modify): 모바일/분할 전체 폭에 맞게 반응형 CSS 적용
  if (host === 'sign.dcinside.com' || host === 'msign.dcinside.com') {
    if (!document.getElementById('dcapp-pc-login-css')) {
      var lst = document.createElement('style'); lst.id = 'dcapp-pc-login-css';
      lst.textContent = [
        'html,body{margin:0!important;padding:0!important;width:100%!important;min-width:0!important;overflow-x:hidden!important}',
        '.dcwrap,#container,.login_wrap,.con_box,.login_box,.box_login,.content_box,.form_box{width:100%!important;min-width:0!important;max-width:460px!important;margin-left:auto!important;margin-right:auto!important;box-sizing:border-box!important;float:none!important}',
        '.login_wrap,.con_box{padding:16px!important}',
        '.login_box input[type="text"],.login_box input[type="password"],.login_box button,.login_box .btn_blue{width:100%!important;max-width:100%!important;box-sizing:border-box!important}',
        '.dcheader,.dcfoot,.ad_box,.banner_box,.right_content{display:none!important}',
        // PC 로그인은 입력란과 광고가 좌우 float. 광고 안쪽만 숨기면 298×348 배경이 테두리 아래로 밀린다.
        '.login_wrap .content.login .login_page>.ban_box{display:none!important}',
        '.login_wrap .content.login{margin:clamp(16px,10vh,120px) auto 32px!important}',
        '.login_wrap .content.login .login_page{height:auto!important;padding:clamp(12px,4vw,32px)!important}',
        '.login_page>.login_inputbox,.login_page>.login_inputbox>.inner{float:none!important;width:100%!important;box-sizing:border-box!important;padding:0!important;margin:0 auto!important}',
        '.login_page>.login_inputbox>.inner{max-width:320px!important}',
        '.login_page .login_inputbox fieldset{min-width:0!important}',
        '.login_page .login_inputbox input.int.id{margin-top:0!important}',
        '.login_page .logon_option a{white-space:nowrap}',
        'html.darkmode body:has(.login_wrap .content.login){background:#1c1c1e!important}',
        'html.darkmode .login_wrap .content.login .login_page{background:#2c2c2e!important;border-color:#8996da!important}',
        'html.darkmode .login_page>.login_inputbox{background:transparent!important;color:#eee!important}',
        'html.darkmode .login_page .login_inputbox .int.bg{background:#1c1c1e!important;color:#fff!important}',
        'html.darkmode .login_page .login_inputbox :is(label,.chk_ip,.logon_option a){color:#eee!important}'
      ].join('\n');
      (document.head || document.documentElement).appendChild(lst);
    }
    return;
  }
  if (host === 'gall.dcinside.com' && /\/board\/(write|modify)\/?$/.test(location.pathname)) {
    if (!document.getElementById('dcapp-pc-write-css')) {
      var wst = document.createElement('style'); wst.id = 'dcapp-pc-write-css';
      wst.textContent = [
        'html,body{margin:0!important;padding:0!important;width:100%!important;min-width:0!important;overflow-x:hidden!important}',
        '.dcwrap,#container,#write_wrap,.write_wrap,.clear,.left_content,.gall_wrap,.write_subject,.subject_box,.note-editor,.tx-editor-container,.tx-canvas,.btn_box{width:100%!important;min-width:0!important;max-width:100%!important;box-sizing:border-box!important;float:none!important}',
        '#write_wrap,.write_wrap{padding:10px 12px 96px!important;margin:0!important}',
        '.write_subject input[type="text"],#subject,.put_inquiry input{width:100%!important;max-width:100%!important;box-sizing:border-box!important}',
        '.subject_list,.write_subject .subject_list{display:flex!important;flex-wrap:wrap!important;gap:6px!important}',
        '.btn_box{display:flex!important;flex-wrap:wrap!important;gap:8px!important;justify-content:flex-end!important;padding-top:12px!important}',
        '.dcheader,.gnb_bar,.visit_bookmark,.right_content,.dcfoot,.ad_box,.banner_box{display:none!important}'
      ].join('\n');
      (document.head || document.documentElement).appendChild(wst);
    }
    return;
  }
  if (host !== 'gall.dcinside.com') return;
  var isList = /\/board\/lists\/?$/.test(location.pathname), isView = /\/board\/view\/?$/.test(location.pathname);
  if (!isList && !isView) return;
  if (window.__dcappMirror) return;
  window.__dcappMirror = true;

  var params = new URLSearchParams(location.search);
  // 모바일 글 링크에서 넘어온 목록 조건도 PC 목록 요청과 행 필터에 똑같이 적용한다.
  if (isView && !params.has('exception_mode') && params.get('recommend') === '1') params.set('exception_mode', 'recommend');
  if (isView && !params.has('search_head') && params.get('headid')) params.set('search_head', params.get('headid'));
  var gid = params.get('id') || '', no = params.get('no') || '';
  var galType = /^\/mini\//.test(location.pathname) ? 'mini' : (/^\/person\//.test(location.pathname) ? 'person' : (/^\/mgallery\//.test(location.pathname) ? 'mgallery' : ''));
  var base = 'https://gall.dcinside.com' + (galType ? '/' + galType : '') + '/board';
  var listURL = base + '/lists/?id=' + encodeURIComponent(gid);      // HTML 안에 넣으므로 주소의 값을 그대로 쓰지 않음
  var writeURL = base + '/write/?id=' + encodeURIComponent(gid);

  // 랭킹은 목록 주소를 쓰지만 별도의 반응형 화면이다. 목록 재구성과 PC 스타일 해제 전에
  // 공식 패널 자체를 옮겨 rank.js가 등록한 클릭 처리와 로그인 상태별 내용을 보존한다.
  if (isList && params.get('our_rank') === '1') {
    var panel = document.querySelector('section.dgr-panel');
    if (panel || document.querySelector('.gall_listwrap, .list_array_option')) {
      var rankRoot = el('main');
      rankRoot.id = 'dcapp-rank';
      if (panel) {
        rankRoot.appendChild(panel);
        var login = document.querySelector('a.btn_top_loginout[href^="https://sign.dcinside.com/login"]');
        if (login) {
          var signIn = el('a');
          signIn.href = login.href;
          signIn.textContent = '로그인하고 내 순위 보기';
          rankRoot.appendChild(signIn);
        }
      } else {
        rankRoot.appendChild(el('p')).textContent = '이 갤러리에서는 현재 갤짱 랭킹을 제공하지 않아요.';
      }
      var all = el('a');
      all.href = listURL;
      all.textContent = '갤러리 목록 보기';
      rankRoot.appendChild(all);
      var rankStyle = el('style');
      rankStyle.id = 'dcapp-rank-style';
      rankStyle.textContent = [
        'body>*:not(#dcapp-rank):not([id^="dcapp"]):not(script):not(style):not(link){display:none!important}',
        'html,body{margin:0!important;width:auto!important;min-width:0!important;background:#f2f4fb!important}',
        '#dcapp-rank{display:block;box-sizing:border-box;max-width:760px;margin:auto;padding:0 max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)) calc(64px + env(safe-area-inset-bottom)) max(env(safe-area-inset-left),var(--dcapp-safe-l,0px));font:15px/1.5 system-ui}',
        '#dcapp-rank>p{padding:14px;text-align:center;color:#29367c}',
        '#dcapp-rank>a{display:block;margin:10px 12px;padding:13px 10px;border:1px solid #d5dbee;border-radius:14px;background:#fff;color:#29367c!important;font:600 15px/1.4 system-ui;text-align:center;text-decoration:none}',
        '#dcapp-rank>a:active{opacity:.72}',
        // 순위 칸은 글자만큼 늘리고 닉네임 칸이 남은 폭을 쓰도록 함
        '#dcapp-rank .dgr-row{grid-template-columns:minmax(3em,max-content) minmax(0,1fr) clamp(57px,19vw,70px) clamp(65px,21vw,76px)}',
        '#dcapp-rank .dgr-row>:first-child{white-space:nowrap;overflow-wrap:normal}',
        'html.darkmode,html.darkmode body,html.darkmode #dcapp-rank .dgr-panel{background:#141416!important;color:#eee}',
        'html.darkmode #dcapp-rank :is(h2,.dgr-body,.dgr-action button,.dgr-guide>div){background:#222225}',
        'html.darkmode #dcapp-rank :is(.dgr-podium>div,.dgr-mine,.dgr-boundary){background:#303038}',
        'html.darkmode #dcapp-rank :is(a,h2,h3,summary,.dgr-mine,.dgr-entry,.dgr-action button){color:#b9c4ff!important}',
        'html.darkmode #dcapp-rank :is(.dgr-note,h2 small),html.darkmode #dcapp-rank>p{color:#c6c6ce}',
        'html.darkmode #dcapp-rank a.dgr-write{color:white!important}',
        'html.darkmode #dcapp-rank>a{background:#282831;border-color:#454555;color:#dce2ff!important}'
      ].join('');
      document.head.appendChild(rankStyle);
      document.body.appendChild(rankRoot);
      // 일반 목록과 달리 시스템 색상 대신 앱이 정한 html.darkmode를 사용한다.
      function syncRankTheme() {
        try { window.webkit.messageHandlers.dcapp.postMessage({type:'rankTheme'}); } catch (e) {}
      }
      syncRankTheme();
      window.addEventListener('pageshow', function (e) { if (e.persisted) syncRankTheme(); });
    }
    // 접속 확인·오류 페이지에선 원래 안내 화면을 그대로 둔다.
    document.documentElement.classList.add('dcapp-mirror-ready');
    return;
  }

  function el(tag, cls, html) { var e = document.createElement(tag); if (cls) e.className = cls; if (html != null) e.innerHTML = html; return e; }
  function esc(s) { return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;'); }
  function t(n) { return n ? n.textContent.replace(/\s+/g, ' ').trim() : ''; }
  function num(n) { return (t(n).match(/[\d,]+/) || ['0'])[0].replace(/,/g, ''); }

  // PC의 get_manage_report는 탭·검색·쪽 이동마다 기존 팝업을 제거한 뒤
  // 숨겨진 .minor_intro_box에 새 DOM을 붙인다. 원본 노드와 이벤트를 그대로 옮긴다.
  window.__dcappOpenManageReport = function () {
    if (document.getElementById('dcapp-report')) return 'open';
    var trigger = document.querySelector('.minor_intro_box .btn_mngadmin_report, .mini_intro_box .btn_mngadmin_report, .person_intro_box .btn_mngadmin_report, .btn_mngadmin_report');
    if (!trigger || typeof window.get_manage_report !== 'function') return 'none';
    var intro = trigger.closest('.minor_intro_box, .mini_intro_box, .person_intro_box') || document.body;
    var old = document.getElementById('pop_manage_report_list');
    trigger.click(); // PC 원본의 동기 조회. 비공개 갤러리는 사이트 안내만 표시한다.
    var popup = intro.querySelector('#pop_manage_report_list') || document.getElementById('pop_manage_report_list');
    if (!popup || popup === old) return 'none';

    var host = el('dialog');
    host.id = 'dcapp-report';
    host.setAttribute('aria-label', '갤러리 관리 내역');
    var close = el('button', 'dcm-report-close', '닫기');
    close.type = 'button';
    var card = el('div', 'dcm-report-card');
    card.appendChild(close);
    host.appendChild(card);
    var savedY = window.scrollY;
    var style = el('style');
    style.id = 'dcapp-report-style';
    style.textContent = `
      #dcapp-report{--paper:#fff;--surface:#f2f2f7;--ink:#1c1c1e;--muted:#63636a;--accent:#3b4890;
        position:fixed;inset:0;width:100%;height:100%;max-width:none;max-height:none;box-sizing:border-box;
        margin:0;border:0;background:transparent;color:var(--ink);font:14px/1.45 -apple-system,sans-serif;
        padding:calc(10px + env(safe-area-inset-top)) calc(12px + max(env(safe-area-inset-right),var(--dcapp-safe-r,0px)))
          calc(14px + env(safe-area-inset-bottom)) calc(12px + max(env(safe-area-inset-left),var(--dcapp-safe-l,0px)))}
      #dcapp-report[open]{display:flex;align-items:center;justify-content:center}
      #dcapp-report::backdrop{background:rgba(0,0,0,.46)}
      html.darkmode #dcapp-report{--paper:#2c2c2e;--surface:#19191b;--ink:#f5f5f7;--muted:#b6b6bc;--accent:#b2c0ff}
      #dcapp-report *{box-sizing:border-box;float:none;max-width:100%;color:inherit;font:inherit;text-indent:0}
      #dcapp-report .dcm-report-card{position:relative;width:100%;max-width:740px;max-height:100%;overflow:auto;
        overscroll-behavior:contain;border-radius:18px;background:var(--surface);padding:0 12px 16px}
      #dcapp-report #pop_manage_report_list{position:static!important;display:block!important;width:100%;background:none}
      #dcapp-report .poply_whiteclose,#dcapp-report caption,#dcapp-report colgroup,#dcapp-report thead{display:none}
      #dcapp-report .pop_head{position:sticky;top:0;z-index:1;background:var(--surface);padding:14px 48px 12px 2px}
      #dcapp-report h3{font-size:17px;font-weight:700}
      #dcapp-report button,#dcapp-report .bottom_paging_box :is(a,em){display:inline-flex;align-items:center;justify-content:center;
        min-height:40px;padding:5px 8px;border:0;border-radius:10px;background:var(--paper);color:var(--accent);font-weight:600;cursor:pointer}
      #dcapp-report .dcm-report-close{position:sticky;top:6px;z-index:2;float:right;background:transparent}
      #dcapp-report .tablist_head ul{display:flex;gap:5px;list-style:none;margin:0;padding:0}
      #dcapp-report .tablist_head li{flex:1;min-width:0}
      #dcapp-report .tablist_head button{width:100%;padding:6px 2px;word-break:keep-all}
      #dcapp-report .tablist_head .fr:has(button){margin-top:6px}
      #dcapp-report .tablist_head button[aria-pressed=true],#dcapp-report .bottom_paging_box em{background:var(--accent);color:var(--paper)}
      #dcapp-report table,#dcapp-report tbody{display:block;width:100%}
      #dcapp-report tbody tr{display:block;background:var(--paper);border-radius:12px;margin:10px 0;padding:10px 12px}
      #dcapp-report tbody td{display:flex;gap:8px;flex-wrap:wrap;padding:3px 0;white-space:normal;overflow-wrap:anywhere;text-align:left}
      #dcapp-report tbody td[data-label]{display:grid;grid-template-columns:minmax(54px,26%) minmax(0,1fr);row-gap:0}
      #dcapp-report tbody td[data-label="번호"]{display:none!important}
      #dcapp-report td[data-label]::before{content:attr(data-label);color:var(--muted);font-size:12px;align-self:center}
      #dcapp-report td[data-label]>*{grid-column:2;min-width:0}
      #dcapp-report .blockcontent em{color:var(--accent);margin-right:6px;font-weight:600}
      #dcapp-report tbody td[colspan]{justify-content:center;padding:24px 0;color:var(--ink)!important}
      #dcapp-report td[colspan] b{color:var(--ink)!important}
      #dcapp-report .tiptxt{color:var(--muted);font-size:13px;margin:10px 0}
      #dcapp-report .bottom_paging_box{display:flex;flex-wrap:wrap;justify-content:center;gap:4px}
      #dcapp-report .bottom_paging_box :is(a,em){min-width:36px}
      #dcapp-report .box:has(#search_keyword_report){display:flex;align-items:center;gap:6px}
      #dcapp-report .inner_search{flex:1;min-width:0}
      #dcapp-report #search_keyword_report{font-size:16px;width:100%;padding:9px;background:var(--paper);border-radius:8px}
      #dcapp-report .btn_greysearch::after{content:'검색'}
      #dcapp-report .btn_greysearch .blind{display:none}
    `;
    function notifyManage(open) {
      try { window.webkit.messageHandlers.dcapp.postMessage({ type: 'managelog', open: !!open }); } catch (e) {}
    }
    var mine = false;
    function mount(node) {
      var prev = card.querySelector('#pop_manage_report_list');
      if (prev && prev !== node) prev.remove();
      node.classList.remove('closure-lightpop');
      var own = node.querySelector('.tablist_head .fr button');
      if (own) own.setAttribute('aria-pressed', String(mine));
      var active = node.querySelector('.tablist_head li.on button');
      if (active) {
        active.setAttribute('aria-pressed', String(!own || !mine));
        if (own && mine) active.textContent = '전체 ' + t(active);
      }
      node.querySelectorAll('.minor_block_list').forEach(function (table) {
        var labels = Array.from(table.querySelectorAll('thead th'), t);
        table.querySelectorAll('tbody tr').forEach(function (row) {
          Array.from(row.cells).forEach(function (cell, i) {
            if (labels[i] && cell.colSpan === 1) {
              var lbl = labels[i];
              cell.dataset.label = lbl;
              if (/^(?:번호|no\.?)$/i.test(lbl)) {
                cell.dataset.label = '번호';
                cell.hidden = true;
              }
            }
          });
        });
      });
      card.appendChild(node);
      card.scrollTop = 0;
    }
    host.addEventListener('click', function (ev) {
      if (ev.target === host || ev.target === close) { host.close(); return; }
      var btn = ev.target.closest('button[onclick*="get_manage_report"]');
      if (btn) { mine = btn.getAttribute('onclick').includes("'_MY_'"); return; }
      var link = ev.target.closest('a[href]');
      if (link && !link.closest('.bottom_paging_box')) {
        var href = (link.getAttribute('href') || '').trim();
        if (href && href !== '#' && !/^javascript:/i.test(href)) {
          setTimeout(function () { if (host.open) host.close(); }, 0);
        }
      }
    }, true);
    var observer = new MutationObserver(function () {
      var next = intro.querySelector('#pop_manage_report_list');
      if (next && host.open) mount(next);
    });
    var disposed = false;
    function dispose() {
      if (disposed) return;
      disposed = true;
      observer.disconnect();
      window.removeEventListener('pagehide', dispose);
      host.remove();
      style.remove();
      notifyManage(false);
      // 분할 화면에서 전체 폭으로 열었다 닫을 때 목록 스크롤 위치 복원
      if (savedY > 0) {
        [0, 80, 200].forEach(function (ms) {
          setTimeout(function () { window.scrollTo(0, savedY); }, ms);
        });
      }
    }
    host.addEventListener('close', dispose, { once: true });
    window.addEventListener('pagehide', dispose);
    document.head.appendChild(style);
    document.body.appendChild(host);
    mount(popup);
    host.showModal();
    notifyManage(true);
    observer.observe(intro, { childList: true });
    return 'open';
  };

  // ---------- 스타일: PC 시트를 끄고 모바일 시트를 입힘 ----------
  var root = el('div'); root.id = 'dcapp-m';
  var own = el('style'); own.id = 'dcapp-mirror-style';
  own.textContent = 'body>*:not(#dcapp-m):not([id^="dcapp"]):not(script):not(style):not(link):not(:has(iframe[src*="recaptcha/api2/bframe"])){display:none!important}' +
    'html,body{margin:0;padding:0;width:auto!important;min-width:0!important}#dcapp-m .thum-txtin img,#dcapp-m .thum-txtin video{max-width:100%!important;height:auto!important}' +
    '#dcapp-m .thum-txtin iframe[src*="movie_view"]{width:100%!important;height:auto!important;aspect-ratio:16/9}' +
    // iPhone은 누르기 처리가 없는 그림을 탭하면 click을 만들지 않음 → 누를 수 있는 것으로 표시
    '#dcapp-m .thum-txtin img,#dcapp-m .thum-txtin video{cursor:pointer}' +
    '#dcapp-m .comment-write .code{display:flex;align-items:center;gap:8px;margin:0 0 8px}#dcapp-m .comment-write .code img{width:120px;height:34px;background:#fff}#dcapp-m .comment-write .code input{flex:1;min-width:0;height:34px;font-size:16px;border:1px solid #d5d8e0;border-radius:8px;padding:0 8px}' +
    '#dcapp-m .cmt-mod-btn{display:inline-block;margin-left:8px;border:0;background:transparent;color:#8a8f99;font-size:12px;padding:2px 4px}' +
    '#dcapp-m .comment-edit{margin:8px 0 2px}#dcapp-m .comment-edit textarea{width:100%;box-sizing:border-box;min-height:66px;font-size:16px;border:1px solid #d5d8e0;border-radius:8px;padding:8px;background:transparent;color:inherit}' +
    '#dcapp-m .comment-edit div{display:flex;justify-content:flex-end;gap:8px;margin-top:6px}#dcapp-m .comment-edit button{border:1px solid #c9ccd6;border-radius:8px;background:transparent;color:inherit;font-size:14px;padding:6px 14px}' +
    // 사진 번호·이미지 댓글: 디시 PC가 사진마다 만든 번호·토글·댓글 상자는 데이터로만 쓰고 숨김 (앱은 모바일 디시와 같은 모양을 새로 그림)
    '#dcapp-m .thum-txtin .imgwrap>.num.img,#dcapp-m .thum-txtin .imgwrap>.sunseon,#dcapp-m .thum-txtin .imgwrap>#dcimg_num_tip,#dcapp-m .thum-txtin .imgwrap>.btn_imgcmt,#dcapp-m .thum-txtin .imgwrap>.btn_imgcmtopen,#dcapp-m .thum-txtin .img_area>.img_comment,#dcapp-m .thum-txtin .img_area>.img_comment_preview,#dcapp-m .thum-txtin .img_area>.img_comment_list{display:none!important}' +
    '#dcapp-m .thum-txtin .img_area{margin:0}#dcapp-m .thum-txtin .imgwrap{position:relative;display:inline-block;max-width:100%;vertical-align:top}' +
    // 미리보기 카드: 말풍선 아이콘은 마지막 줄(li) 기준이 아니라 카드 기준 우측 끝에 (분할 화면·세로 컨트롤바에서 줄 폭이 달라져도 붕 뜨지 않게) · ㄴ 표시는 줄 첫 글자 높이에 맞춤
    '#dcapp-m .thum-txtin .img-comment .preview{position:relative;box-sizing:border-box;overflow:hidden}' +
    '#dcapp-m .thum-txtin .img-comment .preview .all-comment-lst .comment{position:relative;box-sizing:border-box;width:100%;margin-right:0}' +
    '#dcapp-m .thum-txtin .img-comment .preview .all-comment-lst .comment:last-of-type::after{display:none!important}' +
    '#dcapp-m .thum-txtin .img-comment .preview .all-comment-lst .comment:last-of-type{padding-right:28px!important}' +
    '#dcapp-m .thum-txtin .img-comment .preview::after{content:"";position:absolute;right:5px;bottom:4px;width:16px;height:17px;background:url(https://nstatic.dcinside.com/dc/m/img/sp/sp_icon.png?0624) no-repeat -29px -39px/200px auto;pointer-events:none}' +
    '#dcapp-m .thum-txtin .img-comment .preview .all-comment-lst .comment::before{top:50%!important;margin-top:-4px}' +
    '#dcapp-m .thum-txtin .img-comment .comment-write-btm{padding:8px 12px 10px}#dcapp-m .thum-txtin .img-comment .comment-write .who{display:flex;gap:6px;margin-bottom:6px}#dcapp-m .thum-txtin .img-comment .comment-write .who input{flex:1;min-width:0;height:32px;font-size:16px}' +
    '#dcapp-m .thum-txtin .img-comment .code{display:flex;align-items:center;gap:8px;margin:0 0 6px}#dcapp-m .thum-txtin .img-comment .code img{width:110px;height:32px;background:#fff}#dcapp-m .thum-txtin .img-comment .code input{flex:1;min-width:0;height:32px;font-size:16px}' +
    '#dcapp-m .thum-txtin .img-comment .btm-wrt-btns{position:static!important;height:auto!important;margin:0!important}#dcapp-m .thum-txtin .img-comment .btm-wrt-btns .rt{display:flex;justify-content:flex-end;margin-top:6px;position:static!important}' +
    // 사진 번호: 디시 원본의 파란 테두리 사각형 대신 반투명 둥근 캡슐 (우하단 '댓글' 버튼과 같은 계열)
    '#dcapp-m .thum-txtin .imgwrap>.num:not(.img){position:absolute!important;top:8px!important;right:8px!important;left:auto!important;min-width:24px!important;height:24px!important;line-height:24px!important;padding:0 9px!important;box-sizing:border-box!important;border:0!important;border-radius:12px!important;background:rgba(0,0,0,.55)!important;color:#fff!important;font-size:12px!important;font-weight:600!important;text-align:center!important;pointer-events:none}' +
    'html.darkmode #dcapp-m .thum-txtin .imgwrap>.num:not(.img){background:rgba(255,255,255,.22)!important;color:#f2f2f7!important}' +
    // 사진 숨기기(이미지 불러오기 버튼)가 떠 있는 칸: 번호·안내 말풍선·댓글 버튼은 숨기고(사진이 오면 다시 보임) 칸은 전체 폭으로
    '#dcapp-m .thum-txtin .imgwrap:has(.dcapp-defer-img){display:block}#dcapp-m .thum-txtin .imgwrap:has(.dcapp-defer-img)>.num,#dcapp-m .thum-txtin .imgwrap:has(.dcapp-defer-img)>.tip_box2,#dcapp-m .thum-txtin .imgwrap:has(.dcapp-defer-img)>.btn-imgcomment{display:none!important}' +
    // 원본 첨부파일 목록 (PC에만 있는 영역: 모바일 디시에는 없음)
    '#dcapp-m .dcm-attach{margin:8px 12px 2px;border:1px solid #e3e5ee;border-radius:9px;background:#fff;overflow:hidden}' +
    'html.darkmode #dcapp-m .dcm-attach{background:#1c1c1e;border-color:#2c2c2e}' +
    '#dcapp-m .dcm-attach-tit{display:flex;align-items:center;gap:5px;width:100%;box-sizing:border-box;height:32px;padding:0 10px;border:0;background:transparent;color:#222;font-size:12px;line-height:1.3;font-weight:600;text-align:left}' +
    'html.darkmode #dcapp-m .dcm-attach-tit{color:#e5e5ea}' +
    '#dcapp-m .dcm-attach-tit .ct{display:inline-flex;align-items:center;justify-content:center;box-sizing:border-box;min-width:16px;height:16px;padding:0 4px;border-radius:8px;background:rgba(59,72,144,.1);color:#3b4890;font-size:11px;font-weight:700}' +
    'html.darkmode #dcapp-m .dcm-attach-tit .ct{background:rgba(169,180,240,.16);color:#a9b4f0}' +
    '#dcapp-m .dcm-attach-tit .arw{margin-left:auto;color:#8a8f99;font-size:10px}' +
    '#dcapp-m .dcm-attach-lst{display:none;margin:0;padding:0;list-style:none;border-top:1px solid #eef0f6;max-height:200px;overflow-y:auto}' +
    'html.darkmode #dcapp-m .dcm-attach-lst{border-top-color:#2c2c2e}' +
    '#dcapp-m .dcm-attach.open .dcm-attach-lst{display:block}' +
    '#dcapp-m .dcm-attach-lst li+li{border-top:1px solid #f1f2f7}html.darkmode #dcapp-m .dcm-attach-lst li+li{border-top-color:#2c2c2e}' +
    '#dcapp-m .dcm-attach-lst a{display:block;padding:7px 10px;color:#3b4890;font-size:12px;line-height:1.4;overflow-wrap:anywhere;text-decoration:none}' +
    'html.darkmode #dcapp-m .dcm-attach-lst a{color:#a9b4f0}' +
    '#dcapp-m img.icon_event:not([src*="/bestcon"]){height:16px;width:16px;margin-left:3px;vertical-align:top}#dcapp-m .ginfo-area img.icon_event,#dcapp-m .gall-detail-lst .ginfo img.icon_event{margin-left:3px;vertical-align:top}' +
    '#dcapp-m .thum-txtin iframe{max-width:100%!important}#dcapp-m .thum-txtin *{max-width:100%}#dcapp-m .dcapp-src-heads{display:none!important}' +
    'html.dcapp-nc.dcapp-pin #dcapp-m .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm){height:0!important;min-height:0!important;padding:0!important;margin:0!important;border:0!important;background:none!important}' +
    'html.dcapp-pin #dcapp-m .comment-write-btm:not([id^="img_comment_write_div"]):not(.dcm-reply-btm)::after{content:none!important;display:none!important}' +
    // 모바일 CSS가 고닉(뒤에 아이콘·아이디)의 닉네임을 75px에서 '…'으로 자름 → 화면 폭의 절반까지
    '#dcapp-m .gallview-tit-box .btm .ginfo-area .nick{max-width:50vw!important}' +
    '#dcapp-m .dcm-cpage:empty{display:none!important;height:0!important;padding:0!important;margin:0!important}' +
    // 댓글 쪽 번호(PC 댓글을 옮긴 1 2 3 …): 디시 모바일 페이지 칸의 font-size:0을 물려받아 숫자가 안 보였음
    '#dcapp-m .dcm-cpage{height:auto!important;overflow:visible!important}' +
    '#dcapp-m .dcm-cpage a,#dcapp-m .dcm-cpage strong{display:inline-flex!important;align-items:center;justify-content:center;box-sizing:border-box;min-width:36px;width:auto!important;height:36px!important;margin:0!important;padding:0 8px!important;border-radius:18px;background:rgba(120,120,128,.12);color:#222!important;font-size:14px!important;font-weight:600;line-height:1!important}' +
    '#dcapp-m .dcm-cpage strong{background:#3b4890;color:#fff!important}' +
    'html.darkmode #dcapp-m .dcm-cpage a{background:rgba(120,120,128,.28);color:#eee!important}' +
    '#dcapp-m .all-comment{padding-bottom:0!important;margin-bottom:0!important}' +
    '#dcapp-m .brick-wid>section.grid:last-of-type{margin-bottom:0!important;padding-bottom:0!important}' +
    '#dcapp-m .all-comment-lst li.comment-add{background:#f7f8fa!important}' +
    'html.darkmode #dcapp-m .all-comment-lst li.comment-add{background:#232326!important}' +
    '#dcapp-m .dcm-adj{border-top:1px solid #e3e5ee;margin:0;padding:0;background:#fff}' +
    'html.darkmode #dcapp-m .dcm-adj{border-top-color:#2c2c2e;background:#1c1c1e}' +
    '#dcapp-m .dcm-adj a.dcm-adj-row{display:flex;align-items:center;gap:10px;padding:11px 14px;border-bottom:1px solid #eceef4;text-decoration:none;color:#222;font-size:14px}' +
    'html.darkmode #dcapp-m .dcm-adj a.dcm-adj-row{border-bottom-color:#2c2c2e;color:#e5e5ea}' +
    '#dcapp-m .dcm-adj .dcm-adj-lbl{flex:0 0 auto;font-size:12px;font-weight:700;color:#6b7280}' +
    '#dcapp-m .dcm-adj .dcm-adj-tit{flex:1 1 auto;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}' +
    '#dcapp-m .dcm-adj:empty,html.dcapp-split-detail #dcapp-m .dcm-post-list{display:none!important}' +
    '#dcapp-m .dcm-post-list{display:flow-root;background:#fff}' +
    '#dcapp-m .dcm-post-list .dcm-more-btn{display:block;box-sizing:border-box;width:calc(100% - 28px);margin:10px 14px 12px;border:0;padding:11px 0;text-align:center;border-radius:10px;background:#f2f4f8;color:#3b4890;font-size:14px;font-weight:600;line-height:22px}' +
    'html.darkmode #dcapp-m .dcm-post-list{background:#1c1c1e}' +
    'html.darkmode #dcapp-m .dcm-post-list .dcm-more-btn{background:#2c2c2e;color:#a9b4f0}' +
    // 글자콘: PC 스타일 없이도 디시 모바일처럼 네모 상자로 (글자 크기는 디시 함수가 상자에 맞춤)
    '#dcapp-m .all-comment-lst .coment_dccon_txt{display:flex!important;align-items:center;justify-content:center;width:150px!important;height:150px!important;box-sizing:border-box;padding:12px;margin:6px 0 2px;border-radius:12px;overflow:hidden;text-align:center;font-weight:700;line-height:1.25}' +
    '#dcapp-m .all-comment-lst .coment_dccon_txt .txtcon_txt{width:100%;margin:0;white-space:pre-line;word-break:break-all;font-size:24px}' +
    '#dcapp-m .all-comment-lst .double_txtcon{display:flex;gap:4px}' +
    // 글쓴이 댓글 색: 대댓글의 회색 바탕보다 우선
    '#dcapp-m .all-comment-lst li.comment.on,#dcapp-m .all-comment-lst li.comment-add.on{background-color:#eaf1ff!important}' +
    'html.darkmode #dcapp-m .all-comment-lst li.comment.on,html.darkmode #dcapp-m .all-comment-lst li.comment-add.on{background-color:#232b45!important}' +
    '#dcapp-m .all-comment-lst .ginfo-area>.dcm-author{flex:none;align-self:center;margin-right:4px;padding:0 4px;border-radius:4px;font-size:11px;font-weight:600;line-height:16px;white-space:nowrap;color:#304681;background:#d6e2ff}' +
    'html.darkmode #dcapp-m .all-comment-lst .ginfo-area>.dcm-author{color:#e1e9ff;background:#394d7c}' +
    '#dcapp-m .dcm-more-wrap{position:absolute;top:10px;right:8px;z-index:5}' +
    '#dcapp-m .dcm-cmt-more-btn{display:block;width:30px;height:28px;border:0;border-radius:14px;background:transparent;color:#8e8e93;font-size:18px;line-height:28px;text-align:center;padding:0}' +
    '#dcapp-m .dcm-cmt-more-btn:active{background:rgba(142,142,147,.16)}' +
    '#dcapp-m .dcm-more-pop{display:none;position:absolute;top:30px;right:0;min-width:86px;background:#fff;border:1px solid #e3e5ee;border-radius:10px;box-shadow:0 6px 18px rgba(0,0,0,.14);overflow:hidden;z-index:20}' +
    'html.darkmode #dcapp-m .dcm-more-pop{background:#2c2c2e;border-color:#3a3a3c;box-shadow:0 6px 18px rgba(0,0,0,.45)}' +
    '#dcapp-m .dcm-more-wrap.open .dcm-more-pop{display:block}' +
    '#dcapp-m .dcm-more-item{display:block;width:100%;padding:10px 14px;border:0;background:transparent;color:#222;font-size:14px;font-weight:500;text-align:left;box-sizing:border-box}' +
    'html.darkmode #dcapp-m .dcm-more-item{color:#f2f2f7}' +
    '#dcapp-m .dcm-more-item+.dcm-more-item{border-top:1px solid #eceef4}' +
    'html.darkmode #dcapp-m .dcm-more-item+.dcm-more-item{border-top-color:#3a3a3c}' +
    '#dcapp-m .dcm-more-item.dcm-more-del{color:#ff3b30!important}' +
    // 메뉴 글자만: 모바일·디시 스타일의 아이콘이 붙지 않게, 가운데 정렬
    '#dcapp-m .dcm-more-item{margin:0!important;font-size:14px!important;padding:10px 14px!important;text-align:center!important;text-indent:0!important;background-image:none!important;line-height:1.3!important;white-space:nowrap}#dcapp-m .dcm-more-item::before,#dcapp-m .dcm-more-item::after{content:none!important;display:none!important}';
  function styleUp() {
    document.querySelectorAll('link[rel="stylesheet"],style').forEach(function (s) {
      if (s.getAttribute('data-dcapp-m') || /^dcapp/.test(s.id || '')) return;
      if (/nstatic\.dcinside\.com\/dc\/m\//.test(s.href || '')) return;
      s.disabled = true; if (s.sheet) s.sheet.disabled = true;
    });
  }
  var cssWait = [];     // 모바일 CSS가 도착하기 전에 덮개를 걷으면 꾸밈 없는 화면이 비침
  ['reset', 'common', 'contents', 'popup', 'minor', 'dark', 'font'].forEach(function (n) {
    var l = el('link'); l.rel = 'stylesheet'; l.href = 'https://nstatic.dcinside.com/dc/m/css/' + n + '.css';
    l.setAttribute('data-dcapp-m', '1');
    cssWait.push(new Promise(function (done) { l.addEventListener('load', done); l.addEventListener('error', done); }));
    document.head.appendChild(l);
  });
  document.head.appendChild(own);
  var mq = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;
  function paintDark() {
    var d = !!(mq && mq.matches);
    document.documentElement.classList.toggle('darkmode', d);
    document.body.classList.toggle('darkmode', d);
  }
  paintDark();
  if (mq && mq.addEventListener) mq.addEventListener('change', paintDark);

  // ---------- 글 목록 줄 ----------
  var ICON = { icon_pic: 'img', icon_txt: 'txt', icon_recomimg: 'recoimg', icon_recomtxt: 'recotxt', icon_movie: 'play', icon_recomovie: 'play', icon_btimebest: 'recoimg' };
  // 닉네임 뒤 아이콘: PC는 사람마다 그림 파일 하나(파일 이름이 종류) → 모바일 디시와 같은 모양으로.
  // 고닉·반고닉(신규 new)·매니저·부매니저는 sp-nick 스프라이트, 갤러콘(bestcon)·NFT·행사 아이콘 등 나머지는 그림 그대로
  function nickIcon(img) {
    var src = img.getAttribute('src') || '';
    if (!src) return '';      // src가 없는 img는 아이콘이 아님 (빈 src면 페이지 주소를 이미지로 요청하는 깨진 아이콘이 됨)
    var file = src.split('?')[0].split('/').pop();
    var m = file.match(/^(fix_)?(sub_manager|manager|new)?nik\.gif$/);
    if (m) {
      var kind = m[1] ? 'gonick' : 'nogonick';
      var cls = m[2] === 'sub_manager' ? 'sub-' + kind : (m[2] === 'manager' ? 'm-' + kind : kind + (m[2] === 'new' ? ' new' : ''));
      return '<span class="sp-nick ' + cls + '"></span>';
    }
    var url = new URL(src, location.href).href.replace(/\/dc\/w\/images\/(bestcon[\w-]*\.png)/, '/dc/m/img/$1');
    return '<img class="icon_event" height="16px" src="' + esc(url) + '">';
  }
  function writerParts(w) {
    if (!w) return { nick: '', uid: '', ip: '', icon: '' };
    var nick = w.getAttribute('data-nick') || w.getAttribute('user_name') || '', uid = w.getAttribute('data-uid') || '', ip = w.getAttribute('data-ip') || '';
    var imgs = w.querySelectorAll('a.writer_nikcon img');
    if (!imgs.length) imgs = w.querySelectorAll('img[src*="nik"], img[src*="nick"], img[src*="con"]');
    var icon = Array.prototype.map.call(imgs, nickIcon).join('');
    if (!icon && uid) icon = '<span class="sp-nick gonick"></span>';
    // 익명 갤러리: 디시가 화면에 보이는 '퓨붕이1'·'글쓴 퓨붕이'를 그대로
    var an = w.querySelector('.nickname.an');
    if (an && !uid && !ip && an.textContent.trim()) nick = an.textContent.trim();
    return { nick: nick, uid: uid, ip: ip, icon: icon };
  }
  // 모바일 목록처럼 오늘 글은 시:분, 지난 글은 yy.mm.dd
  function rowDate(td) {
    var short = t(td), full = (td && td.getAttribute('title') || '').match(/^\d{2}(\d{2})-(\d{2})-(\d{2})/);
    return /:/.test(short) || !full ? short : full[1] + '.' + full[2] + '.' + full[3];
  }
  function isNotice(tr) { return t(tr.querySelector('td.gall_num')) === '공지' || tr.getAttribute('data-type') === 'icon_notice'; }
  // 모바일 일반 목록에는 공지·뉴스 줄이 섞이지 않는다 (공지 탭에서만 보임)
  function inMainList(tr) { return params.get('exception_mode') === 'notice' || (!isNotice(tr) && tr.getAttribute('data-type') !== 'icon_fnews'); }
  function rowLi(tr) {
    var a = tr.querySelector('td.gall_tit a');
    var n = tr.querySelector('td.gall_num');
    var notice = isNotice(tr);
    if (!a || !n || (!/^\d+$/.test(n.textContent.trim()) && !(notice && params.get('exception_mode') === 'notice'))) return null;
    var w = writerParts(tr.querySelector('.gall_writer'));
    // 긴 말머리는 잘린 글자(🍎iO) 뒤에 숨은 전체 이름(p.subject_inner)이 따로 있음 → 그것을 씀 (말머리 필터가 이름으로 고름)
    var subCell = tr.querySelector('td.gall_subject');
    var sub = notice ? '공지' : t((subCell && subCell.querySelector('.subject_inner')) || subCell);
    var title = a.cloneNode(true); title.querySelectorAll('em').forEach(function (e) { if (/icon_/.test(e.className)) e.remove(); });
    var href = new URL(a.getAttribute('href'), location.href).href;
    var li = el('li');
    li.setAttribute('data-no', tr.getAttribute('data-no') || n.textContent.trim());
    if (sub) li.setAttribute('data-head', sub);      // 화면에서는 '일반'을 생략해도 말머리 필터는 알아야 함
    var nickHTML = '<span style="display:inline-block;vertical-align:top;max-width:110px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">' + esc(w.nick) + '</span>' + (w.ip ? '(' + esc(w.ip) + ')' : (w.icon || ''));
    li.innerHTML = '<div class="gall-detail-lnktb"><a href="' + esc(href) + '" class="lt"><span class="subject-add"><span class="sp-lst sp-lst-' + (ICON[tr.getAttribute('data-type')] || 'txt') + '">이미지</span>' +
      '<span class="subjectin">' + esc(t(title)) + '</span><div class="icon-append"></div></span><ul class="ginfo">' + (sub && sub !== '일반' ? '<li>' + esc(sub) + '</li>' : '') +
      '<li class="list-nick">' + nickHTML + '</li><li>' + esc(rowDate(tr.querySelector('td.gall_date'))) + '</li><li>조회 ' + num(tr.querySelector('td.gall_count')) + '</li>' +
      '<li>추천 <span>' + num(tr.querySelector('td.gall_recommend')) + '</span></li></ul></a>' +
      '<a href="' + esc(href) + '#focus_cmt" class="rt"><span class="ct">' + num(tr.querySelector('.reply_num')) + '</span></a></div>' +
      '<span style="display:none" class="blockInfo" data-name="' + esc(w.nick) + '" data-info="' + esc(w.uid || w.ip) + '"></span>';
    return li;
  }
  function listUL(rows, id) {
    var ul = el('ul', 'gall-detail-lst');
    if (id) ul.id = id;
    rows.filter(inMainList).forEach(function (tr) { var li = rowLi(tr); if (li) ul.appendChild(li); });
    return ul;
  }
  function pcRows(doc) {
    return Array.prototype.filter.call(doc.querySelectorAll('table.gall_list tbody tr.ub-content'), function (tr) {
      if (tr.closest('#kakao_search')) return false;
      // 추천 수가 아닌 PC의 일반 글 아이콘만 제외. 새 유형이나 특수 아이콘은 그대로 둔다.
      return params.get('exception_mode') !== 'recommend' ||
        !/^(icon_txt|icon_pic|icon_movie)$/.test(tr.getAttribute('data-type'));
    });
  }
  function filteredListURL(head, recommend) {
    var u = new URL(listURL);
    if (recommend) u.searchParams.set('exception_mode', 'recommend');
    if (head) {
      u.searchParams.set('search_head', head);
      u.searchParams.set('headid', head);
    }
    ['s_type', 's_keyword'].forEach(function (k) {
      if (params.has(k)) u.searchParams.set(k, params.get(k));
    });
    return esc(u.href);
  }
  function searchPageURL(href) {
    var u = new URL(href, location.href);
    ['id', 's_type', 's_keyword', 'exception_mode', 'search_head', 'headid'].forEach(function (k) {
      if (params.has(k)) u.searchParams.set(k, params.get(k));
    });
    return u.href;
  }

  // ---------- 골격 ----------
  var cont = el('div', 'container'), wrap = el('div', 'sec-wrap-sub'), wid = el('div', 'brick-wid');
  root.appendChild(cont); cont.appendChild(wrap); wrap.appendChild(wid);
  function section(cls) { var s = el('section', cls || 'grid'); wid.appendChild(s); return s; }
  var gname = t(document.querySelector('.page_head h2 a')).replace(/\s*(마이너|미니|인물)?\s*갤러리.*$/, '') || gid;
  var top = section('grid gall-tit-group'); top.id = 'viewtop';
  top.innerHTML = '<div class="gall-tit-box"><h3 class="gall-tit"><a href="' + listURL + '" class="gall-tit-lnk">' + esc(gname) + '</a></h3><div class="rt"><div class="gall-lnk-box"><a class="btn-write lnk" href="' + writeURL + '">글쓰기</a></div></div></div>';

  // 갤러리 이름 줄: 원본 DCApp처럼 '디시 상단 숨기기'(기본 켬)면 숨김 (앱 상단바에 이름이 있음)
  if ((window.__DCAPP_CONFIG__ || {}).hideHeader !== false) top.classList.add('dcapp-hide');
  var page = parseInt(params.get('page'), 10) || 1;

  function buildList(parent, rows, withMore) {
    var notices = rows.filter(isNotice);
    if (withMore && notices.length) {
      var nl = el('ul', 'detail-top-lst'); nl.id = 'notice_list';
      notices.forEach(function (tr) {
        var a = tr.querySelector('td.gall_tit a'); if (!a) return;
        nl.appendChild(el('li', '', '<div class="detail-top-lnk"><a href="' + esc(new URL(a.getAttribute('href'), location.href).href) + '" class="lt"><span class="round ntc-line-orange">공지</span> ' + esc(t(a)) + '</a></div>'));
      });
      parent.appendChild(nl);
    }
    parent.appendChild(listUL(rows));
  }

  if (isList) {
    // PC 원본은 미러 뒤에 숨겨지므로 화면 크기 대신 실제 탭과 같은 갤러리의 목적지를 확인.
    var rankSelector = '.array_tab button[data-url], .array_tab a[href], button.our_rank_tab, a.our_rank_tab';
    var lastRank;
    function reportRank(force) {
      var present = Array.prototype.some.call(document.querySelectorAll(rankSelector), function (tab) {
        if (tab.closest('#dcapp-m, [hidden], [aria-hidden="true"]') || tab.disabled || tab.style.display === 'none') return false;
        var raw = tab.getAttribute('data-url') || tab.getAttribute('href');
        if (!raw) return false;
        try {
          var dest = new URL(raw, location.href);
          return dest.origin === location.origin && dest.pathname.replace(/\/$/, '') === location.pathname.replace(/\/$/, '') &&
            dest.searchParams.get('id') === gid && dest.searchParams.get('our_rank') === '1';
        } catch (e) { return false; }
      });
      if (!force && present === lastRank) return;
      lastRank = present;
      try { window.webkit.messageHandlers.dcapp.postMessage({type:'galleryRank', page:location.href, present:present}); } catch (e) {}
    }
    reportRank(true);
    window.addEventListener('pageshow', function () { reportRank(true); });
    var rankTabs = document.querySelector('.list_array_option') || document.querySelector('.array_tab');
    if (rankTabs) {
      var rankObserver = new MutationObserver(function () { reportRank(false); });
      rankObserver.observe(rankTabs, {
        childList:true, subtree:true, attributes:true,
        attributeFilter:['data-url','href','hidden','aria-hidden','disabled','class','style']
      });
      if (rankTabs.parentElement) rankObserver.observe(rankTabs.parentElement, {childList:true});
    }
    var tabs = section('gall-lst-group grid');
    var rec = params.get('exception_mode') === 'recommend', ntc = params.get('exception_mode') === 'notice';
    var activeHead = params.get('search_head') || params.get('headid');
    tabs.innerHTML = '<div class="tab-basic"><ul class="tab-lst"><li class="' + (!rec && !ntc ? 'on' : '') + '"><a href="' + filteredListURL(activeHead, false) + '">전체</a></li><li class="' + (rec ? 'on' : '') + '"><a href="' + filteredListURL(activeHead, true) + '">개념글</a></li><li class="' + (ntc ? 'on' : '') + '"><a href="' + listURL + '&exception_mode=notice">공지</a></li></ul></div>';
    // 말머리: 앱의 말머리 알약 줄(buildHeadBar)이 읽는 모양으로 (주소의 headid를 디시 PC의 search_head로 함께 넣음)
    var heads = document.querySelectorAll('.center_box [onclick*="listSearchHead"], .subject_morelist [onclick*="listSearchHead"]');
    if (heads.length) {
      var seen = {}, html = '<li><a href="' + listURL + '">전체</a></li>';
      Array.prototype.forEach.call(heads, function (a) {
        var m = (a.getAttribute('onclick') || '').match(/listSearchHead\((\d+)\)/), name = t(a);
        if (!m || seen[name]) return; seen[name] = 1;
        html += '<li><a href="' + filteredListURL(m[1], rec) + '">' + esc(name) + '</a></li>';
      });
      tabs.appendChild(el('ul', 'dcapp-src-heads', html));
    }
    var body = section('grid');
    if (heads.length) body.style.marginTop = '0';   // 말머리 줄 바로 아래에 목록 (모바일과 같음)
    buildList(body, pcRows(document), !rec);
    var saved = Array.prototype.map.call(body.querySelectorAll('ul.gall-detail-lst'), function (u) { return u.outerHTML; });
    var more = el('a', 'onemore', '<span class="sp-arrow arrow-down-lg">더보기</span>'); more.id = 'listMore'; more.href = 'javascript:list_more();';
    body.appendChild(more);
    var pg = section('gall-lst-group grid');
    var start = Math.floor((page - 1) / 10) * 10 + 1, u = new URL(location.href), links = '';
    function pu(n) { u.searchParams.set('page', n); return esc(u.toString()); }
    for (var i = start; i < start + 10; i++) links += '<a href="' + pu(i) + '">' + (i === page ? '<strong>' + i + '</strong>' : i) + '</a> ';
    pg.innerHTML = '<div class="paging alg-full add-btn" id="pagination_div"><a href="' + pu(Math.max(1, page - 1)) + '" class="prev"><span class="blind">이전</span></a> <span class="paging-inner">' + links + '</span><a href="' + pu(page + 1) + '" class="next"><span class="blind">다음</span></a></div>';
    var busy = false, next = page, ended = false;
    // 검색 결과: 구간마다 페이지 수가 달라 번호를 지어내지 않고 디시의 갤러리 검색 페이지 칸을 그대로 옮김.
    // javascript: 링크가 있는 칸은 여러 갤러리를 뒤지는 통합검색 칸이라 제외
    var searchLast = Infinity;
    if (params.get('s_keyword')) {
      var real = Array.prototype.filter.call(document.querySelectorAll('.bottom_paging_box'), function (b) {
        // 결과가 0건인 구간에는 쪽 번호(em) 없이 '이전/다음 검색' 링크만 있음
        return b.querySelector('em, a.search_prev, a.search_next') && !b.querySelector('a[href^="javascript:"]') && !(b.closest && b.closest('#kakao_search'));
      })[0];
      var em = real && real.querySelector('em');
      var cur = em ? parseInt(t(em), 10) || page : page, inner = '', extra = '', max = cur;
      if (!em) inner = '<a href="' + pu(cur) + '"><strong>' + cur + '</strong></a> ';
      var abs = function (a) { return esc(searchPageURL(a.getAttribute('href'))); };
      Array.prototype.forEach.call(real ? real.children : [], function (c) {
        var n = /^\d+$/.test(t(c)) ? parseInt(t(c), 10) : 0;
        if (c.tagName === 'EM') inner += '<a href="' + pu(cur) + '"><strong>' + cur + '</strong></a> ';
        else if (c.tagName === 'A' && n) { inner += '<a href="' + abs(c) + '">' + n + '</a> '; max = Math.max(max, n); }
      });
      var more10 = real && real.querySelector('a.page_next'), sp = real && real.querySelector('a.search_prev'), sn = real && real.querySelector('a.search_next');
      if (!more10) searchLast = max;
      if (cur > 1) extra += '<a href="' + pu(cur - 1) + '" class="prev"><span class="blind">이전</span></a> ';
      if (more10) extra += '<a href="' + pu(cur + 1) + '" class="next"><span class="blind">다음</span></a> ';
      if (sp) extra += '<a href="' + abs(sp) + '" class="search-prev"></a> ';
      if (sn) extra += '<a href="' + abs(sn) + '" class="search-next"></a> ';
      pg.innerHTML = '<div class="paging alg-full add-btn" id="pagination_div"><span class="paging-inner">' + inner + '</span>' + extra + '</div>';
      if (page >= searchLast) { ended = true; more.style.display = 'none'; }
    }
    // 아래로 더 당기면(앱의 자동 더보기) 디시처럼 <ul id="listthumN">으로 다음 쪽을 이어 붙임
    window.list_more = function () {
      if (busy || ended || next >= searchLast) return;
      busy = true;
      var v = new URL(location.href); v.searchParams.set('page', String(next + 1)); v.hash = '';
      fetch(v.toString(), { credentials: 'include' }).then(function (r) {
        if (!r.ok) throw new Error(r.status);
        var actual = new URL(r.url);
        if (actual.origin !== v.origin || ['id', 'page', 'exception_mode', 'search_head', 's_keyword', 's_type', 's_pos'].some(function (k) {
          return (actual.searchParams.get(k) || '') !== (v.searchParams.get(k) || '');
        })) throw new Error('목록 조건 변경');
        return r.text();
      }).then(function (html) {
        var doc = new DOMParser().parseFromString(html, 'text/html');
        var have = {}; root.querySelectorAll('li[data-no]').forEach(function (li) { have[li.getAttribute('data-no')] = 1; });
        var rows = pcRows(doc).filter(function (tr) { return !have[tr.getAttribute('data-no')] && /^\d+$/.test(t(tr.querySelector('td.gall_num'))); });
        next += 1;
        if (!rows.length) { ended = true; more.style.display = 'none'; return; }
        var added = listUL(rows, 'listthum' + next);
        saved.push(added.outerHTML);      // 앱 스크립트가 손대기 전의 모양을 보관 (뒤로 왔을 때 그대로 되살림)
        body.insertBefore(added, more);
      }).catch(function () {}).then(function () { setTimeout(function () { busy = false; }, 2500); });
    };
    // 내가 쓴 글이 등록됨 → 화면을 다시 불러오지 않고 새 글만 목록 맨 앞에 끼워 넣음 (보던 글은 그 자리에 그대로)
    window.__dcappRefreshList = function (stillCurrent) {
      if (page !== 1 || params.get('s_keyword') || params.get('exception_mode')) return Promise.resolve(0);
      return fetch(location.href, { credentials: 'include', cache: 'no-store' }).then(function (r) { if (!r.ok) throw new Error(r.status); return r.text(); }).then(function (html) {
        if (stillCurrent && !stillCurrent()) return 0;
        var doc = new DOMParser().parseFromString(html, 'text/html');
        var max = 0;
        root.querySelectorAll('li[data-no]').forEach(function (li) { max = Math.max(max, Number(li.getAttribute('data-no')) || 0); });
        var rows = pcRows(doc).filter(function (tr) { var v = t(tr.querySelector('td.gall_num')); return /^\d+$/.test(v) && Number(v) > max; });
        var list = body.querySelector('ul.gall-detail-lst'), first = list && list.querySelector('li[data-no]');
        if (!rows.length || !first) return 0;
        var lis = Array.prototype.slice.call(listUL(rows).children);
        if (!lis.length) return 0;
        var anchor = Array.prototype.filter.call(body.querySelectorAll('li[data-no]'), function (li) { return li.offsetHeight > 0 && li.getBoundingClientRect().bottom > 60; })[0];
        var before = anchor ? anchor.getBoundingClientRect().top : 0, atTop = window.scrollY < 10;
        if (saved[0]) { var add = lis.map(function (li) { return li.outerHTML; }).join(''); saved[0] = saved[0].replace(/^(<ul[^>]*>)/, function (u) { return u + add; }); }
        lis.forEach(function (li) { list.insertBefore(li, first); });
        // 맨 위를 보고 있었으면 새 글이 바로 보이게 두고, 아니면 보던 글이 움직이지 않게 내려감
        if (anchor && !atTop) window.scrollBy(0, anchor.getBoundingClientRect().top - before);
        return lis.length;
      }).catch(function () { return 0; });
    };
    // 새 알림이 온 글: 화면은 그대로 두고 그 줄의 댓글 수·조회·추천만 새로 받고 잠깐 강조
    function markAlarmRow(li, rgb) {
      if (!document.getElementById('dcapp-alarm-css')) {
        var css = el('style');
        css.id = 'dcapp-alarm-css';
        css.textContent = 'ul.gall-detail-lst > li.dcapp-alarm-fade{transition:background-color .8s,box-shadow .8s}' +
          'html ul.gall-detail-lst > li.dcapp-alarm-hl{background-color:rgba(var(--dcapp-alarm-rgb),.13)!important;box-shadow:inset 4px 0 0 rgb(var(--dcapp-alarm-rgb))!important}' +
          'html.darkmode ul.gall-detail-lst > li.dcapp-alarm-hl{background-color:rgba(var(--dcapp-alarm-rgb),.24)!important}' +
          'html ul.gall-detail-lst > li.dcapp-alarm-hl .rt{background-color:transparent!important}';
        document.head.appendChild(css);
      }
      clearTimeout(li.dcappAlarmTimer);
      li.style.setProperty('--dcapp-alarm-rgb', rgb);
      li.classList.add('dcapp-alarm-fade', 'dcapp-alarm-hl');
      function clear() {
        clearTimeout(li.dcappAlarmTimer);
        li.classList.remove('dcapp-alarm-hl');
        li.dcappAlarmTimer = setTimeout(function () { li.classList.remove('dcapp-alarm-fade'); }, 900);
      }
      li.addEventListener('click', clear, { once: true, capture: true });
      li.dcappAlarmTimer = setTimeout(clear, 8000);
    }
    function copyCounts(from, to) {
      var a = from.querySelector('.ct'), b = to.querySelector('.ct');
      if (a && b) b.textContent = a.textContent;
      ['조회 ', '추천 '].forEach(function (label) {
        function find(li) { return Array.prototype.filter.call(li.querySelectorAll('ul.ginfo > li'), function (x) { return x.textContent.indexOf(label) === 0; })[0]; }
        var x = find(from), y = find(to);
        if (x && y) y.innerHTML = x.innerHTML;
      });
    }
    window.__dcappAlarmRows = function (nos, rgb, gallery) {
      // 글 하단에도 같은 목록 행이 있다. 최초 목록 문서와 패널이 유지되는 동안에만 반영한다.
      var startURL = location.href;
      var key = (galType === 'mini' ? 'mi$' : galType === 'person' ? 'pr$' : '') + gid;
      function stillCurrent() {
        return gallery === key && body.isConnected && location.href === startURL &&
          !document.documentElement.classList.contains('dcapp-split-detail') &&
          /\/board\/lists\/?$/.test(location.pathname) && new URLSearchParams(location.search).get('id') === gid;
      }
      if (!stillCurrent()) return Promise.resolve(0);
      var pages = {};
      nos.forEach(function (no) {
        var li = body.querySelector('ul.gall-detail-lst > li[data-no="' + no + '"]');
        if (!li) return;
        var m = /^listthum(\d+)$/.exec(li.parentNode.id);
        var u = new URL(location.href);
        if (m && Number(m[1]) !== page) u.searchParams.set('page', m[1]);
        u.hash = '';
        (pages[u.href] = pages[u.href] || []).push(li);
      });
      var urls = Object.keys(pages);
      if (!urls.length) return Promise.resolve(0);
      // 새 글이 있으면 먼저 끼워 넣음 (검색·개념글 목록은 __dcappRefreshList가 건너뜀)
      return window.__dcappRefreshList(stillCurrent).then(function () {
        if (!stillCurrent()) return 0;
        return Promise.all(urls.map(function (url) {
          function mark() {
            if (!stillCurrent()) return 0;
            pages[url].forEach(function (li) { markAlarmRow(li, rgb); });
            return pages[url].length;
          }
          return fetch(url, { credentials: 'include', cache: 'no-store' }).then(function (r) { if (!r.ok) throw new Error(r.status); return r.text(); }).then(function (html) {
            if (!stillCurrent()) return 0;
            var fresh = {};
            pcRows(new DOMParser().parseFromString(html, 'text/html')).forEach(function (tr) {
              var row = rowLi(tr);
              if (row) fresh[row.getAttribute('data-no')] = row;
            });
            pages[url].forEach(function (li) { var row = fresh[li.getAttribute('data-no')]; if (row) copyCounts(row, li); });
            return mark();
          }).catch(mark);      // 새로 받지 못해도 어느 글인지는 표시
        }));
      });
    };
    document.body.appendChild(root);

    // ----- 뒤로 왔을 때 보던 위치 -----
    // 페이지 캐시가 남아 있으면 WebKit이 그대로 되살리지만, 버려지면 목록을 새로 불러와 1페이지만 있는 상태에서 위치를 맞추려다 위로 튐.
    // 떠날 때 이어 붙인 목록과 맨 위에 보이던 글을 보관해 두고, '뒤로'로 다시 열린 때에만 되살림
    var backKey = 'dcm-list:' + location.pathname + location.search;
    function rowsOnScreen() { return Array.prototype.filter.call(body.querySelectorAll('ul.gall-detail-lst > li[data-no]'), function (li) { return li.offsetHeight > 0; }); }
    function saveList() {
      var top = rowsOnScreen().find(function (li) { return li.getBoundingClientRect().bottom > 60; });
      try {
        sessionStorage.setItem(backKey, JSON.stringify({ at: Date.now(), y: window.scrollY, next: next, lists: saved.slice(0, 20),
          no: top ? top.getAttribute('data-no') : '', off: top ? top.getBoundingClientRect().top : 0 }));
      } catch (e) {}
    }
    window.addEventListener('pagehide', saveList);
    root.addEventListener('click', function (e) { if (e.target.closest && e.target.closest('a[href]')) saveList(); }, true);
    var nav = performance.getEntriesByType && performance.getEntriesByType('navigation')[0], back = null;
    if (nav && nav.type === 'back_forward') { try { back = JSON.parse(sessionStorage.getItem(backKey) || 'null'); } catch (e) {} }
    if (back && back.lists && back.lists.length && Date.now() - back.at < 30 * 60 * 1000) {
      // 새로 받은 1페이지 대신 보던 목록을 그대로 (그 사이 새 글이 올라와도 줄이 밀리거나 빠지지 않게)
      body.querySelectorAll('ul.gall-detail-lst').forEach(function (u) { u.remove(); });
      var box = el('div');
      box.innerHTML = back.lists.join('');
      Array.prototype.slice.call(box.children).forEach(function (u) { body.insertBefore(u, more); });
      saved = back.lists.slice();
      next = back.next || page;
      var touched = false;
      ['touchstart', 'wheel', 'mousedown', 'keydown'].forEach(function (n) { window.addEventListener(n, function () { touched = true; }, { passive: true, capture: true, once: true }); });
      var restore = function () {
        if (touched) return;
        var li = back.no && body.querySelector('ul.gall-detail-lst > li[data-no="' + back.no + '"]');
        var y = li && li.offsetHeight ? li.getBoundingClientRect().top + window.scrollY - back.off : back.y;
        if (Math.abs(window.scrollY - y) > 1) window.scrollTo(0, y);
      };
      // 모바일 스타일시트·앱 스크립트가 붙으며 높이가 바뀌므로 몇 번 다시 맞춤 (화면을 건드리면 그만)
      document.querySelectorAll('link[data-dcapp-m]').forEach(function (l) { l.addEventListener('load', restore); });
      window.addEventListener('load', restore);
      [0, 120, 350, 700, 1300, 2200].forEach(function (ms) { setTimeout(restore, ms); });
    }
  }

  // ---------- 글 화면 ----------
  var thumbIn = null, cmtUL = null, cmtCountEl = null, lastSig = '';
  function pcNum(sel) { var n = document.querySelector(sel); return n ? num(n) : '0'; }
  function click(sel) { var b = typeof sel === 'string' ? document.querySelector(sel) : sel; if (b) b.click(); return !!b; }
  if (isView) {
    var head = document.querySelector('.gallview_head'), wd = document.querySelector('.write_div');
    if (!head || !wd) return;      // 삭제된 글 등은 PC 화면 그대로
    var w = writerParts(head.querySelector('.gall_writer'));
    var dt = head.querySelector('.gall_date'), date = dt ? (dt.getAttribute('title') || t(dt)) : '';
    date = date.replace(/-/g, '.').replace(/(\d{2}:\d{2}):\d{2}/, '$1');
    var subj = t(head.querySelector('.title_headtext')), title = t(head.querySelector('.title_subject'));
    var gallog = w.uid ? 'https://gallog.dcinside.com/' + w.uid : '';
    var sec = section('grid');
    // 글 제목 위에는 구역 사이의 기본 여백(4px)이 필요 없다.
    sec.style.setProperty('margin-top', '0', 'important');
    sec.innerHTML = '<div class="gallview-tit-box"><span class="tit">' + esc((subj ? subj + ' ' : '') + title) + '</span><div class="btm"><ul class="ginfo2"><li><div class="ginfo-area"><button type="button" class="nick">' + esc(w.nick) + '</button>' +
      (w.ip ? '<span class="ip">(' + esc(w.ip) + ')</span>' : '') + (w.uid ? '<a href="' + gallog + '">' + w.icon + '<span class="blockCommentId" style="display:none" data-info="' + esc(w.uid) + '"></span></a>' : '') +
      '</div></li><li>' + esc(date) + '</li></ul><div class="rt"><button type="button" class="btn-scrap"><em class="blind">스크랩</em></button>' + (gallog ? '<a href="' + gallog + '" class="btn btn-line-gray">갤로그 가기</a>' : '') + '</div></div></div>' +
      '<div class="gall-thum-btm"><div class="gall-thum-btm-inner"><ul class="ginfo2"><li>조회수 ' + pcNum('.gallview_head .gall_count') + '</li><li class="up-add">추천 <span class="dcm-rec">' + pcNum('.gallview_head .gall_reply_num') + '</span></li><li><a href="#comment_box" class="btn-commentgo">댓글 <span class="point-red dcm-cmt">0</span></a></li></ul>' +
      '<div class="thum-txt"><div class="thum-txtin"></div></div></div></div>';
    thumbIn = sec.querySelector('.thum-txtin');
    while (wd.firstChild) thumbIn.appendChild(wd.firstChild);
    thumbIn.querySelectorAll('img[onclick]').forEach(function (i) { i.removeAttribute('onclick'); });
    // PC의 <picture>는 img에 '브라우저 미지원' 대체 그림을 두고 진짜 주소는 source에 둠 → 진짜 주소의 img 하나로 바꿈 (사진 보기·저장이 img 주소를 읽음)
    function realImage(u) { return !!u && !/w_webp|gallview_loading/.test(u); }
    thumbIn.querySelectorAll('picture').forEach(function (pic) {
      var img = pic.querySelector('img'), source = pic.querySelector('source[type="image/webp"]');
      if (!img) return;
      var url = [source && source.getAttribute('srcset'), img.getAttribute('data-original'), img.getAttribute('src')].filter(realImage)[0];
      if (!url) return;
      var fresh = img.cloneNode(false);      // 새 요소로 바꿔 디시의 지연 로딩이 대체 그림을 다시 넣지 않게
      fresh.removeAttribute('data-original'); fresh.classList.remove('lazy');
      fresh.setAttribute('src', url);
      pic.parentNode.replaceChild(fresh, pic);
    });
    // 움짤 <video data-src=GIF> (누르면 PC 덮개가 뜨는 것) → 앱 사진 보기가 받는 모양
    thumbIn.querySelectorAll('video[onmousedown]').forEach(function (v) {
      v.removeAttribute('onmousedown');
      v.classList.add('dc_mv');
      if (v.getAttribute('data-src')) v.setAttribute('data-gif', v.getAttribute('data-src'));
      var play = v.play(); if (play && play.catch) play.catch(function () {});
    });
    root.addEventListener('click', function () {});
    thumbIn.querySelectorAll('[style*="width"]').forEach(function (n) {
      if (/^(IMG|VIDEO)$/.test(n.tagName)) return;      // 사진은 늘리지 않음 (칸보다 크면 max-width가 줄임)
      if (parseInt(n.style.width, 10) > 360) n.style.width = '100%';
    });
    sec.querySelector('.btn-scrap').addEventListener('click', function () { click('.btn_snscrap'); });

    // 원본 첨부파일: .write_div 밖(.gallview_contents 안)에 있어 미러에서 빠졌음 → 본문 아래 접이식 목록으로. 링크는 앱이 받아 공유 시트로 넘김 (앱 안에서는 파일 응답이 막혀 링크만 누르면 아무 일도 없음)
    (function attachments() {
      var links = Array.prototype.filter.call(document.querySelectorAll('.appending_file_box .appending_file a[href]'), function (a) { return /download\.php/.test(a.getAttribute('href') || ''); });
      if (!links.length) return;
      var box = el('div', 'dcm-attach');
      box.innerHTML = '<button type="button" class="dcm-attach-tit" aria-expanded="false">원본 첨부파일<span class="ct">' + links.length + '</span><span class="arw" aria-hidden="true">▼</span></button><ul class="dcm-attach-lst"></ul>';
      var ul = box.querySelector('ul');
      links.forEach(function (a) {
        var li = el('li'), b = el('a', '', esc(t(a)));
        b.href = 'javascript:;'; b.setAttribute('data-url', new URL(a.getAttribute('href'), location.href).href); b.setAttribute('data-name', t(a));
        li.appendChild(b); ul.appendChild(li);
      });
      box.addEventListener('click', function (e) {
        var tit = e.target.closest('.dcm-attach-tit');
        if (tit) {
          var open = box.classList.toggle('open');
          tit.setAttribute('aria-expanded', String(open));
          tit.querySelector('.arw').textContent = open ? '▲' : '▼';
          return;
        }
        var a = e.target.closest('a[data-url]');
        if (a) { e.preventDefault(); postApp('attachfile', { url: a.getAttribute('data-url'), name: a.getAttribute('data-name') }); }
      });
      sec.querySelector('.gall-thum-btm-inner').appendChild(box);
    })();
    var reco = el('div', 'reco-area four');
    var hasDown = !!document.querySelector('.btn_recom_down');
    reco.innerHTML = '<div class="reco-circle"><ul class="reco-cicle-lst"><li class="reco-up"><button class="sp-icon sp-rega" id="recommend_join">개념글 추천하기</button><div class="ct-box"><span class="ct" id="recomm_btn">0</span><span class="go-ct"><span class="sp-nick gonick">고정닉 추천수</span><span class="num" id="recomm_btn_member">0</span></span></div></li>' +
      (hasDown ? '<li class="reco-down"><button class="sp-icon sp-renoga" id="nonrecommend_join">비추천하기</button><div class="ct-box"><span class="no-ct" id="nonrecomm_btn">0</span></div></li>' : '') +
      '</ul></div><div class="reco-icon-box"><ul class="reco-icon-lst"><li><a href="javascript:;" class="sp-bestchucon">실베추</a></li><li><a href="javascript:;" class="sp-crosspost">펌</a></li><li><a href="javascript:;" class="sp-share">공유</a></li><li><a href="javascript:;" class="sp-report">신고</a></li></ul></div>';
    sec.querySelector('.gall-thum-btm-inner').appendChild(reco);
    reco.querySelector('#recommend_join').addEventListener('click', function () { vote('up'); });
    var down = reco.querySelector('#nonrecommend_join');
    if (down) down.addEventListener('click', function () { vote('down'); });
    reco.querySelector('.sp-share').addEventListener('click', function (e) {
      e.preventDefault();
      var title = t(document.querySelector('.title_subject')), url = location.href.split('#')[0];
      if (navigator.share) navigator.share({ title: title, url: url }).catch(function () {});
      else click('.btn_snsmore');
    });
    [['.sp-bestchucon', '.btn_silbechu'], ['.sp-crosspost', '.btn_cloned'], ['.sp-report', '.btn_report']].forEach(function (p) {
      reco.querySelector(p[0]).addEventListener('click', function (e) { e.preventDefault(); click(p[1]); });
    });
    // ----- 디시 팝업 -----
    // 실베추·신고·펌·스크랩·차단 안내는 숨겨 둔 PC 화면 안에 떠서 안 보임 → 뜨면 화면 위 칸으로 옮김 (버튼 처리는 document에 걸려 있어 그대로 동작)
    var POPUPS = '#sns_share_lyr,#singo_lyr,#singo_only_lyr,#user_dcbest_lyr,#hit_gall_lyr,#quote_lyr,#my_scrap_pop,#scrapdone_recom,#scrapdone_non_recom,#write_pum_layer,#pum_list_layer,#ip_singo_layer';
    var popBody = null, borrowed = [];
    function popHost() {
      if (popBody) return popBody;
      var st = el('style'); st.id = 'dcapp-pop-style';
      st.textContent = [
        '#dcapp-pop{position:fixed;inset:0;z-index:2147483646;background:rgba(0,0,0,.45);display:flex;align-items:center;justify-content:center;padding:16px;box-sizing:border-box}',
        '#dcapp-pop:not(:has(.dcapp-pop-body>*)){display:none}',
        '.dcapp-pop-card{width:100%;max-width:420px;max-height:80vh;overflow:auto;background:#fff;color:#111;border-radius:14px;padding:12px 14px 16px;box-sizing:border-box;font-size:14px;line-height:1.5}',
        'html.darkmode .dcapp-pop-card{background:#1c1c1e;color:#f2f2f7}',
        '.dcapp-pop-x{display:block;margin-left:auto;border:0;background:transparent;color:#8e8e93;font-size:14px;padding:2px 4px}',
        '.dcapp-pop-body>*{position:static!important;display:block!important;visibility:visible!important;opacity:1!important;margin:0!important;width:100%!important;height:auto!important}',
        '#dcapp-pop ul{list-style:none;padding:0;margin:8px 0}#dcapp-pop li{margin:6px 0}#dcapp-pop h3{font-size:16px;margin:4px 0 8px}',
        '#dcapp-pop button,#dcapp-pop .btn_box a{min-height:34px;padding:6px 14px;margin:4px 6px 4px 0;border:1px solid #c9ccd6;border-radius:8px;background:transparent;color:inherit;font-size:14px}',
        '#dcapp-pop input[type="text"],#dcapp-pop input[type="password"],#dcapp-pop textarea,#dcapp-pop select{max-width:100%;font-size:16px;margin:4px 0;box-sizing:border-box}',
        '#dcapp-pop img{max-width:100%;max-height:220px;object-fit:contain}#dcapp-pop [class*="poply_"][class*="close"]{display:none}#dcapp-pop iframe{width:100%!important;height:60vh!important;border:0}',
        '#dcapp-pop .blind,#dcapp-pop [data-kcap-hide]{display:none}',
        '#dcapp-pop .error_report .box.b{display:none}#dcapp-pop .error_report .inner.open .box.b{display:block}'
      ].join('\n');
      (document.head || document.documentElement).appendChild(st);
      var host = el('div', '', '<div class="dcapp-pop-card"><button type="button" class="dcapp-pop-x">닫기</button><div class="dcapp-pop-body"></div></div>');
      host.id = 'dcapp-pop';
      document.body.appendChild(host);
      host.querySelector('.dcapp-pop-x').addEventListener('click', closePopup);
      popBody = host.querySelector('.dcapp-pop-body');
      return popBody;
    }
    function closePopup() {
      borrowed.forEach(function (b) { b.parent.insertBefore(b.node, b.next && b.next.parentNode === b.parent ? b.next : null); });
      borrowed = [];
      if (popBody) popBody.textContent = '';
    }
    function liftPopups() {
      document.querySelectorAll(POPUPS).forEach(function (n) {
        var layer = n.id === 'ip_singo_layer' ? n.closest('.pop_wrap') : n;
        if (layer && !layer.closest('#dcapp-pop')) popHost().appendChild(layer);
      });
    }
    // 보안코드가 필요한 추천·비추천: PC의 코드 칸을 팝업에 잠깐 빌려 와 입력받은 뒤 PC 버튼을 누름
    function vote(kind) {
      var button = kind === 'up' ? '.btn_recom_up' : '.btn_recom_down';
      function byId(base) { return document.getElementById(base + '_' + no) || document.getElementById(base); }
      var use = byId('recommend_code_use_yn'), code = byId('code_recommend');
      var type = use && use.getAttribute('data-use-type');
      var need = use && use.value === 'Y' && (type === 'all' || type === (kind === 'up' ? 'recommend' : 'non_recommend'));
      if (!need || !code) { click(button); return; }
      closePopup();
      var block = code.closest('.recommend_kapcode') || code.parentNode;
      borrowed.push({ node: block, parent: block.parentNode, next: block.nextSibling });
      var box = el('div', '', '<h3>' + (kind === 'up' ? '추천' : '비추천') + ' 코드 입력</h3>');
      box.appendChild(block);
      var ok = el('button', '', '확인'); ok.type = 'button';
      ok.addEventListener('click', function () { click(button); setTimeout(closePopup, 300); });
      box.appendChild(ok);
      popHost().appendChild(box);
    }

    // 비회원 수정도 로그인 글과 같은 /board/modify/ 주소다. 확인 폼만 원글 위에서 열고,
    // 디시가 비밀번호를 확인한 뒤 key를 담아 제출하는 폼만 현재 웹뷰로 보낸다.
    function openModifyPassword(pc) {
      if (document.getElementById('dcapp-modify-dialog')) return;
      var url = new URL(location.href);
      url.pathname = url.pathname.replace(/\/board\/view\/?$/, '/board/modify/');
      url.search = new URLSearchParams({ id: gid, no: no }).toString();
      url.hash = '';
      var dialog = el('dialog'), frame = el('iframe'), cancel = el('button', '', '취소');
      var loading = el('div', '', '비밀번호 입력창을 여는 중…');
      loading.style.cssText = 'position:absolute;inset:0 0 44px;display:grid;place-items:center;font-size:15px';
      dialog.id = 'dcapp-modify-dialog';
      dialog.setAttribute('aria-label', '글 수정 비밀번호 확인');
      dialog.style.cssText = 'position:fixed;inset:0;margin:auto;width:min(352px,90vw);max-height:85vh;padding:0;border:0;border-radius:16px;background:Canvas;color:CanvasText;overflow:auto';
      dialog.style.colorScheme = document.documentElement.classList.contains('darkmode') ? 'dark' : 'light';
      var style = el('style');
      style.textContent = '#dcapp-modify-dialog::backdrop{background:rgba(0,0,0,.48)}';
      cancel.type = 'button';
      cancel.style.cssText = 'width:100%;height:44px;background:none;color:inherit;font-size:16px;border:0';
      frame.title = '비회원 글 수정';
      frame.style.cssText = 'display:block;border:0;width:100%;height:160px;visibility:hidden';
      var timer, sizeObserver, closed = false;
      function close() {
        if (closed) return;
        closed = true;
        clearTimeout(timer);
        if (sizeObserver) sizeObserver.disconnect();
        window.removeEventListener('pagehide', close);
        dialog.close();
        dialog.remove();
      }
      function fail(message) {
        if (closed) return;
        close();
        window.alert(message);
      }
      cancel.onclick = close;
      dialog.oncancel = close;
      window.addEventListener('pagehide', close);
      frame.onload = function () {
        if (closed) return;
        clearTimeout(timer);
        var doc = frame.contentDocument, win = frame.contentWindow;
        var form = doc && doc.querySelector('form#password_confirm');
        var pw = form && form.querySelector('input#password[type=password]');
        if (!form && doc && doc.getElementById('subject')) { close(); click(pc); return; }
        if (!pw || !form.querySelector('.btn_ok') || doc.location.origin !== location.origin ||
            form.method !== 'post' || new URL(form.action).origin !== location.origin ||
            doc.location.pathname !== url.pathname || form.elements.namedItem('id')?.value !== gid ||
            form.elements.namedItem('no')?.value !== no) {
          fail('수정 비밀번호 확인 화면을 불러오지 못했어요.'); return;
        }
        // 원래 클릭 처리·추가 인증·폼 필드는 그대로 둔다. 취소 시에는 원글의 방문 기록을 건드리지 않는다.
        form.target = '_top';
        var back = form.querySelector('.btn_grey');
        if (back) { back.removeAttribute('onclick'); back.onclick = close; cancel.hidden = true; }
        var css = doc.createElement('style');
        css.textContent = 'html,body{color-scheme:' + dialog.style.colorScheme + ';margin:0!important;min-width:0!important;width:100%!important;background:Canvas!important;color:CanvasText!important}' +
          'body>*:not(#password_confirm):not(:has(iframe[src*="recaptcha"])){display:none!important}' +
          '#password_confirm :is(article,.no_memberwrap,.no_member_cont,.inner,.btn_box){display:block!important;width:auto!important;min-width:0!important;height:auto!important;margin:0!important;padding:0!important;border:0!important;background:none!important;text-align:center!important}' +
          '#password_confirm{padding:18px 14px!important}#password_confirm .txt{color:inherit!important;font:600 16px system-ui!important}' +
          '#password_confirm #password{box-sizing:border-box;width:100%!important;height:42px!important;margin:12px 0!important;padding:0 10px!important;border:1px solid #92929a;border-radius:9px;font-size:16px!important}' +
          '#password_confirm button{float:none!important;min-width:40%!important;height:40px!important;margin:0 4px!important;border-radius:9px!important;font-size:15px!important}';
        doc.head.appendChild(css);
        doc.body.prepend(form);
        pw.autocomplete = 'off';
        win.alert = function (msg) {
          if (!pw.value) { window.alert(String(msg)); return; }
          fail(/비밀?번호.*(틀|잘못|다릅|맞지|일치하지)/.test(msg) ? '비밀번호가 틀렸어요.' : String(msg));
        };
        if (win.jQuery) win.jQuery(doc).on('ajaxError.dcappModify', function (_, xhr, opt) {
          if (/\/modify_password_submit/.test(opt.url)) fail('비밀번호를 확인하지 못했어요. 잠시 후 다시 시도해 주세요.');
        });
        function fit() { frame.style.height = Math.max(160, form.offsetHeight + 4) + 'px'; }
        sizeObserver = new win.ResizeObserver(fit);
        sizeObserver.observe(form);
        fit();
        loading.remove();
        frame.style.visibility = 'visible';
      };
      frame.src = url.href;
      dialog.append(style, loading, frame, cancel);
      document.body.appendChild(dialog);
      dialog.showModal();
      timer = setTimeout(function () { fail('비밀번호 확인 화면을 불러오지 못했어요.'); }, 15000);
    }
    var btns = el('div', 'btn-justify-area rtfix'); btns.id = 'view_btn_area';
    btns.innerHTML = '<button type="button" class="btn-jusline-gray" data-go="' + listURL + '">목록보기</button> <button type="button" class="btn-jusline-inblue write" data-go="' + writeURL + '">글쓰기</button>';
    btns.addEventListener('click', function (e) { var b = e.target.closest('[data-go]'); if (b) location.href = b.getAttribute('data-go'); });
    // 디시의 수정·삭제(본인 글·유동 글에만 있음). 이 줄은 숨겨지고, data-post-act를 찾은 content.js가 추천 줄 아래에 '수정'·'삭제'를 만듦
    [['modify', '수정', '.view_bottom_btnbox button.modify, .view_bottom_btnbox a[href*="/modify"], .view_bottom_btnbox button[onclick*="/modify"], .btn_modify'],
     ['delete', '삭제', '.view_bottom_btnbox button.cancle, .view_bottom_btnbox a[href*="/delete"], .view_bottom_btnbox button[onclick*="/delete"], .btn_delete']].forEach(function (a) {
      var pc = document.querySelector(a[2]);
      if (!pc) return;
      var b = el('button', 'btn-jusline-gray', a[1]); b.type = 'button'; b.setAttribute('data-post-act', a[0]);
      b.addEventListener('click', function () {
        if (a[0] === 'modify' && !w.uid) openModifyPassword(pc);
        else click(pc);
      });
      btns.appendChild(b);
    });
    sec.querySelector('.gall-thum-btm-inner').appendChild(btns);

    // ----- 댓글 -----
    var csec = section('grid');
    var box = el('div', 'all-comment'); box.id = 'comment_box';
    box.innerHTML = '<div class="all-comment-tit flex"><div class="tit-box"><a href="javascript:;" class="tit">댓글<span class="ct">[0]</span><span class="sp-reload">새로고침</span></a></div><div class="rt"><a href="javascript:;" class="btn-comment-write">댓글 등록</a><div class="sel-box"><label>등록순</label><select class="sel"><option value="default" selected>등록순</option><option value="new">최신순</option><option value="reply">답글순</option></select></div></div></div><ul class="all-comment-lst"></ul><div class="paging alg-ct dcm-cpage"></div>';
    sec.querySelector('.gall-thum-btm-inner').appendChild(box);
    cmtUL = box.querySelector('.all-comment-lst'); cmtCountEl = box.querySelector('.tit .ct');
    function pcButton(rootSel, text) {
      return Array.prototype.find.call(document.querySelectorAll(rootSel), function (x) { return t(x) === text; });
    }
    box.querySelector('.tit').addEventListener('click', function (e) { e.preventDefault(); var b = pcButton('.comment_wrap button, .comment_wrap a', '새로고침'); if (b) b.click(); });
    box.querySelector('select').addEventListener('change', function () { var name = this.options[this.selectedIndex].text; box.querySelector('.sel-box label').textContent = name; var b = pcButton('.comment_wrap a, .comment_wrap button, .comment_wrap li, .comment_wrap label', name); if (b) b.click(); });

    // 댓글 입력 (모바일과 같은 칸 → 앱 댓글 입력창이 채워 주면 PC 입력칸으로 옮겨 등록)
    var pcName = document.getElementById('name_' + no), pcPw = document.getElementById('password_' + no);
    var anon = !!(pcName && pcName.type !== 'hidden' && pcPw && pcPw.type !== 'hidden');
    var pcGalleryNick = anon && document.getElementById('use_gall_nick') && document.getElementById('gall_nick_name_' + no);
    function formHTML(suffix, id) {
      return '<div class="comment-write"><form id="' + id + '" name="' + id + '" data-gallery-nick="' + esc(pcGalleryNick ? pcGalleryNick.value : '') + '" onsubmit="return comment_write_ok(this)">' +
        (anon ? '<div class="who"><ul class="who-lst"><li><input type="text" id="comment_nick' + suffix + '" name="comment_nick' + suffix + '" maxlength="20" placeholder="닉네임" class="ipt"></li><li><input type="password" id="comment_pw' + suffix + '" name="comment_pw' + suffix + '" maxlength="20" placeholder="비밀번호" class="ipt"></li></ul></div>' : '') +
        '<textarea placeholder="댓글을 입력해주세요." maxlength="400" id="comment_memo' + suffix + '" name="comment_memo' + suffix + '" class="comment-caption"></textarea>' +
        '<div class="btm-wrt-btns"><div class="lt"></div><div class="rt"><button type="submit" class="btn-comment-write">등록</button></div></div></form></div>';
    }
    var wb = el('div', 'comment-write-btm', formHTML('', 'comment_write'));
    csec.appendChild(wb);
    box.querySelector('.all-comment-tit .btn-comment-write').addEventListener('click', function (e) { e.preventDefault(); var m = wb.querySelector('textarea'); m.scrollIntoView({ block: 'center' }); m.click(); m.focus(); });

    function postApp(type, data) { try { window.webkit.messageHandlers.dcapp.postMessage(Object.assign({ type: type }, data || {})); } catch (e) {} }
    // 디시의 댓글 등록 잠금을 풂. 디시는 누를 때 잠그고 성공 응답에서만 풀어서, 요청이 오류로 끝나면 새로고침 전까지 '등록'이 무시됨
    function unlockSubmit() {
      var f = document.getElementById('clickbutton'); if (f) f.value = 'N';
      if (window.jQuery) { window.jQuery('#div_con, #div_txtcon').data('processing', false); window.jQuery('#captcha_wrapper').remove(); window.jQuery('.grecaptcha-submit').removeClass('grecaptcha-submit'); }
    }
    // 새로고침 버튼: 글(본문·영상 재생·스크롤)은 그대로 두고 댓글만 다시 받음. 쓰던 답글·댓글 칸도 그대로. 디시 버튼이 없으면 false
    window.__dcappReloadComments = function () {
      var b = pcButton('.comment_wrap button, .comment_wrap a', '새로고침');
      if (!b) return false;
      // 다시 받는 동안 디시 쪽 동작으로 화면이 튀면 되돌림 (그사이 손가락을 대면 그만둠)
      var y = window.scrollY, tries = 0, keep = setInterval(function () {
        if (Math.abs(window.scrollY - y) > 2) window.scrollTo(0, y);
        if (++tries >= 15) stop();
      }, 100);
      function stop() { clearInterval(keep); window.removeEventListener('touchstart', stop, true); }
      window.addEventListener('touchstart', stop, true);
      b.click();
      [500, 1500].forEach(function (ms) { setTimeout(function () { if (window.__dcappSyncPCComments) window.__dcappSyncPCComments(); }, ms); });
      return true;
    };
    // 등록 뒤에는 페이지는 두고 댓글만 새로 받음. 답글 칸·잠금·보안 확인 위젯은 처음 상태로
    window.__dcappResetComments = function () {
      pending = null;
      window.__dcappLastPCTurnstileRetry = null;
      unlockSubmit();
      var box = document.getElementById('cmt_write_box'); if (box && box.parentNode && box.parentNode.tagName === 'LI') box.parentNode.remove();
      var row = cmtUL.querySelector('li.dcm-reply'); if (row && !(row.querySelector('textarea') || {}).value) row.remove();
      renewTurnstile();
      var b = pcButton('.comment_wrap button, .comment_wrap a', '새로고침'); if (b) b.click();
      [500, 1500].forEach(function (ms) { setTimeout(function () { if (window.__dcappSyncPCComments) window.__dcappSyncPCComments(); }, ms); });
      return !!b;
    };
    function setVal(i, v) { if (!i) return; i.value = v; i.dispatchEvent(new Event('input', { bubbles: true })); i.dispatchEvent(new Event('change', { bubbles: true })); }
    function mainMemo() { return document.getElementById('memo_' + no); }
    // ----- 보안 확인(Cloudflare Turnstile) -----
    // 디시 comment.js는 위젯을 PC 댓글창 안(.cmt_cont_bottm > .fr)의 이름 없는 div에 그린다. 그 댓글창은 숨겨 둔 상태라 크기가 0이고,
    // 그린 뒤에 다른 곳으로 옮기면 iframe이 새로 떠서 빈칸이 된다. → 디시의 ts_cmt_load를 바꿔 처음부터 우리 칸에 그리고 다시 옮기지 않는다.
    // 토큰은 디시가 그대로 ts_cmt.id로 읽어 전송한다.
    var tsPoll = null, tsBox = null;
    // 확인 칸은 아래 댓글 입력창 바로 밑에 처음부터 둔다. 평소엔 높이 0으로 접고(display:none이면 위젯이 동작하지 않음), 필요할 때만 펼친다.
    function tsHolder() {
      if (tsBox) return tsBox;
      var st = el('style'); st.id = 'dcapp-pc-ts-style';
      st.textContent = [
        '#dcapp-ts-holder{height:0;overflow:hidden;opacity:0;pointer-events:none;box-sizing:border-box;text-align:center}',
        // 필요할 때만 입력 바 바로 위에 확인 칸만 작게 띄움 (본문을 밀지 않음)
        'html.dcapp-pcts-open #dcapp-ts-holder{position:fixed;left:50%;transform:translateX(-50%);bottom:calc(84px + env(safe-area-inset-bottom));z-index:2147483000;height:auto;overflow:visible;opacity:1;pointer-events:auto;padding:6px;border-radius:12px;background:#fff;box-shadow:0 4px 16px rgba(0,0,0,.22)}',
        'html.darkmode.dcapp-pcts-open #dcapp-ts-holder{background:#2c2c2e}',
        '#dcapp-ts-holder .dcapp-ts-close{position:absolute;top:-11px;right:-11px;width:24px;height:24px;border:0;border-radius:12px;background:#6e6e73;color:#fff;font-size:12px;line-height:24px;padding:0}',
        '#dcapp-ts-holder .dcapp-ts-widget{width:300px;min-height:65px;margin:0 auto}'
      ].join('\n');
      (document.head || document.documentElement).appendChild(st);
      tsBox = el('div', '', '<button type="button" class="dcapp-ts-close" aria-label="닫기">✕</button><div class="dcapp-ts-widget"></div>');
      tsBox.id = 'dcapp-ts-holder';
      csec.insertBefore(tsBox, wb.nextSibling);
      tsBox.querySelector('button').addEventListener('click', closePCTurnstile);
      return tsBox;
    }
    function tsToken() {
      try { var s = window.ts_cmt; return (window.turnstile && s && s.id !== null && window.turnstile.getResponse(s.id)) || ''; } catch (e) { return ''; }
    }
    function closePCTurnstile() {
      if (tsPoll) { clearInterval(tsPoll); tsPoll = null; }
      document.documentElement.classList.remove('dcapp-pcts-open');
    }
    function loadTurnstile() {
      var cfg = window._TS_CMT_, s = window.ts_cmt;
      if (!cfg || !cfg.mode || !s || (window.ts_pass_left && window.ts_pass_left())) return;
      var slot = tsHolder().querySelector('.dcapp-ts-widget');
      if (s.box === slot && (s.id !== null || s.loading)) return;
      // 디시가 이미 숨은 댓글창에 그려 둔 위젯이 있으면 치움
      if (s.id !== null && window.turnstile) { try { window.turnstile.remove(s.id); } catch (e) {} }
      s.id = null;
      if (s.box && s.box !== slot && s.box.parentNode) s.box.parentNode.removeChild(s.box);
      s.box = slot; s.disp = ''; s.loading = true; s.st = 'pending'; s.tok = 0; s.ix = 0; s.wt = 0;
      s.t0 = window.ts_cmt_now();
      window.ts_api(function () {
        if (s.id !== null || s.box !== slot) return;
        s.id = window.turnstile.render(slot, {
          sitekey: cfg.sitekey, action: 'comment', appearance: cfg.appearance || 'interaction-only', language: 'ko',
          'refresh-expired': 'auto', size: 'normal', theme: document.documentElement.classList.contains('darkmode') ? 'dark' : 'light',
          callback: function () { s.st = 'ok'; if (!s.tok) s.tok = Math.max(1, window.ts_cmt_now() - s.t0); },
          'before-interactive-callback': function () { s.st = 'interactive'; s.ix = 1; },
          'error-callback': function () { s.st = 'error'; },
          'expired-callback': function () { s.st = 'expired'; }
        });
      }, function () { s.st = 'error'; s.loading = false; s.box = null; });
    }
    function hookTurnstile() {
      if (typeof window.ts_cmt_load !== 'function' || window.ts_cmt_load === loadTurnstile) return;
      window.ts_cmt_load = loadTurnstile;
    }
    tsHolder();
    hookTurnstile();
    window.addEventListener('load', hookTurnstile);
    // 디시처럼 댓글 입력칸이 화면 가까이 오거나 눌리면 미리 불러 둔다
    if ('IntersectionObserver' in window) {
      var tsSeen = new IntersectionObserver(function (list) {
        if (list.some(function (x) { return x.isIntersecting; })) { tsSeen.disconnect(); loadTurnstile(); }
      }, { rootMargin: '400px 0px' });
      tsSeen.observe(wb);
    }
    root.addEventListener('focusin', function (e) { if (e.target.matches('textarea, input')) loadTurnstile(); });
    window.__dcappShowPCTurnstile = function () {
      if (!window._TS_CMT_ || !window.ts_cmt) return false;
      closePCTurnstile();
      var s = window.ts_cmt;
      if (s.st === 'error' && s.id !== null) { try { window.turnstile.reset(s.id); s.st = 'pending'; } catch (e) {} }
      loadTurnstile();
      document.documentElement.classList.add('dcapp-pcts-open');
      postApp('pctsopen');
      try { if (document.activeElement && document.activeElement.blur) document.activeElement.blur(); } catch (e) {}
      var tries = 0;
      tsPoll = setInterval(function () {
        if (tsToken()) {
          var retry = window.__dcappLastPCTurnstileRetry;
          closePCTurnstile();
          if (typeof retry === 'function') setTimeout(retry, 120);
        } else if (++tries > 480) closePCTurnstile();
      }, 250);
      return true;
    };
    // ----- PC 댓글 등록 -----
    // PC 폼은 use_gall_nick(_reply)이 'Y'면 적은 닉네임 대신 갤닉네임으로 올라간다 → 디시 함수로 갤닉 사용을 끄고 닉네임을 넣는다.
    // 답글 폼의 닉네임 칸은 name 속성이 없으므로 id(name_번호)로 찾는다.
    function applyNick(suffix, isReply, nick, useGalleryNick) {
      var nameEl = document.getElementById('name_' + suffix);
      if (!nameEl) return;
      var gall = document.getElementById('gall_nick_name_' + suffix);
      // 직접 입력을 비운 경우에는 이전 입력값보다 지정 닉네임이 우선이다.
      if (!String(nick || '').trim()) { nick = (gall && gall.value) || nameEl.value; useGalleryNick = true; }
      if (!nick) return;
      var useGall = gall && gall.value && (useGalleryNick == null ? gall.value === nick : useGalleryNick) ? 'Y' : 'N';
      if (gall && typeof window.use_gall_nick_name === 'function') {
        try { window.use_gall_nick_name(useGall, isReply ? 'reply' : 'comment', suffix, false); } catch (e) {}
      }
      var flag = document.getElementById(isReply ? 'use_gall_nick_reply' : 'use_gall_nick');
      if (flag) flag.value = useGall;
      setVal(nameEl, useGall === 'Y' ? '' : nick);     // 갤닉으로 올릴 때는 실제 브라우저처럼 숨은 칸을 비움
      if (anon && (window.__DCAPP_CONFIG__ || {}).nativeComment === false) return useGall === 'Y' ? '' : nick;
    }
    var pending = null;      // 지금 PC로 보내는 중인 댓글
    function markTSSubmit() { try { if (window.__machuplugin001MarkSubmit) window.__machuplugin001MarkSubmit(); } catch (e) {} }
    function submitPC(memoEl, values, isReply) {
      markTSSubmit();
      window.__dcappLastPCTurnstileRetry = function () { submitPC(memoEl, values, isReply); };
      pending = { memo: values.memo, reply: isReply };
      var suffix = memoEl.id.replace(/^memo_/, '');
      setVal(memoEl, values.memo);
      pending.nick = applyNick(suffix, isReply, values.nick, values.useGalleryNick);
      var pwEl = document.getElementById('password_' + suffix), codeEl = document.getElementById('code_' + suffix);
      if (values.pw && pwEl) setVal(pwEl, values.pw);
      if (values.code && codeEl) setVal(codeEl, values.code);
      var scope = memoEl.closest('.cmt_write_box') || memoEl.closest('form') || document;
      var btn = scope.querySelector('button.repley_add') || scope.querySelector('button.btn_blue, button[type="submit"]');
      if (!btn) return false;
      postApp('cmtsending');      // 보안 확인 뒤 자동으로 다시 보낼 때도 앱이 '등록 중'을 보이게
      closeRecaptcha();
      unlockSubmit();
      btn.click();
      return true;
    }
    // 디시가 등록을 받았을 때 (실패 응답은 "false||…")
    function onPosted() {
      if (!pending) return;
      var p = pending; pending = null;
      window.__dcappLastPCTurnstileRetry = null;
      closePCTurnstile();
      if (p.reply) { var row = cmtUL.querySelector('li.dcm-reply'); if (row) row.remove(); }
      var main = wb.querySelector('textarea');
      if (main && (!p.reply || main.value === p.memo)) setVal(main, '');
      window.dispatchEvent(new CustomEvent('dcapp-pc-cmtdone', { detail: p.nick }));
      postApp('cmtok');
      setTimeout(renewTurnstile, 600);
    }
    // 한 번 쓴 보안 확인 위젯은 버리고 새로 만듦 (새로고침하지 않고 다음 댓글을 이어서 달 수 있게).
    // 디시가 보내면서 하는 위젯 초기화(바로 뒤 타이머)가 끝난 다음에
    function renewTurnstile() {
      var s = window.ts_cmt;
      if (!s || pending) return;
      closePCTurnstile();
      if (s.id !== null && window.turnstile) { try { window.turnstile.remove(s.id); } catch (e) {} }
      s.id = null; s.box = null; s.loading = false; s.st = 'pending'; s.tok = 0; s.ix = 0; s.wt = 0;
      var slot = tsBox && tsBox.querySelector('.dcapp-ts-widget'); if (slot) slot.innerHTML = '';
      loadTurnstile();
    }
    // 실패는 '진단'에 남기고, 디시가 안내창을 띄우지 않는 실패는 앱이 사유를 알림
    function noteComment(text) { try { if (window.__dcapp && window.__dcapp.noteWrite) window.__dcapp.noteWrite('댓글 등록 ' + text); } catch (e) {} }
    // ----- 추가 인증(reCAPTCHA) -----
    // 디시는 응답이 false||captcha면 등록 버튼 옆(#captcha_wrapper)에 reCAPTCHA를 그리는데, 그 자리는 숨긴 PC 댓글창이라 보이지 않았음
    // → 그려지기 전에 화면에 띄운 칸으로 옮김. 푸는 것은 사용자, 푼 뒤 다시 보내는 것은 디시
    var rcTimer = null;
    function closeRecaptcha() {
      clearInterval(rcTimer); rcTimer = null;
      var h = document.getElementById('dcapp-rc-holder'); if (h) h.remove();
    }
    // 구글이 body에 붙이는 챌린지 상자 (안 쓸 때는 visibility:hidden으로 화면 밖에 둠)
    function challengeBox() {
      // 구글은 쓰지 않는 bframe도 숨겨 두므로 첫 번째가 아니라 보이는 것을 고름
      var all = document.querySelectorAll('iframe[src*="recaptcha/api2/bframe"], iframe[src*="recaptcha/enterprise/bframe"]');
      for (var n = 0; n < all.length; n++) {
        var box = all[n];
        while (box.parentElement && box.parentElement !== document.body) box = box.parentElement;
        if (box.parentElement !== document.body) continue;
        var cs = getComputedStyle(box), r = all[n].getBoundingClientRect();
        if (cs.visibility !== 'hidden' && cs.display !== 'none' && r.height > 100 && r.bottom > 0 && r.top < innerHeight) return box;
      }
      return null;
    }
    function holdRecaptcha() {
      var wrap = document.getElementById('captcha_wrapper');
      if (!wrap) return false;      // v3: 보이는 칸 없이 디시가 알아서 다시 보냄
      closeRecaptcha();
      var h = el('div', '', '<div style="background:#fff;border-radius:14px;padding:14px 10px;text-align:center;color:#222;max-width:calc(100% - 16px)"><div style="font-weight:700;font-size:15px;margin:0 0 10px">보안 확인을 누르면 댓글이 등록돼요</div><div class="slot" style="display:flex;justify-content:center;min-height:78px"></div><button type="button" style="margin-top:8px;border:0;background:none;color:#3b4890;font-size:14px;padding:6px 12px">닫기</button></div>');
      h.id = 'dcapp-rc-holder';
      h.style.cssText = 'position:fixed;left:0;top:0;right:0;bottom:0;z-index:2147483000;background:rgba(0,0,0,.45);display:none;align-items:center;justify-content:center';
      h.querySelector('.slot').appendChild(wrap);
      wrap.style.cssText = 'float:none';
      document.body.appendChild(h);
      h.querySelector('button').addEventListener('click', function () { pending = null; closeRecaptcha(); unlockSubmit(); });
      var ticks = 0;
      rcTimer = setInterval(function () {
        ticks++;
        if (!pending) return closeRecaptcha();
        // 그림 고르기 창(bframe)이 떠 있는 동안에는 앱 카드를 숨기고 창을 맨 위로 (카드가 더 높아 그림을 못 눌렀음). 닫히면 카드가 다시 보임
        var challenge = challengeBox();
        if (challenge) challenge.style.zIndex = '2147483647';
        h.style.visibility = challenge ? 'hidden' : '';
        if (wrap.querySelector('iframe')) {
          if (h.style.display === 'none') { h.style.display = 'flex'; noteComment('추가 인증(reCAPTCHA) 칸을 띄움'); postApp('cmtrecaptcha'); }
        } else if (ticks === 40) {      // 10초가 지나도 칸이 안 그려짐
          closeRecaptcha(); noteComment('추가 인증 칸이 그려지지 않음'); postApp('cmtfail', { why: '디시가 추가 인증을 요구했는데 인증 칸을 불러오지 못했어요' });
        }
      }, 250);
      return true;
    }
    if (window.jQuery) window.jQuery(document).ajaxSuccess(function (e, xhr, opt) {
      if (!opt || String(opt.url).indexOf('/board/forms/comment_submit') < 0 || String(opt.data || '').indexOf('mode=com_modify') >= 0) return;
      var res = String(xhr.responseText || '').trim();
      if (!/^false/.test(res)) { closeRecaptcha(); onPosted(); return; }
      var part = res.split('||'), kind = part[1] || '';
      noteComment('거절 응답=' + res.slice(0, 160));
      // 처음 요구일 때만 (디시와 같은 조건)
      if (kind === 'captcha' && !/g-recaptcha-response=[^&]/.test(String(opt.data || ''))) { holdRecaptcha(); postApp('cmtfail'); return; }
      // 안내창이 없는 실패: 회원 전용 등 안내 상자(숨긴 화면에 그려짐), 다시 요구한 추가 인증
      if (kind === 'nomember') postApp('cmtfail', { why: part[2] || '이 댓글은 로그인해야 달 수 있어요' });
      else if (kind === 'captcha') postApp('cmtfail', { why: '디시가 추가 인증을 통과시키지 않았어요. 잠시 뒤 다시 등록해 주세요' });
      else postApp('cmtfail', { res: res.slice(0, 300) });      // 디시가 안내창을 띄움. 앱은 IP로 막힌 것인지만 봄
    });
    if (window.jQuery) window.jQuery(document).ajaxError(function (e, xhr, opt) {
      if (!opt || String(opt.url).indexOf('/board/forms/comment_submit') < 0) return;
      var code = (xhr && xhr.status) || 0;
      noteComment('요청 실패 HTTP ' + code);
      unlockSubmit();
      postApp('cmtfail', { why: code === 429 ? '디시가 요청이 너무 잦다고 막았어요(429). 잠시 뒤 다시 등록해 주세요' : '댓글 등록 요청이 실패했어요(' + (code ? 'HTTP ' + code : '연결 끊김') + ')' });
    });
    // 답글은 댓글(부모) 밑의 PC 답글 칸에서 보낸다. 이미 열려 있으면 다시 누르지 않음 (다시 누르면 닫힘)
    // 디시는 답글 칸의 reply_no(답하는 대상 번호)로 '@닉네임' 멘션을 붙임 → 대댓글에 답할 때는 그 대댓글의 '답글' 자리를 눌러야 함.
    // 부모의 자리를 누르면 reply_no가 부모 번호가 돼 멘션 없이 올라감. 다른 대상용으로 열려 있던 칸도 다시 씀
    function openReply(target, done) {
      var src = document.getElementById('comment_li_' + target) || document.getElementById('reply_li_' + target);
      var list = src && src.closest('ul.reply_list');
      var parent = list ? list.getAttribute('p-no') : target;
      var own = list && src.querySelector('.btn_re_reply_write_all');
      var want = String(own ? target : parent);
      function ready() {
        var memo = document.getElementById('memo_' + parent), box = memo && memo.closest('.cmt_write_box');
        var no = box && box.getAttribute('reply_no');
        return memo && (!no || no === want) ? memo : null;
      }
      if (!ready()) {
        var li = document.getElementById('comment_li_' + parent);
        // 부모 댓글이 이 쪽에 없으면(삭제·다른 쪽) 누른 답글 자신의 '답글' 칸으로 엶
        var opener = own || (li && li.querySelector('.btn_reply_write_all')) || (src && src.querySelector('.btn_re_reply_write_all, .btn_reply_write_all, .btn_reply_write'));
        if (opener) opener.click();
      }
      var tries = 0;
      (function wait() {
        var memo = ready();
        if (memo) done(memo);
        else if (++tries < 20) setTimeout(wait, 100);
        else done(null);
      })();
    }
    function submitReply(target, values) {
      openReply(target, function (memo) {
        if (memo) submitPC(memo, values, true);
        else alert('답글 입력칸을 열지 못했어요');
      });
    }

    // ----- 디시콘·글자콘 댓글 -----
    // 요청을 흉내 내지 않고 디시 PC 스크립트의 버튼 누르기를 그대로 실행한다: 대상 댓글창의 .dccon_guidebox에 디시가 읽는 요소를 잠깐 넣고 누름.
    // (답글이면 그 칸의 디시콘 버튼이 가진 r_idx·reply_no를, 닉네임·비밀번호·갤닉·보안 확인 값은 디시가 직접 읽어 보냄)
    // 결과: 'sent' | 'check'(보안 확인 → 체크하면 자동으로 다시 등록) | 'notready' | 'err:안내문'
    function pcRun(o, kind) {
      return new Promise(function (resolve) {
        var $ = window.jQuery;
        if (!kind.ready()) return resolve('notready');
        function send(memo, isReply) {
          if (!memo) return resolve('err:' + (isReply ? '답글' : '댓글') + ' 입력칸을 열지 못했어요');
          var box = memo.closest('.cmt_write_box');
          var guide = box && box.querySelector('.dccon_guidebox');
          if (!guide || !guide.querySelector('.tx_dccon')) return resolve('err:이 댓글창에는 ' + kind.name + '을 달 수 없어요');
          var suffix = memo.id.replace(/^memo_/, '');
          var sentNick = applyNick(suffix, isReply, o.nick, o.useGalleryNick);
          var pw = document.getElementById('password_' + suffix), code = document.getElementById('code_' + suffix);
          if (o.pw && pw) setVal(pw, o.pw);
          if (o.code && code) setVal(code, o.code);

          var placed = null, finished = false, timer = null, pageAlert = window.alert;
          function done(result) {
            if (finished) return;
            finished = true;
            clearTimeout(timer);
            window.alert = pageAlert;
            $(document).off('.dcapprun');
            if (placed) placed.cleanup();
            resolve(result);
          }
          function ours(opt) { return opt && String(opt.url).indexOf(kind.url) >= 0; }
          // 한 번에 보낸 더블콘을 디시가 받지 않음 → 디시 화면과 같은 두 단계로 다시 보냄
          var requested = false, activeRequest = null;
          // 더블콘 재시도 전에 차단을 구별한다. 실제 VPN 사용 여부는 앱의 IPBlock이 판정한다.
          function ipNotice(value) {
            if (kind.url !== '/dccon/insert_icon' || !value) return '';
            var text = String(value).trim();
            if (text.charAt(0) === '{') {
              try {
                var data = JSON.parse(text);
                text = [data.msg, data.message, data.reason, data.error, data.result, data.data]
                  .filter(function (v) { return typeof v === 'string'; }).join(' ') || text;
              } catch (e) {}
            }
            text = text.replace(/<[^>]*>/g, ' ').replace(/&nbsp;|\s+/gi, ' ').trim();
            var title = text.search(/\[통신사\s*IP 제한\]/i);
            if (title >= 0) return text.slice(title, title + 1000);
            return /통신사\s*(?:IP|아이피)|(?:\bIP\b|아이피)\s*(?:차단|제한|금지|불가)|VPN\s*IP/i.test(text) ? text.slice(0, 1000) : '';
          }
          function canFallback() { return requested && o.first && o.resume && !o.twoStep; }
          function fallback() {
            var next = Object.assign({}, o, { resume: false, twoStep: true });
            done(new Promise(function (r) { setTimeout(function () { pcRun(next, kind).then(r); }, 150); }));
          }
          // 디시가 안내창으로 알려 주는 실패는 문구를 앱에 돌려줌
          window.alert = function (msg) {
            msg = String(msg);
            var blocked = ipNotice(msg) || ipNotice(activeRequest && activeRequest.responseText);
            if (blocked) return done('err:' + blocked);
            if (msg.indexOf('사람인지') >= 0) {
              markTSSubmit();
              // 더블콘: 첫 번째를 이미 디시가 받았으면 두 번째만 이어서 보냄 (처음부터 다시 하면 확인 토큰이 또 첫 번째에 쓰여 끝없이 확인을 요구함)
              var again = placed && placed.firstDone && placed.firstDone() ? Object.assign({}, o, { resume: true }) : o;
              window.__dcappLastPCTurnstileRetry = function () {
                pcRun(again, kind).then(function (r) { if (r.indexOf('err:') === 0) window.alert(r.slice(4)); });
              };
              window.__dcappShowPCTurnstile();
              return done('check');
            }
            syncCaptchaSoon();
            if (canFallback()) return fallback();
            done('err:' + msg);
          };
          $(document).on('ajaxSend.dcapprun', function (e, xhr, opt) {
            if (!ours(opt)) return;
            activeRequest = xhr;
            requested = true;
            clearTimeout(timer);
            timer = setTimeout(function () { done('err:디시가 응답하지 않아요'); }, 20000);
          });
          $(document).on('ajaxError.dcapprun', function (e, xhr, opt) {
            if (!ours(opt)) return;
            var blocked = ipNotice(xhr.responseText);
            if (blocked) done('err:' + blocked);
          });
          $(document).on('ajaxSuccess.dcapprun', function (e, xhr, opt) {
            if (!ours(opt)) return;
            var res = String(xhr.responseText || '').trim(), ok = res === 'ok';
            if (!ok && res.charAt(0) === '{') { try { ok = JSON.parse(res).result === 'ok'; } catch (x) {} }
            if (placed && placed.intercept && placed.intercept(ok)) return;      // 더블콘 첫 번째(미리보기) 응답
            if (ok) {
              window.__dcappLastPCTurnstileRetry = null;
              closePCTurnstile();
              var row = isReply && cmtUL.querySelector('li.dcm-reply');
              if (row && !(row.querySelector('textarea') || {}).value) row.remove();
              if (o.first && res !== 'ok' && typeof window.comment_refresh === 'function') { try { window.comment_refresh(); } catch (x) {} }
              window.dispatchEvent(new CustomEvent('dcapp-pc-cmtdone', { detail: sentNick }));
              postApp('cmtok');
              done('sent');
            } else if (res.indexOf('false||captcha') !== 0) {
              var blocked = ipNotice(res);
              if (blocked) done('err:' + blocked);
              else if (canFallback()) fallback(); else done('err:디시 응답: ' + (res.slice(0, 80) || '비어 있음'));
            }
          });
          timer = setTimeout(function () { done('err:' + kind.name + ' 등록 요청이 시작되지 않았어요'); }, 25000);
          try {
            placed = kind.place(guide, o);
            placed.press.click();
          } catch (e) { done('err:' + e.message); }
        }
        if (o.target) openReply(o.target, function (memo) { send(memo, true); });
        else send(mainMemo(), false);
      });
    }
    window.__dcappPCDccon = function (o) {
      markTSSubmit();
      // 더블콘: 첫 번째 요청은 디시 화면의 미리보기용이라 보내지 않고 두 개를 한 번에 보냄 (확인 토큰을 한 번만 씀).
      // 디시가 받지 않으면 디시 화면과 같은 두 단계로 다시 보냄
      if (o.first && !o.twoStep) o = Object.assign({}, o, { resume: true });
      return pcRun(o, {
        name: '디시콘', url: '/dccon/insert_icon',
        ready: function () {
          var $ = window.jQuery, ev = $ && $._data && $._data(document, 'events');
          return !!(ev && ev.click && ev.click.some(function (h) { return h.selector === '.img_dccon'; }));
        },
        place: function (guide, o) {      // o: 이번 시도의 값 (이어 보내기면 resume)
          var $ = window.jQuery, made = [];
          function iconButton(pkg, detail) {
            var b = el('button', 'img_dccon');
            b.type = 'button';
            b.setAttribute('package_idx', pkg);
            b.setAttribute('detail_idx', detail);
            guide.appendChild(b);
            made.push(b);
            return b;
          }
          function check(id, on) {
            var c = document.getElementById(id);
            if (!c && on) {
              c = el('input'); c.type = 'checkbox'; c.id = id; c.style.display = 'none';
              guide.appendChild(c);
              made.push(c);
            }
            if (c) c.checked = on;
            return !!c;
          }
          function reset() {      // 디시가 쌓아 둔 더블콘 선택을 비움
            if (window.arr_package_idx) window.arr_package_idx.length = 0;
            if (window.arr_detail_idx) window.arr_detail_idx.length = 0;
          }
          $('#div_con').data('processing', false);
          reset();
          check('big_dcon', !!o.big);
          check('double_dcon', !!o.first);
          var second = iconButton(o.pkg, o.detail), press = second, waitingSecond = false, sentFirst = false;
          if (o.first && o.resume) {
            if (window.arr_package_idx && window.arr_detail_idx) { window.arr_package_idx.push(o.first.pkg); window.arr_detail_idx.push(o.first.detail); }
            sentFirst = true;
          } else if (o.first) {
            press = iconButton(o.first.pkg, o.first.detail);
            waitingSecond = true;
          }
          return {
            press: press,
            firstDone: function () { return sentFirst; },
            intercept: function (ok) {
              if (!waitingSecond || !ok) return false;
              waitingSecond = false;
              sentFirst = true;
              setTimeout(function () { $('#div_con').data('processing', false); second.click(); }, 50);
              return true;
            },
            cleanup: function () {
              made.forEach(function (b) { b.remove(); });
              reset(); check('big_dcon', false); check('double_dcon', false);
              var preview = document.getElementById('double_img'); if (preview) preview.innerHTML = '';
            }
          };
        }
      });
    };
    // 글자콘: 앱 화면의 글·색을 디시 PC 글자콘 창(#div_txtcon)에 넣고, 그 창의 등록 버튼을 누름
    function txtPanel() { return window.jQuery && typeof window.txtcon_sel_colors === 'function' ? document.getElementById('div_txtcon') : null; }
    function txtSwatches(section) {
      return section ? Array.prototype.map.call(section.querySelectorAll('.btn_color[data-color]'), function (b) {
        return { hex: b.getAttribute('data-color'), on: b.getAttribute('aria-pressed') === 'true' };
      }) : [];
    }
    window.__dcappPCTxtcon = {
      info: function () {
        var p = txtPanel();
        if (!p) return null;
        var sections = p.querySelectorAll('.txt_dccon_box .color_section'), recent = [];
        try {
          recent = (window.txtcon_recent_list() || []).map(function (x) { return typeof x === 'string' ? x : String((x && x.text) || ''); }).filter(Boolean);
        } catch (e) {}
        var input = document.getElementById('txtcon_input');
        return { bg: txtSwatches(sections[0]), font: txtSwatches(sections[1]), recent: recent,
                 max: (input && parseInt(input.getAttribute('data-limit'), 10)) || 20, text: input ? input.value : '' };
      },
      setText: function (text) {
        if (!txtPanel()) return '';
        var input = window.jQuery('#txtcon_input');
        input.val(text).trigger('input');
        return input.val();
      },
      setColor: function (kind, hex) {
        var p = txtPanel(), section = p && p.querySelectorAll('.txt_dccon_box .color_section')[kind === 'font' ? 1 : 0];
        var b = section && section.querySelector('.btn_color[data-color="' + hex + '"]');
        if (b) b.click();
        return !!b;
      },
      close: function () { if (txtPanel() && typeof window.txtcon_panel_close === 'function') window.txtcon_panel_close(); return true; },
      send: function (o) {
        return pcRun(o, {
          name: '글자콘', url: '/txtcon/insert',
          ready: function () { return !!txtPanel(); },
          place: function (guide) {
            var panel = txtPanel(), home = panel.parentNode;
            window.jQuery(panel).data('processing', false);
            guide.appendChild(panel);
            return { press: panel.querySelector('#btn_txtcon_submit'), cleanup: function () { home.appendChild(panel); } };
          }
        });
      }
    };

    // ----- 댓글 보안코드 -----
    // 코드가 필요한 갤러리는 PC 댓글창에 코드 그림·칸이 있음 → 미러 댓글칸에도 만들어 앱 입력창이 코드 칸을 띄우게 함
    function pcCaptcha(suffix) {
      var input = document.getElementById('code_' + suffix);
      if (!input || input.closest('[data-kcap-hide]')) return null;
      var scope = input.closest('.cmt_write_box') || input.parentNode.parentNode;
      var img = document.getElementById('kcaptcha_' + suffix) || document.getElementById('code_img_' + suffix);
      if (img && img.tagName !== 'IMG') img = img.querySelector('img');
      if (!img) img = scope.querySelector('img.kcaptcha, img.code_img, .code_img img, img[src*="kcaptcha"]');
      return { input: input, img: img };
    }
    // 그림을 다시 받으면 코드가 바뀌므로, PC가 이미 받은 그림을 그대로 옮겨 그림
    function copyImage(from, to) {
      if (!from) return;
      function draw() {
        if (!from.complete || !from.naturalWidth || !from.naturalHeight || /kcap_none/.test(from.src)) return;
        try {
          var c = document.createElement('canvas'); c.width = from.naturalWidth; c.height = from.naturalHeight;
          c.getContext('2d').drawImage(from, 0, 0);
          var url = c.toDataURL();
          if (to.getAttribute('src') !== url) to.setAttribute('src', url);
        } catch (e) {}
      }
      if (!from.__dcappCopy) { from.__dcappCopy = true; from.addEventListener('load', function () { syncCaptcha(); }); }
      draw();
    }
    function captchaRow(form, pcSuffix, formSuffix) {
      if (!form) return;
      var found = pcCaptcha(pcSuffix), row = form.querySelector('.code');
      if (!found) { if (row) row.remove(); return; }
      if (!row) {
        row = el('div', 'code', '<img alt="자동입력 방지코드"><button type="button" class="dcm-code-reload" aria-label="보안코드 새로고침">↻</button><input type="text" name="captcha_codeC' + formSuffix + '" placeholder="코드 입력" autocomplete="off">');
        var memo = form.querySelector('textarea');
        memo.parentNode.insertBefore(row, memo);
        // 대댓글 대상이 바뀌거나 PC 양식이 교체되면 현재 원본을 다시 찾는다.
        function reloadCode(e) {
          e.preventDefault();
          e.stopPropagation();
          var f = pcCaptcha(row.dataset.pcSuffix);
          if (!f || !f.img) return;
          var box = f.img.parentElement.closest('.code_img, .cmt_write_box') || f.img.parentElement;
          var reload = document.getElementById('captcha_reload_' + row.dataset.pcSuffix) ||
            box.querySelector('.captcha_reload, [class*="kcaptcha_reload"], .code_img [class*="reload"]');
          var control = reload || f.img;
          // type을 생략한 새로고침 버튼도 댓글 양식을 제출하지 않도록 한다.
          if (control.type === 'submit' || control.type === 'image') {
            control.addEventListener('click', function (event) { event.preventDefault(); }, { once: true });
          }
          control.click();
        }
        row.querySelector('img').addEventListener('click', reloadCode);
        row.querySelector('.dcm-code-reload').addEventListener('click', reloadCode);
      }
      if (row.dataset.pcSuffix !== String(pcSuffix)) row.dataset.pcSuffix = pcSuffix;
      copyImage(found.img, row.querySelector('img'));
    }
    function syncCaptcha() {
      captchaRow(wb.querySelector('form'), no, '');
      var reply = cmtUL.querySelector('li.dcm-reply');
      if (!reply) return;
      var target = reply.getAttribute('data-target');
      var src = document.getElementById('comment_li_' + target) || document.getElementById('reply_li_' + target);
      var list = src && src.closest('ul.reply_list');
      captchaRow(reply.querySelector('form'), list ? list.getAttribute('p-no') : target, '_reple');
    }
    // 등록이 거절된 뒤 디시가 코드 칸을 새로 꺼내는 경우(kcap)
    function syncCaptchaSoon() { [300, 1200].forEach(function (ms) { setTimeout(syncCaptcha, ms); }); }
    if (window.jQuery) window.jQuery(document).ajaxSuccess(function (e, xhr, opt) {
      if (opt && String(opt.url).indexOf('/board/forms/comment_submit') >= 0 && /^\s*false/.test(xhr.responseText || '')) syncCaptchaSoon();
    });

    window.comment_write_ok = function (form) {
      var suf = form.id === 'comment_write_reple' ? '_reple' : '';
      var values = { useGalleryNick: form.dataset.useGalleryNick == null ? null : form.dataset.useGalleryNick === 'Y',
                     memo: (form.querySelector('textarea') || {}).value || '',
                     nick: (form.querySelector('#comment_nick' + suf) || {}).value || '', pw: (form.querySelector('#comment_pw' + suf) || {}).value || '',
                     code: (form.querySelector('input[name="captcha_codeC' + suf + '"]') || {}).value || '' };
      if (!values.memo.trim()) return false;
      if (suf) submitReply(form.getAttribute('data-target'), values);
      else { var pm = mainMemo(); if (pm) submitPC(pm, values, false); }
      return false;
    };
    // '@닉네임'을 누르면 그 댓글로 (디시의 focusComment는 숨긴 PC 댓글창을 움직임)
    root.addEventListener('click', function (e) {
      var a = e.target && e.target.closest ? e.target.closest('a.mention') : null;
      if (!a) return;
      e.preventDefault(); e.stopPropagation();
      var m = /focusComment\((\d+)\)/.exec(a.getAttribute('href') || '');
      var li = m && cmtUL.querySelector('li[no="' + m[1] + '"]');
      if (!li) return;
      li.scrollIntoView({ block: 'center', behavior: 'smooth' });
      li.style.transition = 'opacity .25s'; li.style.opacity = '.35';
      setTimeout(function () { li.style.opacity = ''; }, 450);
    }, true);
    // onsubmit 속성이 이미 처리했으면 두 번 보내지 않음
    root.addEventListener('submit', function (e) { if (e.defaultPrevented) return; e.preventDefault(); window.comment_write_ok(e.target); });

    // ----- 댓글 수정 -----
    // 요청을 만들지 않고 디시 comment_edit.js를 그대로 씀: PC 댓글에 수정 칸을 열고, 글을 넣고, 저장을 누름 (mode=com_modify, 보안 확인도 디시가 처리)
    var editing = null;      // { no, box }
    function pcInfo(cno) {
      var li = document.getElementById('comment_li_' + cno) || document.getElementById('reply_li_' + cno);
      return li && li.querySelector(':scope > .cmt_info, :scope > .reply_info');
    }
    // 내 댓글(15분 안)에만 있는, 원래 글을 가진 수정 버튼
    function modifySource(info) {
      var b = info && info.querySelector('.btn_cmt_more[data-modify-remain], .btn_cmt_modify[data-modify-remain]');
      return b && +b.getAttribute('data-modify-remain') > 0 ? b : null;
    }
    function closeEdit() {
      if (editing) editing.box.remove();
      editing = null;
    }
    function openEdit(row) {
      var cno = row.getAttribute('no'), src = modifySource(pcInfo(cno));
      if (!src) { alert('이 댓글은 수정할 수 없어요'); return; }
      closeEdit();
      var box = el('div', 'comment-edit', '<textarea class="comment-edit-caption" maxlength="400"></textarea><div><button type="button" class="cmt-edit-cancel">취소</button><button type="button" class="cmt-edit-save">저장</button></div>');
      box.querySelector('textarea').value = src.getAttribute('data-modify-text') || '';
      row.appendChild(box);
      editing = { no: cno, box: box };
      box.querySelector('textarea').focus();
    }
    function saveEdit(cno, text) {
      var info = pcInfo(cno), src = modifySource(info);
      if (!src) { alert('작성 후 15분이 지난 댓글은 수정할 수 없어요'); return; }
      var old = document.querySelector('.cmt_edit .btn_cmt_edit_cancel');
      if (old) old.click();
      // 디시가 처리하는 '⋯ → 수정' 누르기 모양을 잠깐 만들어 눌러 수정 칸을 엶 (아이콘만 있는 갤러리도 같은 길로)
      var temp = el('span', 'cmt_mdf_del', '<button type="button" class="btn_cmt_more"></button><div class="cmt_option"><button type="button" class="btn_cmt_modify"></button></div>');
      ['data-no', 'data-modify-remain', 'data-modify-text', 'data-seen'].forEach(function (a) {
        if (src.hasAttribute(a)) temp.firstChild.setAttribute(a, src.getAttribute(a));
      });
      info.appendChild(temp);
      temp.querySelector('.btn_cmt_modify').click();
      temp.remove();
      var area = info.querySelector('.cmt_edit textarea'), save = info.querySelector('.cmt_edit .btn_cmt_edit_save');
      if (!area || !save) { alert('수정 칸을 열지 못했어요'); return; }
      area.value = text;
      pending = null;
      window.__dcappLastPCTurnstileRetry = function () { saveEdit(cno, text); };
      save.click();
    }
    if (window.jQuery) window.jQuery(document).ajaxSuccess(function (e, xhr, opt) {
      if (!opt || String(opt.url).indexOf('/board/forms/comment_submit') < 0 || String(opt.data || '').indexOf('mode=com_modify') < 0) return;
      if (/^\s*false/.test(xhr.responseText || '')) return;
      window.__dcappLastPCTurnstileRetry = null;
      closePCTurnstile();
      closeEdit();
    });

    // 열린 댓글 ⋯ 메뉴 모두 닫기 (수정 누름·문서 바깥 누름 공통)
    function closeCmtMenus() {
      if (cmtUL) cmtUL.querySelectorAll('.dcm-more-wrap.open').forEach(function (w) { w.classList.remove('open'); });
    }
    document.addEventListener('click', function (e) {
      if (!e.target || !e.target.closest || e.target.closest('.dcm-more-wrap')) return;
      closeCmtMenus();
    });

    // ----- 사진 번호·사진 댓글 -----
    // 모바일 디시와 같은 DOM(.imgwrap > 댓글 버튼·번호, 그 뒤 .img-comment 패널)을 새로 그려 앱의 사진 댓글 스타일·숨김 설정·열고 닫기를 그대로 씀.
    // 데이터는 디시 PC 스크립트(getImageComment 등)가 숨은 PC 칸(.img_area > .img_comment)에 그린 것을 읽고, 쓰기·지우기는 PC 버튼을 대신 누름.
    var imgState = {}, imgSig = {}, imgBusy = false, imgQueued = false;
    function areaMedia(area) { return area.querySelector('.imgwrap img[data-fileno], .imgwrap video[data-fileno]'); }
    function areaOf(fno) {
      var m = thumbIn.querySelector('img[data-fileno="' + fno + '"], video[data-fileno="' + fno + '"]');
      return m && m.closest('.img_area');
    }
    function pcLoadImg(fno, page) {
      var area = areaOf(fno), m = area && areaMedia(area);
      if (!m || typeof window.getImageComment !== 'function') return;
      try { bImageCommentShow = true; } catch (e) {}      // 디시 전체 설정에서 사진 댓글을 꺼 둔 경우에도 눌렀을 때는 불러옴
      window.getImageComment(window.jQuery(m), page || 1);
    }
    window.imgCommentOpen = function (fno) {
      var st = imgState[fno] || (imgState[fno] = {});
      st.open = true; st.page = 1; st.loaded = false;
      pcLoadImg(fno, 1);
      queueImg();
    };
    window.imgCommentClose = function (fno) {
      var st = imgState[fno] || (imgState[fno] = {});
      st.open = false;
      var area = areaOf(fno), toggle = area && area.querySelector('.btn_img_cmt_toggle');
      if (toggle) toggle.click();      // 디시도 미리보기로 되돌림
      queueImg();
    };
    window.img_comment_list = function (fno) {
      var st = imgState[fno] || (imgState[fno] = {});
      st.loaded = false;
      pcLoadImg(fno, st.page || 1);
    };
    window.closeTipbox = function () {
      try { localStorage.setItem('dcapp_pc_imgtip', '1'); } catch (e) {}
      document.querySelectorAll('#img_num_tipbox').forEach(function (b) { b.remove(); });
    };
    function imgComments(area) {
      var c = area.querySelector(':scope > .img_comment');
      if (!c) return { mode: 'none', items: [], count: 0 };
      // 댓글이 없는 사진은 open 클래스 없이 comment_count·쓰기 칸만 있는 상자를 만듦 → 펼친 상태로 봄 (미리보기에는 comment_count가 없음)
      var open = c.classList.contains('open') || !!c.querySelector('.comment_count');
      var items = [];
      Array.prototype.forEach.call(c.querySelectorAll('ul.cmt_list > li[id^="img_comment_li_"]'), function (li) {
        var info = li.querySelector('.cmt_info') || li, w = writerParts(info.querySelector('.gall_writer'));
        var p = info.querySelector('.usertxt'), body = '';
        if (p) body = p.innerHTML;
        else {
          var media = info.querySelector('.comment_dccon img, .comment_dccon video');
          if (media) body = media.outerHTML.replace(/ on\w+="[^"]*"/g, '');
        }
        items.push({ no: li.id.replace(/\D+/g, ''), nick: w.nick, ip: w.ip, uid: w.uid, icon: w.icon, body: body,
          date: t(info.querySelector('.date_time')).replace(/(\d{2}:\d{2}):\d{2}/, '$1'), canDel: !!li.querySelector('.btn_img_cmt_delete') });
      });
      var cnt = c.querySelector('.comment_count');
      var pages = Array.prototype.map.call(c.querySelectorAll('.cmt_paging a, .cmt_paging em'), function (a) { return { n: t(a), on: a.tagName === 'EM' }; });
      return { mode: open ? 'open' : 'fold', items: items, count: cnt ? (parseInt(cnt.getAttribute('data-count'), 10) || items.length) : items.length, pages: pages };
    }
    function imgItemHTML(it) {
      return '<li class="comment" id="img_comment_cnt_' + it.no + '" no="' + it.no + '" data-type="2"><div class="ginfo-area"><button type="button" class="nick">' + esc(it.nick) + '</button>' +
        (it.ip ? '<span class="ip blockCommentIp">(' + esc(it.ip) + ')</span>' : '') +
        (it.uid ? '<a href="https://gallog.dcinside.com/' + esc(it.uid) + '">' + it.icon + '<span class="blockCommentId" style="display:none" data-info="' + esc(it.uid) + '"></span></a>' : '') + '</div>' +
        '<p class="txt">' + it.body + '</p><span class="date">' + esc(it.date) + '</span>' +
        (it.canDel ? '<div class="comment-del"><button type="button" class="btn-ico-cmtdel" data-img-del="' + it.no + '"></button></div>' : '') + '</li>';
    }
    function imgFormHTML(fno, area) {
      var box = document.getElementById('img_cmt_write_box_' + fno);
      if (!box) return '';
      var anon = !!(document.getElementById('img_cmt_name_' + fno) || document.getElementById('img_cmt_password_' + fno));
      // id는 모바일 디시와 같게: 본문 댓글칸을 화면 아래에 고정하는 규칙이 이 id로 사진 댓글칸을 빼므로, 없으면 사진 댓글 폼이 아래에 겹쳐 뜸
      return '<div class="comment-write-btm" id="img_comment_write_div' + fno + '"><div class="comment-write"><form class="dcm-img-form" data-fno="' + fno + '">' +
        (anon ? '<div class="who"><input type="text" class="ipt" name="nick" maxlength="20" placeholder="닉네임"><input type="password" class="ipt" name="pw" maxlength="20" placeholder="비밀번호"></div>' : '') +
        '<textarea class="comment-edit-caption" name="memo" maxlength="400" placeholder="댓글을 입력해주세요."></textarea>' +
        '<div class="btm-wrt-btns"><div class="rt"><button type="submit" class="btn-comment-write">등록</button></div></div></form></div></div>';
    }
    function renderImages() {
      imgBusy = true;
      try {
        var tip = false, tipDone = false;
        try { tipDone = localStorage.getItem('dcapp_pc_imgtip') === '1'; } catch (e) {}
        Array.prototype.forEach.call(thumbIn.querySelectorAll('.img_area'), function (area) {
          var wrap = area.querySelector(':scope > .imgwrap'), media = wrap && wrap.querySelector('img, video');
          if (!media || !wrap) return;
          var fno = media.getAttribute('data-fileno') || '', n = (wrap.className.match(/(?:^|\s)no(\d+)(?:\s|$)/) || [])[1] || (area.className.match(/(?:^|\s)no(\d+)(?:\s|$)/) || [])[1] || '';
          // 사진 위: 번호 · 안내 말풍선(처음 한 번) · 댓글 버튼(사진 댓글을 지원하는 사진만 = data-fileno 있는 사진)
          var btn = fno ? wrap.querySelector(':scope > button.btn-imgcomment') : true;
          if (!btn) {
            btn = el('button', 'btn-imgcomment', '댓글'); btn.type = 'button'; btn.id = 'img_comment_open_btn' + fno;
            btn.setAttribute('onclick', 'imgCommentOpen(' + fno + ')');
            wrap.appendChild(btn);
          }
          var num = wrap.querySelector(':scope > span.num:not(.img)');
          if (!num) { num = el('span', 'num', ''); wrap.appendChild(num); }
          if (n && num.textContent !== n) num.textContent = n;
          if (!tip && !tipDone) {
            tip = true;
            var tipSeen = false;
            try { tipSeen = !!localStorage.getItem('dcapp-imgtip'); } catch (e) {}
            if (!tipSeen && !document.getElementById('img_num_tipbox')) {
              wrap.appendChild(el('div', 'tip_box2', '<div class="inner"><p class="txt">전체 서비스 설정에서 이미지 순서를<br>ON/OFF 할 수 있습니다.</p></div>'));
              wrap.lastChild.id = 'img_num_tipbox'; wrap.lastChild.setAttribute('onclick', 'closeTipbox()');
              // 처음 한 번만 잠깐 보이고 사라짐 (누르지 않으면 계속 사진을 가렸음)
              try { localStorage.setItem('dcapp-imgtip', '1'); } catch (e) {}
              setTimeout(function () { var box = document.getElementById('img_num_tipbox'); if (box) box.remove(); }, 4000);
            }
          }
          if (!fno) return;      // 사진 댓글을 지원하지 않는 사진
          // 사진 댓글 칸
          var st = imgState[fno] || {}, data = imgComments(area);
          var panel = document.getElementById('img_comment_div' + fno);
          var show = st.open || (data.mode !== 'none' && data.items.length > 0);
          if (!show) { if (panel) { panel.remove(); delete imgSig[fno]; } return; }
          var openData = st.open && data.mode === 'open';
          if (st.open && data.mode !== 'open' && !st.loaded) { st.loaded = true; imgState[fno] = st; pcLoadImg(fno, st.page || 1); }
          var sig = JSON.stringify([st.open, openData, data.count, data.items, data.pages, !!document.getElementById('img_cmt_write_box_' + fno)]);
          if (panel && imgSig[fno] === sig) return;
          var scrollKeep = panel ? panel.querySelector('textarea') : null, typed = scrollKeep ? scrollKeep.value : '';
          var previewHTML = '', listHTML = '';
          if (data.items.length) {
            var src = data.items.slice(0, 3);
            previewHTML = '<div class="all-comment preview" onclick="imgCommentOpen(' + fno + ')"' + (st.open ? ' style="display:none"' : '') + '><ul class="all-comment-lst">' +
              src.map(function (it) { return '<li class="comment"><p class="txt">' + it.body + '</p></li>'; }).join('') + '</ul></div>';
          }
          var pg = data.pages.length > 1 ? '<div class="paging alg-ct dcm-cpage">' + data.pages.map(function (p) {
            return p.on ? '<strong>' + esc(p.n) + '</strong> ' : '<a href="javascript:;" data-img-page="' + esc(p.n) + '">' + esc(p.n) + '</a> ';
          }).join('') + '</div>' : '';
          listHTML = '<div class="all-comment list"' + (st.open ? '' : ' style="display:none"') + '>' +
            '<div class="all-comment-tit flex"><div class="tit-box"><a href="javascript:;" class="tit" data-img-reload="' + fno + '">댓글<span class="ct img_comment_total dcapp-ct">' + (openData ? data.count : '…') + '</span><span class="sp-reload">새로고침</span></a></div>' +
            '<div class="rt"><a href="javascript:;" class="comment-close" data-img-close="' + fno + '">댓글닫기</a></div></div>' +
            '<ul class="all-comment-lst">' + (openData ? data.items.map(imgItemHTML).join('') : '<li class="comment"><p class="txt">불러오는 중…</p></li>') + '</ul>' + pg +
            (openData ? imgFormHTML(fno, area) : '') + '</div>';
          if (!panel) { panel = el('div', 'img-comment'); panel.id = 'img_comment_div' + fno; area.appendChild(panel); }
          panel.innerHTML = previewHTML + listHTML;
          imgSig[fno] = sig;
          var nt = panel.querySelector('textarea'); if (nt && typed) nt.value = typed;      // 다시 그려도 쓰던 글은 유지
        });
      } finally { imgBusy = false; }
    }
    function queueImg() { if (imgQueued) return; imgQueued = true; setTimeout(function () { imgQueued = false; renderImages(); }, 120); }
    new MutationObserver(function (list) {
      if (imgBusy) return;
      // 앱이 그린 사진 댓글 칸·버튼 안의 변화만이면 무시 (PC 쪽 변화와 새 사진 감싸기에만 반응)
      if (list.every(function (m) { return m.target.nodeType === 1 && m.target.closest && m.target.closest('.img-comment, .btn-imgcomment, .tip_box2'); })) return;
      queueImg();
    }).observe(thumbIn, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
    // 사진 댓글 등록: PC 사진 댓글 칸에 값을 넣고 PC 등록 버튼을 누름. 보안 확인 위젯은 본문 댓글과 같은 것을 같이 씀
    window.ts_img_load = function (fno) {
      if (!window.ts_cmt) return;
      loadTurnstile();
      try { ts_img[String(fno)] = window.ts_cmt; } catch (e) {}
    };
    function submitImg(fno, values) {
      var box = document.getElementById('img_cmt_write_box_' + fno);
      var btn = box && box.querySelector('.btn_image_comment');
      if (!box || !btn) { alert('사진 댓글 칸을 열지 못했어요'); return; }
      var name = document.getElementById('img_cmt_name_' + fno), pw = document.getElementById('img_cmt_password_' + fno), memo = document.getElementById('img_cmt_memo_' + fno), code = document.getElementById('code_' + fno);
      if (name && values.nick) {
        var gall = document.getElementById('gall_nick_name_' + fno), useGall = gall && gall.value === values.nick ? 'Y' : 'N';
        if (typeof window.use_gall_nick_name_img === 'function') { try { window.use_gall_nick_name_img(useGall, 'img_comment', fno, false); } catch (e) {} }
        var flag = document.getElementById('use_gall_nick'); if (flag) flag.value = useGall;
        setVal(name, values.nick);
      }
      if (pw && values.pw) setVal(pw, values.pw);
      if (code && values.code) setVal(code, values.code);
      setVal(memo, values.memo);
      // 디시 사진 댓글 등록은 #check_6~10 값에 .trim()을 부름 → 칸이 없는 화면에서는 예외로 멈추므로 빈 칸을 보충
      for (var ck = 6; ck <= 10; ck++) {
        if (!document.getElementById('check_' + ck)) { var hid = document.createElement('input'); hid.type = 'hidden'; hid.id = 'check_' + ck; hid.value = ''; box.appendChild(hid); }
      }
      window.__dcappLastPCTurnstileRetry = function () { submitImg(fno, values); };
      imgPendingPost = fno;
      btn.click();
    }
    var imgPendingPost = null;
    if (window.jQuery) window.jQuery(document).ajaxSuccess(function (e, xhr, opt) {
      if (!opt || String(opt.url).indexOf('/board/forms/image_comment_submit') < 0 || imgPendingPost === null) return;
      var ok = false, why = String(xhr.responseText || '');
      try { var r = JSON.parse(why); ok = r.status === 'success'; why = Object.keys(r).map(function (k) { return typeof r[k] === 'string' ? r[k] : ''; }).join(' '); } catch (x) {}
      if (!ok) { postApp('cmtfail', { res: why.slice(0, 300) }); return; }
      var fno = imgPendingPost; imgPendingPost = null;
      window.__dcappLastPCTurnstileRetry = null;
      closePCTurnstile();
      var ta = document.querySelector('#img_comment_div' + fno + ' textarea'); if (ta) ta.value = '';
      var st = imgState[fno] || (imgState[fno] = {}); st.open = true; st.loaded = true;
      postApp('imgcmtok');
      queueImg();
    });
    function deleteImgComment(fno, cno) {
      var li = document.getElementById('img_comment_li_' + cno), btn = li && li.querySelector('.btn_img_cmt_delete');
      if (!btn) { alert('이 댓글은 지울 수 없어요'); return; }
      btn.click();
      var tries = 0, timer = setInterval(function () {
        var input = li.querySelector('#img_cmt_password');
        if (input) {
          clearInterval(timer);
          var saved = ((ANON.anonG || {})[gid] || {}).pw || (ANON.anon || {}).pw || '';
          var pwd = window.prompt('댓글 비밀번호', saved);
          if (pwd === null) { var close = li.querySelector('.btn_img_cmtpw_close'); if (close) close.click(); return; }
          setVal(input, pwd);
          var ok = li.querySelector('.img_cmt_pwd_ok, .btn_ok.image_comment'); if (ok) ok.click();
        } else if (++tries > 10) clearInterval(timer);      // 비밀번호 칸이 없으면 디시가 바로 지움(내 댓글)
      }, 150);
    }
    thumbIn.addEventListener('click', function (e) {
      var tg = e.target.closest ? e.target : null;
      if (!tg) return;
      var del = tg.closest('[data-img-del]');
      if (del) { e.preventDefault(); e.stopPropagation(); deleteImgComment(del.closest('.img-comment').id.replace('img_comment_div', ''), del.getAttribute('data-img-del')); return; }
      var reload = tg.closest('[data-img-reload]');
      if (reload) { e.preventDefault(); e.stopPropagation(); window.img_comment_list(reload.getAttribute('data-img-reload')); return; }
      var close = tg.closest('[data-img-close]');
      if (close) { e.preventDefault(); e.stopPropagation(); window.imgCommentClose(close.getAttribute('data-img-close')); return; }
      var pg = tg.closest('[data-img-page]');
      if (pg) {
        e.preventDefault(); e.stopPropagation();
        var fno = pg.closest('.img-comment').id.replace('img_comment_div', ''), st = imgState[fno] || (imgState[fno] = {});
        st.page = parseInt(pg.getAttribute('data-img-page'), 10) || 1; st.loaded = true;
        pcLoadImg(fno, st.page);
      }
    }, true);
    thumbIn.addEventListener('submit', function (e) {
      var form = e.target.closest ? e.target.closest('form.dcm-img-form') : null;
      if (!form) return;
      e.preventDefault(); e.stopPropagation();
      var v = { memo: (form.querySelector('textarea') || {}).value || '', nick: (form.querySelector('[name=nick]') || {}).value || '', pw: (form.querySelector('[name=pw]') || {}).value || '',
                code: (form.querySelector('[name=code]') || {}).value || '' };
      if (!v.memo.trim()) { alert('내용을 입력해 주세요'); return; }
      submitImg(form.getAttribute('data-fno'), v);
    }, true);
    queueImg();

    // 댓글 글자를 누르면 그 아래에 답글 칸 (모바일과 같음)
    cmtUL.addEventListener('click', function (e) {
      var modBtn = e.target.closest('.cmt-mod-btn');
      if (modBtn) { e.preventDefault(); e.stopPropagation(); closeCmtMenus(); openEdit(modBtn.closest('li')); return; }
      if (e.target.closest('.comment-edit')) {
        e.preventDefault(); e.stopPropagation();
        if (e.target.closest('.cmt-edit-cancel')) closeEdit();
        else if (e.target.closest('.cmt-edit-save') && editing) {
          var value = editing.box.querySelector('textarea').value.trim();
          if (value) saveEdit(editing.no, value); else alert('내용을 입력해 주세요');
        }
        return;
      }
      var moreBtn = e.target.closest('.dcm-cmt-more-btn');
      if (moreBtn) {
        e.preventDefault(); e.stopPropagation();
        var wrap = moreBtn.closest('.dcm-more-wrap');
        var wasOpen = wrap && wrap.classList.contains('open');
        cmtUL.querySelectorAll('.dcm-more-wrap.open').forEach(function (w) { w.classList.remove('open'); });
        if (wrap && !wasOpen) wrap.classList.add('open');
        return;
      }
      if (!e.target.closest('.dcm-more-wrap')) {
        cmtUL.querySelectorAll('.dcm-more-wrap.open').forEach(function (w) { w.classList.remove('open'); });
      }
      var delBtn = e.target.closest('.btn-ico-cmtdel, .dcm-more-del');
      if (delBtn) {
        e.preventDefault(); e.stopPropagation();
        cmtUL.querySelectorAll('.dcm-more-wrap.open').forEach(function (w) { w.classList.remove('open'); });
        deleteComment(delBtn.closest('li').getAttribute('no'));
        return;
      }
      if (e.target.closest('a, button, img, video, iframe, textarea, input, .ginfo-area, .dcapp-collapsed')) return;
      var li = e.target.closest('li.comment, li.comment-add'); if (!li || !li.getAttribute('no')) return;
      var old = cmtUL.querySelector('li.dcm-reply');
      var same = old && old.getAttribute('data-target') === li.getAttribute('no');
      // 앱 댓글 입력창을 쓰면 답글 칸은 숨어 있고 누를 때마다 입력창이 열려야 함 → 같은 댓글을 다시 눌러도 칸을 지우지 않음
      if (same && document.documentElement.classList.contains('dcapp-nc')) return;
      if (old) old.remove();
      if (same) return;
      var r = el('li', 'comment-add dcm-reply', '<div class="comment-write-btm dcm-reply-btm">' + formHTML('_reple', 'comment_write_reple') + '</div>');
      r.setAttribute('data-target', li.getAttribute('no'));
      // 디시 모바일과 같은 ID → 댓글을 누르면 앱 입력창이 바로 뜨고(답글 칸은 숨김), 원본 앱의 답글 처리가 그대로 동작
      r.id = 'comment_addDiv' + li.getAttribute('ch');
      r.querySelector('form').setAttribute('data-target', li.getAttribute('no'));
      li.parentNode.insertBefore(r, li.nextSibling);
      // 코드가 필요한 갤러리는 답글 코드도 PC 답글 칸을 열어야 생김
      if (pcCaptcha(no)) openReply(li.getAttribute('no'), function () { setTimeout(syncCaptcha, 300); });
    });
    function deleteComment(cno) {
      var li = document.getElementById('comment_li_' + cno) || document.getElementById('reply_li_' + cno);
      var btn = li && li.querySelector('.btn_cmt_delete');
      if (!btn) { alert('이 댓글은 지울 수 없어요'); return; }
      btn.click();
      var tries = 0, timer = setInterval(function () {
        var i = document.getElementById('cmt_password');
        if (i) {
          clearInterval(timer);
          var saved = ((ANON.anonG || {})[gid] || {}).pw || (ANON.anon || {}).pw || '';
          var pw = window.prompt('댓글 비밀번호', saved);
          if (pw === null) return;
          setVal(i, pw);
          var ok = i.parentElement.querySelector('.btn_ok'); if (ok) ok.click();
        } else if (++tries > 10) clearInterval(timer);
      }, 150);
    }

    // PC 댓글(비동기로 불러옴)을 모바일 모양으로
    // 글쓴이 댓글 판별: 고닉·반고닉은 아이디가 글쓴이와 같을 때. 유동은 통신사·공용 IP가 겹치므로 IP·닉네임으로 맞추지 않고 디시가 '글쓴'을 붙인 댓글만
    // (갤닉 유동: <span class="nickname me"><em><span class="font_grey">글쓴</span> 해갤러</em>…, 익명 갤러리: <span class="nickname an">글쓴 퓨붕이</span>)
    // 닉네임에 직접 '글쓴'을 써 넣은 사람은 위 표시용 태그가 없으므로 걸리지 않음
    function byAuthor(gw) {
      if (!gw) return false;
      var uid = gw.getAttribute('data-uid') || '';
      if (uid) {
        var head = document.querySelector('.gallview_head .gall_writer');
        return !!head && head.getAttribute('data-uid') === uid;
      }
      var mark = gw.querySelector('.nickname em > span.font_grey');
      if (mark && t(mark) === '글쓴') return true;
      var an = gw.querySelector('.nickname.an');
      return !!an && !gw.getAttribute('data-ip') && /^글쓴\s/.test(t(an));
    }
    function commentLi(src, reply, i) {
      var info = src.querySelector(':scope > .cmt_info, :scope > .reply_info') || src;
      var gw = info.querySelector('.gall_writer'), w = writerParts(gw);
      var author = byAuthor(gw);
      // 차단·메모·답글에서 읽는 .nick에는 배지를 넣지 않는다. 익명 갤러리는 표시명에 이미 '글쓴'이 포함된다.
      var badge = author && !(gw.querySelector('.nickname.an') && /^글쓴\s/.test(w.nick))
        ? '<span class="dcm-author">글쓴</span>' : '';
      var li = el('li', reply ? 'comment-add' : 'comment');
      var cnoEl = info.querySelector('.btn_cmt_more[data-no], .btn_cmt_modify[data-no], .btn_cmt_delete[data-no]');
      var cno = (src.id && (src.id.match(/\d+$/) || [])[0])
        || src.getAttribute('data-no') || src.getAttribute('no')
        || info.getAttribute('data-no') || info.getAttribute('no')
        || (info.id && (info.id.match(/\d+$/) || [])[0])
        || (cnoEl && cnoEl.getAttribute('data-no'))
        || '';
      li.setAttribute('no', cno); li.setAttribute('ch', String(i));
      if (author) li.classList.add('on');
      var p = info.querySelector('.usertxt'), body = '';
      // 디시콘·글자콘 대댓글의 '@닉네임'은 본문 상자 밖에 따로 있음 → 앞에 붙임
      var outer = info.querySelector('a[class*="mention"]');
      var mentionHTML = outer && !outer.closest('.usertxt, .comment_dccon') ? outer.outerHTML + ' ' : '';
      // 글자콘: 그림이 아니라 글 상자(div)라 따로 가져옴 (두 개짜리는 .double_txtcon으로 묶임)
      var tx = info.querySelector('.comment_dccon .double_txtcon, .comment_dccon .coment_dccon_txt');
      if (tx) {
        body = mentionHTML + tx.closest('.comment_dccon').innerHTML;
        body = body.replace(/ on\w+="[^"]*"/g, '').replace(/ data-txtcon-sized="[^"]*"/g, '');
      } else if (p) {
        var pc = p.cloneNode(true);
        pc.querySelectorAll('.coment_dccon_info, .dccon_over_box, .btn_dccon_infoview, .over_alt').forEach(function (e) { e.remove(); });
        body = pc.innerHTML;
      } else {
        var media = info.querySelector('.comment_dccon img, .comment_dccon video');
        if (media) { body = mentionHTML; var all = info.querySelectorAll('.comment_dccon img.written_dccon, .comment_dccon video.written_dccon'); Array.prototype.forEach.call(all.length ? all : [media], function (m) { body += m.outerHTML.replace(/ on\w+="[^"]*"/g, ''); }); }
        var vr = info.querySelector('.cmt_txtbox iframe'); if (vr) body += vr.outerHTML;
        var dr = info.querySelector('.del_reply'); if (dr) body = esc(t(dr));
      }
      var canDel = !!info.querySelector('.btn_cmt_delete');
      var canEdit = !!modifySource(info);
      var dateStr = t(info.querySelector('.date_time')).replace(/(\d{2}:\d{2}):\d{2}/, '$1').replace(/수정됨(?=\S)/, '수정됨 ');
      var actionHTML = '';
      if (canEdit && canDel) {
        actionHTML = '<div class="dcm-more-wrap"><button type="button" class="dcm-cmt-more-btn" aria-label="댓글 메뉴">⋯</button><div class="dcm-more-pop"><button type="button" class="dcm-more-item cmt-mod-btn">수정</button><button type="button" class="dcm-more-item dcm-more-del">삭제</button></div></div>';
      } else if (canDel) {
        actionHTML = '<div class="comment-del"><button type="button" class="btn-ico-cmtdel"></button></div>';
      } else if (canEdit) {
        actionHTML = '<div class="dcm-more-wrap"><button type="button" class="dcm-cmt-more-btn" aria-label="댓글 메뉴">⋯</button><div class="dcm-more-pop"><button type="button" class="dcm-more-item cmt-mod-btn">수정</button></div></div>';
      }
      li.innerHTML = (w.nick || w.ip ? '<div class="ginfo-area">' + badge + '<button type="button" class="nick">' + esc(w.nick) + '</button>' + (w.ip ? '<span class="ip blockCommentIp">(' + esc(w.ip) + ')</span>' : '') +
        (w.uid ? '<a href="https://gallog.dcinside.com/' + esc(w.uid) + '">' + w.icon + '<span class="blockCommentId" style="display:none" data-info="' + esc(w.uid) + '"></span></a>' : '') + '</div>' : '') +
        '<p class="txt">' + body + '</p><span class="date">' + esc(dateStr) + '</span>' + actionHTML;
      // 대댓글 태그는 '@' 없이 닉네임만 (화면 표시만. 디시 원본·전송값·누르면 이동은 그대로)
      Array.prototype.forEach.call(li.querySelectorAll('.txt a.mention'), function (m) {
        var first = m.firstChild;
        if (first && first.nodeType === 3) first.nodeValue = first.nodeValue.replace(/^\s*@/, '');
      });
      return li;
    }
    function syncComments() {
      var items = Array.prototype.filter.call(document.querySelectorAll('.comment_wrap ul.cmt_list > li, .comment_wrap ul.reply_list > li'), function (li) {
        if (li.closest('.img_area, .img_comment, .img-comment')) return false;      // 사진 댓글은 아래 사진 댓글 칸이 따로 그림
        var gw = li.querySelector('.gall_writer');
        // 댓글돌이 같은 광고성 안내 줄은 아이디·IP가 없음. 익명 갤러리(닉네임에 .an)의 댓글도 둘 다 없으므로 남김
        if (gw && !gw.getAttribute('data-uid') && !gw.getAttribute('data-ip') &&
            (!gw.querySelector('.nickname.an') || /댓글돌이/.test(gw.getAttribute('data-nick') || ''))) return false;
        return !(li.querySelector('ul.reply_list') && !li.querySelector(':scope > .cmt_info')) && li.querySelector('.gall_writer, .del_reply');
      });
      var total = pcNum('[id^="comment_total_"]');
      var sig = total + '|' + items.map(function (li) { return li.id + ':' + li.textContent; }).join(',');   // 길이가 같은 수정도 알아채게 내용 전체
      if (sig !== lastSig) {
        lastSig = sig;
        var reply = cmtUL.querySelector('li.dcm-reply');
        cmtUL.innerHTML = '';
        items.forEach(function (src, i) { cmtUL.appendChild(commentLi(src, !!src.closest('ul.reply_list'), i + 1)); });
        // 쓰던 답글 칸은 그 댓글 바로 아래로 (순번이 바뀌므로 앱이 찾는 ID도 다시 맞춤). 맨 끝에 두면 앱이 답글 칸을 못 찾음
        if (reply) {
          var at = cmtUL.querySelector('li[no="' + reply.getAttribute('data-target') + '"]');
          if (at) { reply.id = 'comment_addDiv' + at.getAttribute('ch'); at.parentNode.insertBefore(reply, at.nextSibling); }
        }
        if (editing) {
          var row = cmtUL.querySelector('li[no="' + editing.no + '"]');
          if (row) row.appendChild(editing.box); else editing = null;
        }
        // 글자 크기는 디시 함수로 상자에 맞춤 (화면에 붙은 뒤에 재야 함)
        if (typeof window.txtcon_resize_all === 'function') setTimeout(function () { try { window.txtcon_resize_all(cmtUL); } catch (e) {} }, 60);
        cmtCountEl.textContent = '[' + total + ']';
        root.querySelectorAll('.dcm-cmt').forEach(function (n) { n.textContent = total; });
        // 댓글 쪽 번호
        var cp = box.querySelector('.dcm-cpage'); cp.innerHTML = '';
        var pages = document.querySelectorAll('.comment_wrap .cmt_paging a, .comment_wrap .cmt_paging em');
        if (pages.length > 1) Array.prototype.forEach.call(pages, function (a) {
          var b = el(a.tagName === 'EM' ? 'strong' : 'a', '', esc(t(a)));
          b.addEventListener('click', function (e) { e.preventDefault(); if (a.tagName !== 'EM') a.click(); });
          cp.appendChild(b); cp.appendChild(document.createTextNode(' '));
        });
      }
    }
    function syncVotes() {
      var pairs = [['#recomm_btn', '#recommend_view_up_' + no], ['#recomm_btn_member', '#recommend_view_up_fix_' + no], ['#nonrecomm_btn', '#recommend_view_down_' + no]];
      pairs.forEach(function (p) { var a = root.querySelector(p[0]), v = document.querySelector(p[1]); if (a && v && a.textContent !== t(v)) a.textContent = t(v); });
      var star = root.querySelector('#recommend_join'), pcStar = document.querySelector('.btn_recom_up');
      if (star && pcStar) star.classList.toggle('on', pcStar.classList.contains('on'));
      var rc = root.querySelector('.dcm-rec'), up = document.querySelector('#recommend_view_up_' + no);
      if (rc && up && rc.textContent !== t(up)) rc.textContent = t(up);
    }
    // 알림으로 들어온 댓글: 화면 가운데로 옮기고 1초 강조한 뒤 서서히 지움. 'ok' / 'miss'(못 찾음)
    window.__dcappFocusComment = async function (no, rgb, opt) {
      var targetNo = String(no || '').replace(/[^0-9]/g, '');
      if (!targetNo) return 'miss';
      var quick = !!(opt && opt.quick);
      function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
      function find() {
        return root.querySelector(
          'li.comment[no="' + targetNo + '"], li.comment-add[no="' + targetNo + '"], ' +
          'li.comment[data-no="' + targetNo + '"], li.comment-add[data-no="' + targetNo + '"], ' +
          '#comment_li_' + targetNo + ', #reply_li_' + targetNo
        );
      }
      function curPageLabel() {
        var s = root.querySelector('.dcm-cpage > strong');
        return s ? s.textContent.trim() : '';
      }
      function cmtSig() {
        var first = cmtUL.firstElementChild, last = cmtUL.lastElementChild;
        return cmtUL.children.length + '|' + (first ? first.getAttribute('no') : '') + '|' + (last ? last.getAttribute('no') : '');
      }
      var touched = false;
      function onTouch() { touched = true; }
      var events = ['touchstart', 'wheel', 'mousedown'];
      events.forEach(function (n) { window.addEventListener(n, onTouch, { passive: true, capture: true }); });
      try {
        try { syncComments(); } catch (e) {}
        if (!quick) {
          // 댓글은 글보다 늦게 옴. 다른 댓글은 그려졌는데 대상만 없으면 다른 댓글 쪽을 차례로 확인
          for (var i = 0; i < 24 && !find(); i++) {
            try { syncComments(); } catch (e) {}
            if (i >= 8 && root.querySelector('li.comment, li.comment-add')) break;
            await sleep(250);
          }
        }
        if (!find() && !quick) {
          function pageButtons() { return Array.prototype.slice.call(root.querySelectorAll('.dcm-cpage > *')); }
          var startLabel = curPageLabel();
          var visited = {};
          if (startLabel) visited[startLabel] = true;
          async function waitPageChange(prevPage, prevSig) {
            for (var j = 0; j < 14 && !find(); j++) {
              await sleep(200);
              try { syncComments(); } catch (e) {}
              var nowPage = curPageLabel(), nowSig = cmtSig();
              if ((prevPage && nowPage && nowPage !== prevPage) || (nowSig && nowSig !== prevSig)) {
                await sleep(150);
                try { syncComments(); } catch (e) {}
                return true;
              }
            }
            return false;
          }
          function go(label) {
            var b = pageButtons().filter(function (x) { return x.tagName === 'A' && x.textContent.trim() === label; })[0];
            if (b) { b.click(); return true; }
            return false;
          }
          var checked = 0;
          for (var groupHop = 0; groupHop < 3 && !find() && !touched && checked < 15; groupHop++) {
            var labels = pageButtons()
              .filter(function (b) { return b.tagName === 'A' && /^\d+$/.test(b.textContent.trim()) && !visited[b.textContent.trim()]; })
              .map(function (b) { return b.textContent.trim(); })
              .reverse();
            for (var p = 0; p < labels.length && !find() && !touched && checked < 15; p++) {
              var lbl = labels[p];
              visited[lbl] = true;
              checked++;
              var prevPage = curPageLabel(), prevSig = cmtSig();
              if (go(lbl)) await waitPageChange(prevPage, prevSig);
            }
            if (find() || touched || checked >= 15) break;
            // 10쪽 넘는 댓글은 이전/다음 묶음 화살표도 한 번 더 넘겨서 찾음
            var hopBtn = pageButtons().filter(function (b) {
              return b.tagName === 'A' && /^(이전|다음|<|>|‹|›|«|»)$/.test(b.textContent.trim());
            })[0];
            if (!hopBtn) break;
            var pPage = curPageLabel(), pSig = cmtSig();
            hopBtn.click();
            if (!(await waitPageChange(pPage, pSig))) break;
          }
          if (!find() && startLabel && checked > 0 && !touched) go(startLabel);
        }
        var li = find();
        if (!li || !li.offsetHeight) return 'miss';      // 지워졌거나 차단으로 가려진 댓글
        if (!document.getElementById('dcapp-alarm-cmt-css')) {
          var css = el('style');
          css.id = 'dcapp-alarm-cmt-css';
          css.textContent = 'html #dcapp-m li.dcapp-alarm-cmt{transition:background-color .8s,box-shadow .8s}' +
            'html #dcapp-m li.dcapp-alarm-cmt.dcapp-alarm-hl{background-color:rgba(var(--dcapp-alarm-rgb),.13)!important;box-shadow:inset 4px 0 0 rgb(var(--dcapp-alarm-rgb))!important}' +
            'html.darkmode #dcapp-m li.dcapp-alarm-cmt.dcapp-alarm-hl{background-color:rgba(var(--dcapp-alarm-rgb),.24)!important}';
          document.head.appendChild(css);
        }
        // 댓글 목록이 다시 그려지거나 위쪽 사진이 늦게 떠서 밀릴 수 있어 1초 동안 다시 맞춤 (화면을 건드리면 그만 옮김)
        for (var k = 0; k <= 8; k++) {
          li = find();
          if (li) {
            li.style.setProperty('--dcapp-alarm-rgb', rgb);
            li.classList.add('dcapp-alarm-cmt', 'dcapp-alarm-hl');
            if (!touched && (k === 0 || k === 3 || k === 7)) li.scrollIntoView({ block: 'center' });
          }
          await sleep(125);
        }
        li = find();
        if (li) {
          li.classList.remove('dcapp-alarm-hl');
          var gone = li;
          setTimeout(function () { gone.classList.remove('dcapp-alarm-cmt'); }, 900);
        }
        return 'ok';
      } finally {
        events.forEach(function (n) { window.removeEventListener(n, onTouch, { capture: true }); });
      }
    };

    // 글 하단 이전글 / 다음글 / 글목록 더보기 (숨겨진 PC 하단 목록이 늦게 로드되어도 sync에서 자동 갱신)
    var adjBox = el('div', 'dcm-adj');
    var adjSig = '';
    function buildAdj() {
      var rows = Array.prototype.slice.call(document.querySelectorAll('.gall_list tr.ub-content, .bottom_listwrap tr.ub-content')).filter(function (tr) {
        // 공지·설문·광고 줄은 앞뒤 글이 아님 (PC는 클래스 없이 말머리 칸이나 아이콘으로만 공지를 표시)
        if (isNotice(tr) || tr.classList.contains('ub-notice') || /^(공지|설문|AD)$/.test(t(tr.querySelector('td.gall_subject')))) return false;
        var a = tr.querySelector('.gall_tit a:not(.reply_numbox)');
        if (!a) return false;
        var n = tr.getAttribute('data-no') || t(tr.querySelector('.gall_num'));
        if (!/^\d+$/.test(n)) {
          var m = /[?&]no=(\d+)/.exec(a.getAttribute('href') || '');
          n = m ? m[1] : '';
        }
        if (!/^\d+$/.test(n)) return false;
        tr.__dcmNo = n;
        return true;
      });
      // 글 번호로 고름: 다음글은 지금보다 큰 번호 중 가장 가까운 것 (가장 최신 글이면 없음)
      var nextTr = null, prevTr = null, cur = Number(no);
      rows.forEach(function (tr) {
        var v = Number(tr.__dcmNo);
        if (v > cur && (!nextTr || v < Number(nextTr.__dcmNo))) nextTr = tr;
        if (v < cur && (!prevTr || v > Number(prevTr.__dcmNo))) prevTr = tr;
      });
      var sig = (nextTr ? nextTr.__dcmNo : '') + '|' + (prevTr ? prevTr.__dcmNo : '') + '|' + rows.length;
      if (sig === adjSig) return;
      adjSig = sig;
      var makeRow = function (label, tr) {
        if (!tr) return '';
        var a = tr.querySelector('.gall_tit a:not(.reply_numbox)');
        if (!a) return '';
        var href = a.getAttribute('href') || '';
        if (!href) return '';
        return '<a class="dcm-adj-row" href="' + esc(href) + '"><span class="dcm-adj-lbl">' + label + '</span><span class="dcm-adj-tit">' + esc(t(a)) + '</span></a>';
      };
      var h = '';
      if (nextTr) h += makeRow('다음글', nextTr);
      if (prevTr) h += makeRow('이전글', prevTr);
      adjBox.innerHTML = h;
    }
    buildAdj();
    csec.appendChild(adjBox);
    // 댓글 동기화로 앞뒤 글이 다시 그려져도 펼친 목록과 다음 쪽 번호는 유지한다.
    function addPostList() {
      var panel = el('div', 'dcm-post-list');
      var button = el('button', 'dcm-more-btn', '글목록 더보기');
      button.type = 'button';
      panel.appendChild(button);
      csec.appendChild(panel);
      var nextPage = Math.max(1, page);
      var seen = new Set([no]);
      var list = new URL(listURL);
      var filters = ['exception_mode', 'search_head', 'headid', 's_type', 's_keyword', 's_pos', 'list_num', 'sort_type'];
      filters.forEach(function (key) { if (params.has(key)) list.searchParams.set(key, params.get(key)); });
      button.addEventListener('click', async function () {
        if (button.disabled || document.documentElement.classList.contains('dcapp-split-detail')) return;
        button.disabled = true;
        button.textContent = '불러오는 중…';
        var request = new AbortController();
        var timer = setTimeout(function () { request.abort(); }, 15000);
        try {
          list.searchParams.set('page', String(nextPage));
          var res = await fetch(list.href, { credentials: 'same-origin', signal: request.signal });
          if (!res.ok) throw new Error('목록 요청 실패');
          var actual = new URL(res.url);
          if (actual.origin !== list.origin || actual.pathname.replace(/\/$/, '') !== list.pathname.replace(/\/$/, '') ||
              (actual.searchParams.get('page') || '1') !== String(nextPage) ||
              ['id'].concat(filters).some(function (k) { return (actual.searchParams.get(k) || '') !== (list.searchParams.get(k) || ''); })) {
            throw new Error('목록 조건 변경');
          }
          var doc = new DOMParser().parseFromString(await res.text(), 'text/html');
          if (!doc.querySelector('table.gall_list')) throw new Error('목록 응답 없음');
          var ul = listUL(pcRows(doc));
          var adjacent = new Set(Array.from(adjBox.querySelectorAll('a.dcm-adj-row'), function (a) {
            return new URL(a.href).searchParams.get('no');
          }));
          var batch = new Set();
          Array.from(ul.children).forEach(function (li) {
            var link = new URL(li.querySelector('a.lt').href);
            var id = link.searchParams.get('no');
            if (link.origin !== list.origin || link.searchParams.get('id') !== gid || !/^\d+$/.test(id) ||
                adjacent.has(id) || seen.has(id) || batch.has(id)) li.remove();
            else batch.add(id);
          });
          if (batch.size) {
            var sep = el('li', 'dcapp-pg-sep', '<span>' + nextPage + '페이지</span>');
            ul.prepend(sep);
            panel.insertBefore(ul, button);
            batch.forEach(function (id) { seen.add(id); });
          }
          var pager = doc.querySelector('.bottom_paging_box:not(#kakao_search *):has(em)');
          var hasNext = pager && Array.from(pager.querySelectorAll('a')).some(function (a) {
            return a.classList.contains('page_next') || Number(t(a)) > nextPage;
          });
          if (hasNext || (!pager && batch.size)) {
            nextPage++;
            button.textContent = '글목록 더보기';
          } else {
            button.textContent = '마지막 페이지입니다';
            return;
          }
        } catch (e) {
          button.textContent = '목록을 불러오지 못했어요 · 다시 시도';
        } finally {
          clearTimeout(timer);
        }
        button.disabled = false;
      });
    }
    addPostList();
    document.body.appendChild(root);
    var queued = false;
    function sync() { queued = false; syncComments(); syncVotes(); buildAdj(); liftPopups(); syncCaptcha(); queueImg(); styleUp(); }
    new MutationObserver(function (m) {
      if (m.every(function (x) { return root.contains(x.target); })) return;
      if (!queued) { queued = true; setTimeout(sync, 150); }
    }).observe(document.body, { childList: true, subtree: true, characterData: true });
    window.__dcappSyncPCComments = sync;
    sync();
  }
  // ----- 디시콘 누르기 → 디시콘 정보 창 -----
  // PC의 '디시콘 보기'는 숨겨 둔 PC 화면 안에 창을 만들어 안 보임 → 같은 정보를 받아 앱 화면에 띄움 (댓글·본문 공통)
  (function () {
    var st = el('style');
    st.id = 'dcapp-dccon-style';     // 'dcapp'로 시작하지 않는 스타일은 PC CSS로 보고 꺼 버림
    st.textContent = '#dcapp-m .coment_dccon_info,#dcapp-m .dccon_over_box{display:none!important}' +
      '#dcm-dccon{position:fixed!important;font-family:-apple-system,sans-serif;text-align:left;inset:0;z-index:2147483646;background:rgba(0,0,0,.45);display:flex;align-items:center;justify-content:center;padding:16px;box-sizing:border-box}' +
      // 세로 컨트롤바·옆 세로 줄이 창을 가리지 않게 그쪽만 비움
      '#dcm-dccon{padding-left:calc(16px + max(env(safe-area-inset-left), var(--dcapp-bar-l, 0px), var(--dcapp-safe-l, 0px)))!important;padding-right:calc(16px + max(env(safe-area-inset-right), var(--dcapp-bar-r, 0px), var(--dcapp-safe-r, 0px)))!important}' +
      // 디시콘에 손이 닿으면 디시 PC 스크립트가 그 하나를 정보 버튼 상자(div)로 감쌈 → 블록이라 더블콘이 두 줄이 되던 것
      '#dcapp-m div.comment_dccon{display:inline-block!important;float:none!important;clear:none!important;width:auto!important;height:auto!important;margin:0!important;padding:0!important;vertical-align:top;line-height:0}' +
      '#dcapp-m div.comment_dccon .coment_dccon_img{display:inline-block!important;float:none!important;width:auto!important;margin:0!important;padding:0!important;vertical-align:top}' +
      '#dcm-dccon .dcdc-card{width:100%;max-width:420px;max-height:80vh;display:flex;flex-direction:column;background:#fff;color:#222;border-radius:16px;overflow:hidden}' +
      'html.darkmode #dcm-dccon .dcdc-card{background:#1c1c1e;color:#e5e5ea}' +
      '#dcm-dccon .dcdc-head{display:flex;gap:12px;padding:16px}#dcm-dccon .dcdc-head>img{width:72px;height:72px;object-fit:contain;flex:none;border-radius:12px}' +
      '#dcm-dccon .dcdc-name{font-size:16px;font-weight:700}#dcm-dccon .dcdc-by,#dcm-dccon .dcdc-desc{font-size:12px;color:#8e8e93;margin-top:4px;line-height:1.5;word-break:break-word}' +
      '#dcm-dccon .dcdc-grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(64px,1fr));gap:8px;padding:0 16px 12px;overflow-y:auto;min-height:0;-webkit-overflow-scrolling:touch}' +
      '#dcm-dccon .dcdc-grid img{width:100%;aspect-ratio:1;object-fit:contain;border-radius:10px}' +
      '#dcm-dccon .dcdc-foot{display:flex;border-top:1px solid rgba(127,127,127,.2)}#dcm-dccon .dcdc-foot button{flex:1;height:46px;border:0;background:none;font-size:15px;font-weight:600;color:inherit}' +
      '#dcm-dccon .dcdc-msg{padding:36px 16px;text-align:center;font-size:14px}' +
      '#dcm-dccon .dcdc-result{font-size:13px;text-align:center;padding:0 16px}#dcm-dccon .dcdc-result:not(:empty){padding:8px 16px}#dcm-dccon .dcdc-foot button.dcdc-buy{color:#3b4890}html.darkmode #dcm-dccon .dcdc-foot button.dcdc-buy{color:#a9b4f0}#dcm-dccon .dcdc-foot button:disabled{opacity:.5}';
    document.head.appendChild(st);
    var box = null;
    function close() { if (box) box.remove(); box = null; }
    function img(code) { return 'https://dcimg5.dcinside.com/dccon.php?no=' + encodeURIComponent(code); }
    function frame(html, pkg) {
      close();
      box = el('div', '', '<div class="dcdc-card">' + html + '<div class="dcdc-result"></div><div class="dcdc-foot">' +
        (pkg ? '<button type="button" class="dcdc-buy" data-buy="' + esc(pkg) + '">구매하기</button>' : '') +
        '<button type="button" data-x="close">닫기</button></div></div>');
      box.id = 'dcm-dccon';
      box.addEventListener('click', function (e) {
        if (e.target === box || e.target.getAttribute('data-x') === 'close') { e.preventDefault(); close(); }
        else if (e.target.getAttribute('data-buy')) { e.preventDefault(); buy(e.target); }
      });
      document.documentElement.appendChild(box);      // 모바일 화면·PC 화면 CSS의 영향을 받지 않게 맨 바깥에
    }
    // 이미 가진 디시콘이면 '구매하기' 대신 눌리지 않는 '소지중' (확인하지 못하면 '구매하기' 그대로)
    function owned(pkg, fresh) {
      var f = window.__dcapp && window.__dcapp.dcconOwned;
      return f ? f(pkg, fresh).catch(function () { return null; }) : Promise.resolve(null);
    }
    function markOwned(btn) {
      btn.textContent = '소지중';
      btn.disabled = true;
      btn.removeAttribute('data-buy');
    }
    // 디시콘 구매(모두 무료): 디시 PC 창의 '구매' 버튼과 같은 요청
    function buy(btn) {
      var mine = box, out = box.querySelector('.dcdc-result');
      function say(text) { if (box === mine) out.textContent = text; }
      btn.disabled = true;
      var ci = (document.cookie.match(/(?:^|;\s*)ci_c=([^;]+)/) || [])[1] || '';
      fetch('/dccon/buy', { method: 'POST', credentials: 'same-origin',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', 'X-Requested-With': 'XMLHttpRequest' },
        body: 'ci_t=' + encodeURIComponent(ci) + '&package_idx=' + encodeURIComponent(btn.getAttribute('data-buy')) })
        .then(function (r) { return r.text(); })
        .then(function (t) {
          t = t.trim();
          if (t === 'ok') {
            btn.textContent = '구매 완료';
            say('디시콘을 추가했어요');
            window.dispatchEvent(new CustomEvent('dcapp-dccon-changed'));    // 디시콘 창 목록을 새로 받게
            return;
          }
          if (t === 'not_login') { btn.disabled = false; say('로그인해야 구매할 수 있어요'); return; }
          if (t === 'pause') { btn.disabled = false; say('디시가 점검 중이에요'); return; }
          // 실패: 이미 가진 것인지 목록을 새로 받아 확인
          return owned(btn.getAttribute('data-buy'), true).then(function (has) {
            if (has) { markOwned(btn); say('이미 갖고 있는 디시콘이에요'); return; }
            btn.disabled = false;
            say('추가하지 못했어요. 잠시 후 다시 해 주세요 (' + t.replace(/<[^>]*>/g, '').slice(0, 40) + ')');
          });
        })
        .catch(function () { btn.disabled = false; say('연결하지 못했어요. 다시 눌러 주세요'); });
    }
    function show(code) {
      frame('<div class="dcdc-msg">불러오는 중…</div>');
      var mine = box;
      var ci = (document.cookie.match(/(?:^|;\s*)ci_c=([^;]+)/) || [])[1] || '';
      fetch('/dccon/package_detail', { method: 'POST', credentials: 'same-origin',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8', 'X-Requested-With': 'XMLHttpRequest' },
        body: 'ci_t=' + encodeURIComponent(ci) + '&package_idx=&code=' + encodeURIComponent(code) })
        .then(function (r) { return r.json(); })
        .then(function (j) {
          if (box !== mine) return;
          var i = j.info;
          frame('<div class="dcdc-head"><img alt="" src="' + img(i.main_img_path) + '"><div><div class="dcdc-name">' + esc(i.title || '') + '</div>' +
            '<div class="dcdc-by">' + esc(i.seller_name || '') + '</div><div class="dcdc-desc">' + esc(String(i.description || '').slice(0, 160)) + '</div></div></div>' +
            '<div class="dcdc-grid">' + (j.detail || []).map(function (d) { return '<img loading="lazy" alt="' + esc(d.title || '') + '" src="' + img(d.path) + '">'; }).join('') + '</div>',
            Number(i.price || 0) === 0 ? i.package_idx : '');
          var shown = box, buyButton = box.querySelector('.dcdc-buy');
          if (buyButton) owned(i.package_idx).then(function (has) { if (box === shown && has) markOwned(buyButton); });
        })
        .catch(function () { if (box === mine) frame('<div class="dcdc-msg">디시콘 정보를 불러오지 못했어요</div>'); });
    }
    // window 잡기 단계: 사진 크게 보기·답글 열기보다 먼저
    window.addEventListener('click', function (e) {
      var t = e.target && e.target.closest ? e.target.closest('.written_dccon') : null;
      if (!t || !root.contains(t) || /txtdccon/.test(t.className) || t.closest('form, #dcm-dccon, [contenteditable]')) return;
      var src = t.getAttribute('data-src') || t.getAttribute('data-original') || t.getAttribute('src') || (t.querySelector('source') || {}).src || '';
      var m = src.match(/dccon\.php\?no=([0-9a-fA-F]+)/);
      if (!m) return;
      e.preventDefault(); e.stopImmediatePropagation();
      show(m[1]);
    }, true);
  })();

  styleUp();
  function reveal() {
    // 말머리 줄·페이지 버튼까지 만든 다음에 보여 줌 (먼저 드러나면 잠깐 줄 없이 보였다가 밀려남)
    try { if (window.__dcapp && window.__dcapp.applyNow) window.__dcapp.applyNow(); } catch (e) {}
    document.documentElement.classList.add('dcapp-mirror-ready');
  }
  Promise.all(cssWait).then(function () { styleUp(); reveal(); });
  setTimeout(reveal, 2500);     // CSS가 아주 늦으면 그냥 보여 줌
  [300, 1200].forEach(function (ms) { setTimeout(styleUp, ms); });
})();
"""#
}
