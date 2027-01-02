import SwiftUI

struct APITestView: View {
    @StateObject private var model = APIModel()

    var body: some View {
        List {
            Section("상태") {
                LabeledContent("client_token", value: tokenSummary(model.credentials.clientToken))
                LabeledContent("app_id", value: tokenSummary(model.credentials.appId ?? ""))
                LabeledContent("API 세션", value: model.session?.summary ?? "없음")
                LabeledContent("웹 로그인 계정", value: model.webAccount ?? "없음 (베타 앱은 따로 로그인)")
            }
            Section("API 로그인") {
                Button("웹 로그인 계정으로 API 로그인") {
                    Task {
                        await model.run("API 로그인") {
                            if let s = await DCAPIBridge.shared.ensureLoginSession() { return s.summary }
                            throw DCError.message("웹 로그인 계정이 없어요. 먼저 앱에서 디시 계정으로 로그인하세요.")
                        }
                    }
                }
            }
            Section("테스트") {
                NavigationLink("기기 인증") { AuthView().environmentObject(model) }
                NavigationLink("로그인 / 유동닉") { SessionView().environmentObject(model) }
                NavigationLink("글쓰기") { WriteView().environmentObject(model) }
                NavigationLink("댓글 · 글 보기") { CommentView().environmentObject(model) }
                NavigationLink("알림") { NotificationsView().environmentObject(model) }
            }
            Section {
                NavigationLink("요청 로그 (\(model.logs.count))") { LogView(model: model) }
            }
            Section {
                Text("공식 앱 API(Swift 이식) 테스트 화면입니다. 글쓰기·댓글·알림은 이제 실제 앱 동작도 API 경로를 먼저 씁니다(실패하면 기존 웹 경로).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("API 테스트")
        .navigationBarTitleDisplayMode(.inline)
        .environmentObject(model)
        .onAppear { model.refresh() }
    }

    private func tokenSummary(_ value: String) -> String {
        value.isEmpty ? "없음" : String(value.prefix(14)) + "… (\(value.count))"
    }
}
