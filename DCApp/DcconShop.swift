import Foundation

// MARK: - 디시콘샵(dccon.dcinside.com)을 좁은 시트 폭에 맞춤
// 모바일 화면이 없는 1160px 고정 폭 사이트라, 그대로 두면 오른쪽이 잘리고 옆으로 움직이지도 않음.
// 왼쪽 메뉴는 위쪽 가로 줄로 올리고, 목록은 폭에 맞춰 2~3칸으로, 팝업은 화면 안으로 옮김
enum DcconShop {
    static let script = #"""
(function () {
  if ((location.hostname || '').toLowerCase() !== 'dccon.dcinside.com') return;
  var R = 'html.dcapp-dcshop ';
  var css = [
    // 넘치는 곳이 남아 있어도 옆으로 밀어서 볼 수 있게
    'html.dcapp-dcshop,html.dcapp-dcshop body{width:auto!important;min-width:0!important;overflow-x:auto!important;-webkit-text-size-adjust:100%}',
    R + '#top,' + R + '.dcheader,' + R + '.dchead,' + R + '#container,' + R + '.gnb_bar,' + R + '.gnb,' + R + '.info_policy,' + R + '.copyright,' + R + '.dcfoot{width:100%!important;min-width:0!important;max-width:100%!important;margin-left:0!important;margin-right:0!important;box-sizing:border-box!important}',
    // 머리: 로고 → 검색창 → 계정 줄
    R + '.dchead{display:flex!important;flex-wrap:wrap!important;align-items:center;height:auto!important;gap:8px;padding:10px 12px!important}',
    R + '.dchead .dclogo,' + R + '.dchead .wrap_search,' + R + '.dchead .area_links{position:static!important;margin:0!important;left:auto!important;top:auto!important;right:auto!important}',
    R + '.dchead .wrap_search{flex:1 1 100%;width:100%!important}',
    R + '.dchead .top_search,' + R + '.dchead .sch_smit{width:100%!important;box-sizing:border-box!important}',
    R + '.dchead .top_search{display:flex!important;align-items:center}',
    R + '.dchead .inner_search{flex:1 1 auto;width:auto!important;min-width:0}',
    R + '.dchead .in_keyword{width:100%!important;box-sizing:border-box!important;font-size:16px!important}',
    R + '.dchead .auto_wordwrap,' + R + '.dchead .key_trendbox{display:none}',
    R + '.dchead .area_links ul{display:flex;flex-wrap:wrap}',
    // 남색 사이트 메뉴는 머리의 링크 줄과 같은 것이라 숨겨 자리를 비움
    R + '.gnb_bar{display:none!important}',
    R + '.dccon_cont{margin-left:0!important;margin-right:0!important}',
    R + '.dccon_cont.main .dccon_listbox,' + R + '.dccon_listbox{margin-top:8px!important}',
    // 본문: 왼쪽 메뉴를 위로
    R + '#container>div.clear{display:flex!important;flex-direction:column}',
    R + '.left_content,' + R + '.right_content{float:none!important;width:100%!important;min-width:0!important;box-sizing:border-box!important;margin:0!important;padding-left:10px!important;padding-right:10px!important}',
    R + '.left_content>div:not([class]){display:none!important}',
    R + '.dccon_menu{display:flex!important;gap:6px;overflow-x:auto;white-space:nowrap;-webkit-overflow-scrolling:touch;border:0!important;background:none!important;padding:8px 0!important;margin:0!important}',
    R + '.dccon_menu>li{display:flex;align-items:center;gap:6px;flex:0 0 auto;border:0!important;background:none!important}',
    R + '.dccon_menu .dccon_depth2{display:flex!important;gap:6px;padding:0!important;margin:0!important;border:0!important;background:none!important}',
    R + '.dccon_menu li a{display:block;height:auto!important;line-height:1.2!important;padding:8px 12px!important;border:1px solid rgba(127,127,127,.3)!important;border-radius:999px!important;font-size:13px!important;text-indent:0!important}',
    R + '.dccon_menu>li.on>a{background:#3b4890!important;color:#fff!important;border-color:#3b4890!important}',
    // 분류 탭·정렬·검색
    R + '.right_content .rcont_top{display:flex!important;flex-wrap:wrap!important;height:auto!important;gap:8px;align-items:center}',
    R + '.right_content .page_menu{display:flex;flex-wrap:wrap;row-gap:6px}',
    R + '.right_content .rcont_top .bind{display:flex;flex-wrap:wrap;gap:8px;max-width:100%}',
    R + '.dccon_search_wrap{float:none!important;max-width:100%}',
    R + '.dccon_cont.main .align{display:flex!important;flex-wrap:wrap;align-items:center;gap:8px}',
    R + '.dccon_cont.main .tabbox_btn{display:flex;width:100%!important}',
    R + '.dccon_cont.main .tabbox_btn .btn_tab{flex:1 1 0;width:auto!important;min-width:0;font-size:12px!important;padding:0 2px!important}',
    R + '.dccon_listbox,' + R + '.dccon_cont{width:100%!important;box-sizing:border-box!important}',
    // 디시콘 카드: 폭에 맞춰 여러 칸
    R + 'ul.dccon_shop_list{display:grid!important;grid-template-columns:repeat(auto-fill,minmax(140px,1fr));gap:12px 4px;width:100%!important;height:auto!important;margin:0!important;padding:8px 0!important}',
    R + 'ul.dccon_shop_list>li{float:none!important;justify-self:center;margin:0!important}',
    R + '.dccon_cont .tagbox{display:flex!important;flex-wrap:wrap!important;height:auto!important;gap:6px}',
    R + '.hotag,' + R + '.alldccon,' + R + '.ofcdccon{width:100%!important;height:auto!important;box-sizing:border-box!important}',
    R + 'img{max-width:100%}',
    // 팝업(상세·구매·신고 등): 화면 안에, 넘치면 안에서 스크롤
    R + '.pop_wrap{position:fixed!important;left:calc(8px + env(safe-area-inset-left))!important;right:calc(8px + env(safe-area-inset-right))!important;top:8px!important;bottom:auto!important;width:auto!important;max-width:480px;margin:0 auto!important;max-height:calc(100vh - 96px);overflow:auto!important;-webkit-overflow-scrolling:touch;box-sizing:border-box!important;z-index:10000!important}',
    R + '.dchead .pop_wrap{position:absolute!important}',
    R + '.pop_wrap>.poply_bgblueclose{left:auto!important;right:8px!important;top:8px!important}',
    // 상세: 대표 그림 아래에 설명 (좁은 폭에서 왼쪽이 잘리지 않게)
    R + '.pop_wrap .info_viewimg,' + R + '.pop_wrap .info_viewtxt{float:none!important;width:auto!important;height:auto!important;margin:0 auto!important;box-sizing:border-box!important}',
    R + '.pop_wrap .info_viewimg{text-align:center}',
    R + '.pop_wrap .info_viewbox{height:auto!important}',
    R + '.pop_wrap .viewtxt_top,' + R + '.pop_wrap .viewtxt_cont{width:auto!important;max-width:100%!important;height:auto!important;word-break:break-word}',
    R + '.pop_wrap .pop_content,' + R + '.pop_wrap .dcconpop_cont,' + R + '.pop_wrap .dccon_list_wrap,' + R + '.pop_wrap .dccon_list_box,' + R + '.pop_wrap .dccon_infobox{width:auto!important;max-width:100%!important;height:auto!important;float:none!important;box-sizing:border-box!important}',
    R + '.pop_wrap ul.dccon_list{display:grid!important;grid-template-columns:repeat(auto-fill,minmax(64px,1fr));gap:6px;width:100%!important}',
    R + '.pop_wrap ul.dccon_list>li{float:none!important;width:auto!important;margin:0!important;justify-self:center}',
    // 그 밖의 표·이용 안내는 안에서 옆으로 밀기
    R + 'table{max-width:100%}',
    R + '.use_guide,' + R + '.dccon_makeform,' + R + '.conimg_uplist{max-width:100%;overflow-x:auto}'
  ].join('\n');
  function apply() {
    var root = document.documentElement;
    if (!root) return;
    root.classList.add('dcapp-dcshop');
    var host = document.head || root;
    var vp = document.querySelector('meta[name="viewport"]');
    if (!vp) { vp = document.createElement('meta'); vp.name = 'viewport'; host.appendChild(vp); }
    if (vp.content.indexOf('width=device-width') < 0) vp.content = 'width=device-width, initial-scale=1, viewport-fit=cover';
    if (!document.getElementById('dcapp-dcshop-css')) {
      var st = document.createElement('style');
      st.id = 'dcapp-dcshop-css';
      st.textContent = css;
      host.appendChild(st);
    }
  }
  apply();
  document.addEventListener('DOMContentLoaded', apply);
})();
"""#
}
