import SwiftUI
import UIKit

struct SessionView: View {
    @EnvironmentObject private var model: APIModel

    @State private var id = ""
    @State private var password = ""
    @State private var otp = ""
    @State private var otpToken = ""
    @State private var captchaKey = ""
    @State private var captchaCode = ""
    @State private var captchaImage: UIImage?
    @State private var message = ""

    @State private var anonNick = "ㅇㅇ"
    @State private var anonPw = ""

    var body: some View {
        Form {
            Section("현재 세션") {
                Text(model.session?.summary ?? "없음")
                Button("로그아웃", role: .destructive) {
                    Task {
                        await model.run("로그아웃") {
                            model.client.logout()
                            return "세션 해제"
                        }
                        otpToken = ""
                        captchaKey = ""
                        captchaImage = nil
                        message = ""
                    }
                }
            }

            Section("로그인") {
                TextField("아이디", text: $id)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField("비밀번호", text: $password)
                if !otpToken.isEmpty {
                    TextField("OTP 6자리", text: $otp)
                        .keyboardType(.numberPad)
                }
                if let captchaImage {
                    Image(uiImage: captchaImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 60)
                    TextField("캡챠 코드", text: $captchaCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Button("로그인") {
                    Task { await login() }
                }
                .disabled(id.isEmpty || password.isEmpty)
            }

            Section("유동닉 (익명)") {
                TextField("닉네임", text: $anonNick)
                SecureField("비밀번호", text: $anonPw)
                Button("유동닉 세션 설정") {
                    Task {
                        await model.run("유동닉 설정") {
                            model.client.useAnonymous(nickname: anonNick, password: anonPw)
                            return model.session?.summary ?? ""
                        }
                    }
                }
                .disabled(anonNick.isEmpty || anonPw.isEmpty)
            }

            if !message.isEmpty {
                Section("결과") {
                    Text(message).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("로그인 / 유동닉")
    }

    private func login() async {
        captchaCode = captchaCode.trimmingCharacters(in: .whitespaces)
        let error = await model.run("로그인") {
            do {
                let session = try await model.client.login(
                    id: id,
                    password: password,
                    otp: otp.isEmpty ? nil : otp,
                    otpToken: otpToken.isEmpty ? nil : otpToken,
                    captchaKey: captchaKey.isEmpty ? nil : captchaKey,
                    captchaCode: captchaCode.isEmpty ? nil : captchaCode
                )
                otp = ""
                otpToken = ""
                captchaKey = ""
                captchaCode = ""
                captchaImage = nil
                message = "로그인 성공: \(session.summary)"
                return session.summary
            } catch let e as DCError {
                switch e {
                case .otp(_, let token, _):
                    otpToken = token ?? ""
                    message = "OTP 2차 인증이 필요합니다. 코드를 입력하고 다시 로그인하세요."
                case .captcha:
                    let key = DCCaptcha.newKey()
                    captchaKey = key
                    if let data = await model.client.fetchCaptchaImage(kind: "login", key: key),
                       let image = UIImage(data: data) {
                        captchaImage = image
                    } else {
                        captchaImage = nil
                    }
                    message = "캡챠 이미지의 코드를 입력하고 다시 로그인하세요."
                default:
                    break
                }
                throw e
            }
        }
        if error == nil { return }
        if message.isEmpty { message = error ?? "" }
    }
}
