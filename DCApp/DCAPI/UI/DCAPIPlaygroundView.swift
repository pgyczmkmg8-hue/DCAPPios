import SwiftUI

/// 공식 앱 API 전체 도구 모음 (베타 사본 전용)
struct DCAPIPlaygroundView: View {
    var body: some View {
        List {
            Section("기본") {
                NavigationLink("인증 · 로그인 · 글쓰기 · 댓글 · 알림") { APITestView() }
            }
            Section("게시글 · 갤러리 · 검색 · 갤로그") {
                NavigationLink("갤러리 (랭킹·핫·메인·실베 등)") { DCAPIGalleriesView() }
                NavigationLink("게시글 · 갤러리 전체 기능 (목록/읽기/쓰기/투표/추천/삭제/미니갤 등)") { DCAPIGalleryWorkView() }
                NavigationLink("통합 검색") { DCAPISearchView() }
                NavigationLink("갤로그") { DCAPIGallogView() }
            }
            Section("댓글 · 알림") {
                NavigationLink("댓글 전체 기능 (목록·검색·작성·답글·수정·보이스·삭제)") { DCAPICommentsView() }
                NavigationLink("알림 전체 기능 (알림함·설정·구독)") { DCAPINotificationsFullView() }
            }
            Section("사용자 · 관리 · 디시콘 · 미디어") {
                NavigationLink("사용자 (내 갤러리·즐겨찾기·스크랩·미니갤)") { DCAPIUserView() }
                NavigationLink("갤러리 관리 (공지·개념글·차단·매니저)") { DCAPIManagementView() }
                NavigationLink("디시콘 (보유·구매·폴더·설정)") { DCAPIDcconView() }
                NavigationLink("미디어 (이미지·동영상·보이스 업로드)") { DCAPIMediaView() }
                NavigationLink("자동짤") { DCAPIAutoImageView() }
                NavigationLink("앱 정보 (점검·공지·업데이트)") { DCAPIAppView() }
            }
            Section {
                Text("공식 앱 API(Swift 이식)를 앱에서 바로 호출해 보는 화면입니다. 실패·성공 로그는 각 기본 테스트 화면의 요청 로그에서 볼 수 있습니다.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("API 도구")
        .navigationBarTitleDisplayMode(.inline)
    }
}
