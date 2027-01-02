import SwiftUI

struct AuthView: View {
    @EnvironmentObject private var model: APIModel

    var body: some View {
        Form {
            Section("기기 인증 정보") {
                row("client_token", model.credentials.clientToken)
                row("app_id", model.credentials.appId ?? "")
                if let issued = model.credentials.appIdIssuedAt {
                    LabeledContent("app_id 발급", value: issued.formatted(date: .omitted, time: .standard))
                }
                row("androidId", model.credentials.androidId)
                row("securityToken", model.credentials.securityToken)
                row("fid", model.credentials.fid)
                row("refreshToken", model.credentials.refreshToken)
            }
            Section {
                Button("인증 정보 발급 / 확인") {
                    Task {
                        await model.run("기기 인증") {
                            let appId = try await model.client.auth.appId()
                            return "app_id \(appId.prefix(14))…"
                        }
                    }
                }
                Button("app_id 강제 재발급") {
                    Task {
                        await model.run("app_id 재발급") {
                            let appId = try await model.client.auth.forceNewAppId()
                            return "app_id \(appId.prefix(14))…"
                        }
                    }
                }
                Button("초기화 (기기 인증 + 세션)", role: .destructive) {
                    Task {
                        await model.run("초기화") {
                            model.client.resetAll()
                            return "삭제됨"
                        }
                    }
                }
            } footer: {
                Text("앱(공식 앱)과 같은 순서로 Google checkin → Firebase → GCM → app_id를 발급합니다. 결과는 Keychain에 저장됩니다.")
            }
        }
        .navigationTitle("기기 인증")
        .overlay { if model.running > 0 { ProgressView() } }
    }

    private func row(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value.isEmpty ? "없음" : value)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
        }
    }
}
