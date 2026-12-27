import Foundation

// MARK: - PC 디시(gall·www·search·gallog) 화면을 모바일 앱처럼 보이게 하는 페이지 스크립트
// 모양(CSS)·공지 접기·다음 페이지 이어 붙이기·댓글 삭제 비밀번호 채우기만 맡는다.
// 차단·메모·길게 누르기·읽은 글·필터·사진 보기는 ContentScript가 PC DOM도 함께 처리한다.
enum PCAdapter {
    static let script = #"""
(function () {
  // 저장해 둔 유동 닉·비밀번호를 받아 두고 전역에서는 바로 지움
  var ANON = window.__DCAPP_ANON__ || {};
  try { delete window.__DCAPP_ANON__; } catch (e) {}
  var host = (location.hostname || '').toLowerCase();
  if (!/^(gall|www|search|gallog)\.dcinside\.com$/.test(host)) return;
  if (window.__dcappPC) return;
  window.__dcappPC = true;
  // 글목록·글 화면은 PCMirror가 모바일 화면으로 다시 만듦 → 여기서는 그 밖의 PC 화면(글쓰기 등)만
  if (/\/board\/(lists|view)\/?$/.test(location.pathname)) return;
  var mq = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null;

  var vp = document.querySelector('meta[name="viewport"]');
  if (!vp) { vp = document.createElement('meta'); vp.name = 'viewport'; (document.head || document.documentElement).appendChild(vp); }
  vp.content = 'width=device-width, initial-scale=1.0, maximum-scale=3.0, viewport-fit=cover';

  function css(dark) {
    var bg = dark ? '#272729' : '#ffffff', sub = dark ? '#1c1c1e' : '#f5f6f8', fg = dark ? '#e8e8ed' : '#111111';
    var dim = dark ? '#98989f' : '#8a8f99', line = dark ? '#3a3a3c' : '#e8e9ee', accent = dark ? '#a9b4f0' : '#3b4890';
    return [
      'html,body{width:100%!important;min-width:0!important;max-width:100vw!important;overflow-x:hidden!important;background:' + bg + '!important;color:' + fg + '!important;-webkit-text-size-adjust:100%}',
      // 데스크톱 크롬(상단 헤더·옆 기둥·하단·광고) 숨김
      'header.dcheader,.dchead,.gnb_bar,.gnb_box,.visit_bookmark,.right_content,.left_exposure,footer,.dcfoot,.ad_bottom_list,.bottom_ad,[data-adrop-unit],.wing_banner,.left_wing,.right_wing,.issue_wrap,.gall_exposure,.concept_wrap,.page_head .fr,.search_left_rail,.top_banner,.ad_left_wing_list_top,.ad_right_wing_list_top,ins.kakao_ad_area,.adv_bottom_write,.ad_box,.power_link,.view_ad_wrap,#ad_nv_slot{display:none!important}',
      '.dcwrap,.wrap_inner,#top,main#container,#container,.left_content,.listwrap,.gall_listwrap,.view_content_wrap,.comment_wrap,.cmt_write_box,.main_content,.content_box,.integrate_cont,.gallog_wrap,.gallog_cont,article,section{width:100%!important;min-width:0!important;max-width:100%!important;margin-left:0!important;margin-right:0!important;float:none!important;box-sizing:border-box!important;padding-left:0;padding-right:0}',
      '.page_head{height:auto!important;padding:8px 12px!important}.page_head h2 a{font-size:17px!important}',
      // 목록 종류(전체글·개념글·공지)와 말머리: 가로로 미는 알약 줄
      '.list_array_option{display:flex!important;align-items:center!important;gap:8px!important;overflow-x:auto!important;-webkit-overflow-scrolling:touch;white-space:nowrap!important;padding:6px 10px!important;height:auto!important;border-bottom:1px solid ' + line + '!important}',
      '.list_array_option>div,.list_array_option .array_tab,.list_array_option .center_box,.list_array_option .center_box .inner,.list_array_option .center_box ul{display:flex!important;flex-wrap:nowrap!important;align-items:center!important;gap:6px!important;float:none!important;width:auto!important;height:auto!important;overflow:visible!important;position:static!important;margin:0!important;padding:0!important}',
      '.list_array_option .array_tab button,.list_array_option .center_box li a{display:inline-block!important;white-space:nowrap!important;border:1px solid ' + line + '!important;border-radius:999px!important;padding:5px 12px!important;background:' + bg + '!important;color:' + fg + '!important;font-size:13px!important;line-height:1.3!important;height:auto!important}',
      '.list_array_option .array_tab button.on,.list_array_option .center_box li a.on{background:' + accent + '!important;color:' + (dark ? '#111' : '#fff') + '!important;border-color:' + accent + '!important;font-weight:700!important}',
      '.list_array_option .array_num,.list_array_option .btn_subject_more{display:none!important}',
      // 목록 두 줄 모양
      'table.gall_list{width:100%!important;display:block!important;border:0!important;table-layout:auto!important}',
      'table.gall_list colgroup,table.gall_list thead,table.gall_list caption{display:none!important}',
      'table.gall_list tbody{display:block!important;width:100%!important}',
      'table.gall_list tbody tr.ub-content{display:flex!important;flex-wrap:wrap!important;align-items:center!important;position:relative!important;padding:9px 12px!important;border-bottom:1px solid ' + line + '!important;background:' + bg + '!important;height:auto!important}',
      'table.gall_list tbody tr.ub-content td{display:block!important;width:auto!important;height:auto!important;padding:0!important;border:0!important;background:none!important;text-align:left!important;font-size:12px!important;color:' + dim + '!important;line-height:1.4!important}',
      'table.gall_list tbody tr.ub-content td.gall_num{display:none!important}',
      'table.gall_list tbody tr.ub-content td.gall_chk{margin-right:8px!important}',
      'table.gall_list tbody tr.ub-content td.gall_subject{order:1;margin-right:5px!important;margin-bottom:4px!important;color:' + accent + '!important;font-weight:600!important;max-width:30%;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}',
      'table.gall_list tbody tr.ub-content td.gall_tit{order:2;flex:1 1 60%!important;min-width:0!important;margin-bottom:4px!important;white-space:normal!important;word-break:break-word!important}',
      'table.gall_list tbody tr.ub-content td.gall_tit>a:first-child{color:' + fg + '!important;font-size:15.5px!important;line-height:1.4!important;text-decoration:none!important;display:inline!important}',
      'table.gall_list tbody tr.ub-content td.gall_tit a:visited{color:' + (dark ? '#a08ec0' : '#7a5ea8') + '!important}',
      'table.gall_list tbody tr.ub-content.dcapp-read td.gall_tit>a:first-child{color:' + (dark ? '#a08ec0' : '#7a5ea8') + '!important}',
      'table.gall_list tbody tr.ub-content td.gall_tit b{font-weight:700!important}',
      'table.gall_list tbody tr.ub-content td.gall_tit .reply_numbox{margin-left:4px!important;text-decoration:none!important}',
      'table.gall_list tbody tr.ub-content td.gall_tit .reply_num{display:inline-block!important;padding:1px 7px!important;border-radius:999px!important;background:' + (dark ? 'rgba(169,180,240,.14)' : 'rgba(59,72,144,.09)') + '!important;color:' + accent + '!important;font-size:12px!important;font-weight:700!important}',
      'table.gall_list tbody tr.ub-content:not(.dcapp-collapsed)::after{content:"";order:3;flex-basis:100%;height:0}',
      'table.gall_list tbody tr.ub-content td.gall_writer{order:4;margin-right:8px!important;max-width:45%;overflow:hidden;white-space:nowrap;text-overflow:ellipsis}',
      'table.gall_list tbody tr.ub-content td.gall_writer .nickname,table.gall_list tbody tr.ub-content td.gall_writer .nickname em,table.gall_list tbody tr.ub-content td.gall_writer .ip{color:' + dim + '!important;font-size:12px!important;font-style:normal!important}',
      'table.gall_list tbody tr.ub-content td.gall_date{order:5;margin-right:8px!important}',
      'table.gall_list tbody tr.ub-content td.gall_count{order:6;margin-right:8px!important}',
      'table.gall_list tbody tr.ub-content td.gall_count::before{content:"조회 "}',
      'table.gall_list tbody tr.ub-content td.gall_recommend{order:7}',
      'table.gall_list tbody tr.ub-content td.gall_recommend::before{content:"추천 "}',
      // 차단·필터·공지 접기 (목록 규칙보다 우선)
      'table.gall_list tbody tr.ub-content.dcapp-hide,table.gall_list tbody tr.ub-content.dcapp-filtered,table.gall_list tbody tr.ub-content.dcapp-ad,html:not(.dcapp-notice-open) table.gall_list tbody tr.ub-content.dcapp-notice,ul.cmt_list li.dcapp-hide,ul.reply_list li.dcapp-hide{display:none!important}',
      'table.gall_list tbody tr.ub-content.dcapp-collapsed{display:block!important;height:30px!important;max-height:30px!important;overflow:hidden!important;padding-top:0!important;padding-bottom:0!important}',
      '#dcapp-pc-notice{display:block;width:100%;border:0;border-bottom:1px solid ' + line + ';background:' + sub + ';color:' + dim + ';font-size:12.5px;padding:8px}',
      'table.gall_list tbody tr.dcapp-pg-row{display:block!important;padding:6px 12px!important;text-align:center!important;color:' + dim + '!important;font-size:12px!important;background:' + sub + '!important}',
      'table.gall_list tbody tr.dcapp-pg-row td{display:block!important;border:0!important;color:inherit!important}',
      '.bottom_paging_wrap,.bottom_paging_box,.bottom_listwrap,.list_bottom_btnbox{width:100%!important;height:auto!important;padding:10px 8px!important;box-sizing:border-box!important;text-align:center!important;float:none!important;position:static!important}',
      '.bottom_paging_box a,.bottom_paging_box em{display:inline-block!important;padding:5px 9px!important;font-size:14px!important;color:' + fg + '!important}',
      'form[name="frmSearch"] .bottom_search,.bottom_search{width:auto!important;margin:8px 12px!important;float:none!important}.bottom_search input{font-size:16px!important}',
      // 본문
      '.gallview_head{padding:12px!important;border-bottom:1px solid ' + line + '!important;background:' + bg + '!important;height:auto!important}',
      '.gallview_head .title{font-size:18px!important;line-height:1.4!important;color:' + fg + '!important;word-break:break-word!important;height:auto!important;display:block!important}',
      '.gallview_head .gall_writer,.gallview_head .fl,.gallview_head .fr{font-size:12px!important;color:' + dim + '!important;float:none!important;display:flex!important;flex-wrap:wrap!important;align-items:center!important;gap:6px!important;height:auto!important}',
      '.gallview_contents,.writing_view_box{width:100%!important;max-width:100%!important;box-sizing:border-box!important;padding:0!important;margin:0!important}',
      '.write_div{width:100%!important;max-width:100%!important;box-sizing:border-box!important;padding:14px 12px!important;font-size:16px!important;line-height:1.7!important;color:' + fg + '!important;word-break:break-word!important;overflow-wrap:anywhere!important;overflow-x:hidden!important;border-left:var(--dcapp-bar-l,0px) solid transparent!important;border-right:var(--dcapp-bar-r,0px) solid transparent!important}',
      '.write_div div,.write_div p,.write_div blockquote,.write_div section,.write_div figure{max-width:100%!important;box-sizing:border-box!important}',
      '.write_div img,.write_div video{max-width:100%!important;height:auto!important}',
      '.write_div iframe,.write_div embed,.write_div object{max-width:100%!important;width:100%!important}',
      '.write_div iframe[src*="youtube"],.write_div iframe[src*="youtu.be"]{aspect-ratio:16/9;height:auto!important}',
      '.write_div table{max-width:100%!important;display:block;overflow-x:auto}',
      // 추천·비추천
      '.btn_recommend_box{width:auto!important;margin:12px 8px!important;padding:10px!important;border:1px solid ' + line + '!important;border-radius:14px!important;background:' + sub + '!important;height:auto!important;box-sizing:border-box!important}',
      '.btn_recommend_box .inner_box{display:flex!important;justify-content:center!important;gap:28px!important;width:100%!important;float:none!important;height:auto!important}',
      '.btn_recommend_box .inner{display:flex!important;align-items:center!important;gap:8px!important;float:none!important;width:auto!important;margin:0!important}',
      '.btn_recommend_box .btn_recom_up,.btn_recommend_box .btn_recom_down{min-width:48px!important;min-height:48px!important}',
      '.btn_recommend_box .up_num,.btn_recommend_box .down_num{color:' + fg + '!important}',
      '.recom_bottom_box{display:flex!important;flex-wrap:wrap!important;justify-content:center!important;gap:6px!important;height:auto!important}.recom_bottom_box button{float:none!important;margin:0!important;min-height:34px!important}',
      // 댓글
      '.view_comment,.comment_wrap,.comment_box{width:100%!important;background:' + bg + '!important;box-sizing:border-box!important}',
      // 컨트롤바 여백은 가장 바깥 칸 한 곳에만 (겹치면 답글 칸이 눌려 깨짐)
      '.view_comment{border-right:var(--dcapp-bar-r,0px) solid transparent!important;border-left:var(--dcapp-bar-l,0px) solid transparent!important}',
      '.pop_tipbox,.dc-ai-poll-tip{display:none!important}',
      '.comment_count,.comment_count .fl,.comment_count .fr{height:auto!important;padding:4px 8px!important;flex-wrap:wrap!important;font-size:13px!important}',
      'ul.cmt_list,ul.reply_list{width:100%!important;padding:0!important;margin:0!important;border:0!important;background:none!important}',
      'ul.cmt_list li{width:100%!important;box-sizing:border-box!important;list-style:none!important;height:auto!important}',
      '.cmt_info,.reply_info{display:flex!important;flex-wrap:wrap!important;align-items:center!important;column-gap:8px!important;padding:10px 12px!important;border-bottom:1px solid ' + line + '!important;width:100%!important;box-sizing:border-box!important;background:none!important;height:auto!important}',
      '.cmt_info>*,.reply_info>*{float:none!important;margin:0!important}',
      '.cmt_nickbox{order:1;width:auto!important;font-size:12.5px!important;color:' + dim + '!important}',
      '.cmt_info>.fr,.reply_info>.fr{order:2;margin-left:auto!important;font-size:11.5px!important;color:' + dim + '!important;width:auto!important;display:flex!important;align-items:center!important;gap:6px!important}',
      '.cmt_info>.cmt_txtbox,.cmt_info>.cmt_mdf_del,.reply_info>.cmt_txtbox{order:3;width:100%!important;padding:5px 0 0!important;box-sizing:border-box!important}',
      '.usertxt{font-size:15px!important;line-height:1.55!important;color:' + fg + '!important;word-break:break-word!important;overflow-wrap:anywhere!important;width:100%!important}',
      '.cmt_txtbox img,.cmt_txtbox video{max-width:100px!important;max-height:100px!important}',
      // 삭제 버튼은 스프라이트 그림이라 크기를 키우면 옆 그림이 함께 보임 → 그림 대신 글자 버튼으로
      '.cmt_info .btn_cmt_delete,.reply_info .btn_cmt_delete{background:none!important;width:auto!important;height:auto!important;text-indent:0!important;font-size:11.5px!important;color:' + dim + '!important;border:1px solid ' + line + '!important;border-radius:8px!important;padding:4px 9px!important;white-space:nowrap!important;line-height:1.2!important;overflow:visible!important}',
      '.cmt_info .btn_cmt_delete *,.reply_info .btn_cmt_delete *{position:static!important;background:none!important;width:auto!important;height:auto!important;font-size:inherit!important;text-indent:0!important}',
      '.reply_box{width:100%!important;margin:0!important;padding:0 0 0 18px!important;box-sizing:border-box!important;background:' + sub + '!important;border:0!important}',
      // 댓글 입력
      '.cmt_write_box{display:flex!important;flex-direction:column!important;gap:8px!important;padding:10px 12px!important;background:' + sub + '!important;height:auto!important;border:0!important}',
      '.cmt_write_box>.fl{display:flex!important;gap:8px!important;width:100%!important;float:none!important}.cmt_write_box .user_info_input{flex:1!important;width:auto!important;min-width:0!important;float:none!important;margin:0!important}',
      '.cmt_write_box input[type="text"],.cmt_write_box input[type="password"]{width:100%!important;box-sizing:border-box!important;font-size:16px!important;height:40px!important;border:1px solid ' + line + '!important;border-radius:10px!important;background:' + bg + '!important;color:' + fg + '!important}',
      '.cmt_txt_cont,.cmt_write{width:100%!important;float:none!important;margin:0!important;box-sizing:border-box!important;height:auto!important}',
      '.cmt_write textarea{width:100%!important;box-sizing:border-box!important;min-height:76px!important;font-size:16px!important;border:1px solid ' + line + '!important;border-radius:10px!important;background:' + bg + '!important;color:' + fg + '!important;padding:10px!important}',
      '.cmt_textarea_label{display:none!important}',
      '.cmt_cont_bottm,.cmt_btn_bot{display:flex!important;flex-wrap:wrap!important;gap:8px!important;align-items:center!important;width:100%!important;height:auto!important;float:none!important}.cmt_btn_bot button,.btn_cmt_btnbox button,.cmt_cont_bottm .btn_blue{min-height:38px!important}',
      '.cmt_write_box .user_info_input,.cmt_write_box label{background:transparent!important;border:0!important;height:auto!important}',
      '.cmt_delpw_box{margin:4px 0 0!important;position:static!important;display:flex!important;gap:6px!important;width:100%!important}.cmt_delpw_box input{font-size:16px!important;flex:1;min-width:0}',
      // 글쓰기
      '#write_wrap,#write_wrap form,#write_wrap fieldset,.write_box,.write_infobox,.write_subject,.input_write_tit,.input_box,.editor_wrap,.note-editor,.note-frame,#write_option_box,.btn_box.write,.write_type_box{width:100%!important;min-width:0!important;max-width:100%!important;float:none!important;box-sizing:border-box!important;margin-left:0!important;margin-right:0!important}',
      '#write_wrap input[type="text"],#write_wrap input[type="password"]{max-width:100%!important;font-size:16px!important;box-sizing:border-box!important}#write_wrap .put_inquiry{width:100%!important}',
      'article#write_wrap{padding:8px 10px!important;border-left:0!important;border-right:var(--dcapp-bar-r,0px) solid transparent!important;margin:0!important}',
      '.note-toolbar{height:auto!important;padding:4px!important}.note-toolbar .note-btn-group{display:flex!important;flex:none!important;float:none!important;margin:0 4px 0 0!important}',
      '.note-editor .note-editable{min-height:260px!important;font-size:16px!important;background:' + bg + '!important;color:' + fg + '!important}',
      '.note-toolbar{display:flex!important;flex-wrap:nowrap!important;overflow-x:auto!important;width:100%!important}',
      '#write_wrap .btn_box,#write_wrap .fr{display:flex!important;justify-content:flex-end!important;gap:8px!important;flex-wrap:wrap!important;height:auto!important}',
      // 팝업 레이어가 화면 밖으로 나가지 않게
      '.pop_wrap,.pop_content{max-width:calc(100vw - 16px)!important;box-sizing:border-box!important}',
      // 디시 홈 · 통합검색 · 갤로그
      '.dcmain,.main_list,.content_box>div,.time_best,.rank_box,.pop_gall,.box_inner{width:100%!important;max-width:100%!important;float:none!important;box-sizing:border-box!important}',
      '.dc_all,.listbox,.typet_list,.besttxt p,.integrate_cont_list li{max-width:100%!important;white-space:normal!important;word-break:break-word!important}',
      'img{max-width:100%}',
      '.integrate_sch .group,.integrate_sch .search_right,.integrate_sch .right_content{display:block!important;width:100%!important}',
      '.gallog_wrap .headbox,.gallog_wrap .gallog_menu,.gallog_wrap ul{max-width:100%!important;flex-wrap:wrap!important;box-sizing:border-box!important}',
      '.innerbox,#top.gallog_wrap,#top.gallog_wrap .headbox,#top.gallog_wrap .top_bar,#top.gallog_wrap .top_bar .bar,#top.gallog_wrap #container,#top.gallog_wrap article,#top.gallog_wrap .conent_wrap,#top.gallog_wrap #left_cont_wrap,#top.gallog_wrap #right_cont_wrap,#top.gallog_wrap section,#top.gallog_wrap .gallog_cont,#top.gallog_wrap .cont_box,#top.gallog_wrap .gallog_cont header{width:100%!important;min-width:0!important;max-width:100%!important;float:none!important;margin-left:0!important;margin-right:0!important;padding-left:0!important;padding-right:0!important;left:0!important;border-left:0!important;border-right:0!important;box-sizing:border-box!important}',
      '#top.gallog_wrap .headbox{margin-top:0!important}',
      // 머리 부분: PC의 겹쳐 놓는 배치를 사진 | 제목 / 방문자 두 줄로 (휴대폰 폭에서 서로 겹침)
      '#top.gallog_wrap .headbox{display:none!important}',
      '#top.gallog_wrap .top_bar,#top.gallog_wrap .top_bar .bar{height:auto!important;min-height:0!important;margin:0!important}',
      '#top.gallog_wrap .top_bar .bar{display:grid!important;grid-template-columns:56px minmax(0,1fr)!important;column-gap:12px!important;row-gap:4px!important;align-items:center!important;padding:12px!important}',
      '#top.gallog_wrap .top_bar .photo{position:relative!important;left:0!important;top:0!important;grid-column:1!important;grid-row:1 / span 2!important;margin:-16px!important;transform:scale(.636)!important}',
      '#top.gallog_wrap .top_bar .galler_info,#top.gallog_wrap .top_bar .tright_box{position:static!important;grid-column:2!important;float:none!important;width:auto!important;height:auto!important;margin:0!important;padding:0!important;background:none!important;display:flex!important;align-items:center!important;flex-wrap:wrap!important;gap:6px!important;text-align:left!important}',
      '#top.gallog_wrap .top_bar .visitors_num,#top.gallog_wrap .top_bar .calendar_wrap{float:none!important;background:none!important;width:auto!important;height:auto!important;margin:0!important;padding:0!important}',
      '#top.gallog_wrap .top_bar .galler_info::before,#top.gallog_wrap .top_bar .galler_info::after,#top.gallog_wrap .top_bar .visitors_num::before,#top.gallog_wrap .top_bar .visitors_num::after,#top.gallog_wrap .top_bar .tright_box::before,#top.gallog_wrap .top_bar .tright_box::after{display:none!important}',
      '#top.gallog_wrap .cont_head .option_sort{top:2px!important}',
      '#top.gallog_wrap .innerbox::after,#top.gallog_wrap #right_cont_wrap::after,.gallog_wrap.innerbox::after,#top.gallog_wrap ~ .innerbox::after,body .innerbox::after,#top.gallog_wrap::after,#top.gallog_wrap #container::before,#top.gallog_wrap #container::after,#top.gallog_wrap article::before,#top.gallog_wrap .conent_wrap::before,#top.gallog_wrap .conent_wrap::after,#top.gallog_wrap #right_cont_wrap::before{display:none!important}',
      '#top.gallog_wrap .conent_wrap,#top.gallog_wrap #container,#top.gallog_wrap article{background-image:none!important}',
      '#top.gallog_wrap .gallog_menu{display:flex!important;flex-wrap:nowrap!important;width:100%!important;overflow-x:auto!important;padding:8px 10px!important}',
      '#top.gallog_wrap .gallog_menu li{flex:1 0 auto!important;width:auto!important;margin:0 3px!important;text-align:center}',
      '#top.gallog_wrap .gallog_menu li a{padding:0 8px!important;width:auto!important}',
      '#top.gallog_wrap .gallerbadge{display:none!important}',
      '#top.gallog_wrap .gallog_cont{padding:0 12px!important;overflow-x:hidden!important}',
      '#top.gallog_wrap .gallog_cont li{width:100%!important;max-width:100%!important;box-sizing:border-box!important;height:auto!important}',
      '#top.gallog_wrap .gallog_cont li a,#top.gallog_wrap .gallog_cont li strong,#top.gallog_wrap .gallog_cont li p{max-width:100%!important;white-space:normal!important;word-break:break-word!important}',
      // 세로 컨트롤바 폭만큼 (목록)
      'html.dcapp-barr table.gall_list tbody tr.ub-content{padding-right:calc(12px + var(--dcapp-bar-r,0px))!important}',
      'html.dcapp-barl table.gall_list tbody tr.ub-content{padding-left:calc(12px + var(--dcapp-bar-l,0px))!important}'
    ].join('\n');
  }

  var style = document.createElement('style');
  style.id = 'dcapp-pc-adapter';
  function paint() {
    var dark = !!(mq && mq.matches);
    document.documentElement.classList.toggle('darkmode', dark);
    style.textContent = css(dark);
  }
  (document.head || document.documentElement).appendChild(style);
  paint();
  if (mq && mq.addEventListener) mq.addEventListener('change', paint);

  // ---------- 공지·설문·광고 줄 ----------
  function classifyRows() {
    var n = 0;
    document.querySelectorAll('table.gall_list tbody tr.ub-content').forEach(function (tr) {
      var numEl = tr.querySelector('td.gall_num'), num = numEl ? numEl.textContent.trim() : '';
      var type = tr.getAttribute('data-type') || '';
      var ad = num === 'AD' || num === '설문' || type === 'icon_ad' || !!tr.querySelector('#survey, .icon_ad');
      var notice = !ad && (num === '공지' || type === 'icon_notice' || num === '이슈');
      tr.classList.toggle('dcapp-ad', ad);
      tr.classList.toggle('dcapp-notice', notice);
      if (notice) n++;
    });
    var table = document.querySelector('table.gall_list');
    var btn = document.getElementById('dcapp-pc-notice');
    if (!table || !n) { if (btn) btn.remove(); return; }
    if (!btn) {
      btn = document.createElement('button');
      btn.type = 'button';
      btn.id = 'dcapp-pc-notice';
      btn.addEventListener('click', function () { document.documentElement.classList.toggle('dcapp-notice-open'); classifyRows(); });
      table.parentNode.insertBefore(btn, table);
    }
    var t = '공지 ' + n + '개 ' + (document.documentElement.classList.contains('dcapp-notice-open') ? '접기' : '보기');
    if (btn.textContent !== t) btn.textContent = t;
  }

  // ---------- 맨 아래로 내리면 다음 페이지 이어 붙이기 ----------
  var isList = /\/board\/lists\/?$/.test(location.pathname);
  var page = parseInt(new URL(location.href).searchParams.get('page'), 10) || 1;
  var loading = false, ended = false, lastAt = 0, loaded = 0, MAX_PAGES = 30;
  function loadNext() {
    var body = document.querySelector('table.gall_list tbody');
    if (!isList || !body || loading || ended || loaded >= MAX_PAGES || Date.now() - lastAt < 2500) return;
    var se = document.scrollingElement || document.documentElement;
    if (window.scrollY + window.innerHeight < se.scrollHeight - 700) return;
    loading = true;
    var u = new URL(location.href);
    u.searchParams.set('page', String(page + 1));
    u.hash = '';
    fetch(u.toString(), { credentials: 'include' }).then(function (r) {
      if (!r.ok) throw new Error(String(r.status));
      return r.text();
    }).then(function (html) {
      var doc = new DOMParser().parseFromString(html, 'text/html');
      var seen = {};
      body.querySelectorAll('tr.ub-content[data-no]').forEach(function (tr) { seen[tr.getAttribute('data-no')] = 1; });
      var rows = Array.prototype.filter.call(doc.querySelectorAll('table.gall_list tbody tr.ub-content[data-no]'), function (tr) {
        var num = tr.querySelector('td.gall_num');
        return num && /^\d+$/.test(num.textContent.trim()) && !seen[tr.getAttribute('data-no')];
      });
      page += 1; loaded += 1;
      if (!rows.length) { ended = true; return; }
      var sep = document.createElement('tr');
      sep.className = 'dcapp-pg-row';
      var td = document.createElement('td');
      td.textContent = page + '페이지';
      sep.appendChild(td);
      body.appendChild(sep);
      rows.forEach(function (tr) { body.appendChild(document.importNode(tr, true)); });
    }).catch(function () {
      lastAt = Date.now() + 27000;      // 요청 제한 등 실패: 30초 쉬었다가 다시
    }).then(function () {
      loading = false;
      if (Date.now() > lastAt) lastAt = Date.now();
    });
  }
  window.addEventListener('scroll', loadNext, { passive: true });

  // ---------- 댓글 삭제 비밀번호 창에 저장된 유동 비밀번호 채우기 ----------
  function fillDeletePassword() {
    var i = document.getElementById('cmt_password');
    if (!i || i.value || i.getAttribute('data-dcapp-filled')) return;
    var id = new URLSearchParams(location.search).get('id') || '';
    var g = (ANON.anonG || {})[id];
    var pw = (g && g.pw) || (ANON.anon || {}).pw || '';
    if (!pw) return;
    i.setAttribute('data-dcapp-filled', '1');
    i.value = pw;
  }

  // PC 글쓰기 비밀번호 칸은 안내 글자가 스타일에 가려 빈칸으로 보임 → 안내를 넣어 줌
  var wpw = document.querySelector('#write_wrap input#password, article#write_wrap input[type="password"]');
  if (wpw && !wpw.placeholder) wpw.placeholder = '비밀번호';

  // 유동 글 수정·삭제 비밀번호 화면: 저장해 둔 유동 비밀번호를 채움 (확인 버튼은 직접 누름)
  if (/\/board\/(delete|modify)\/?$/.test(location.pathname)) {
    var apw = document.querySelector('input#password[type="password"]');
    var agal = new URLSearchParams(location.search).get('id') || '';
    var saved = (((ANON.anonG || {})[agal]) || {}).pw || (ANON.anon || {}).pw || '';
    if (apw && !apw.value && saved) apw.value = saved;
  }

  var queued = false;
  function refresh() {
    if (queued) return;
    queued = true;
    setTimeout(function () { queued = false; classifyRows(); fillDeletePassword(); }, 120);
  }
  classifyRows();
  new MutationObserver(refresh).observe(document.body || document.documentElement, { childList: true, subtree: true });
})();
"""#
}
