import SwiftUI
import PhotosUI
import UIKit

struct WriteView: View {
    @EnvironmentObject private var model: APIModel

    @State private var gallery = ""
    @State private var subject = ""
    @State private var bodyText = ""
    @State private var isHTML = false
    @State private var pickerItem: PhotosPickerItem?
    @State private var imageData: Data?
    @State private var captchaKey = ""
    @State private var captchaCode = ""
    @State private var captchaImage: UIImage?
    @State private var resultText = ""

    var body: some View {
        Form {
            Section("대상") {
                TextField("갤러리 ID (예: programming, mi$abc)", text: $gallery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("제목", text: $subject)
            }
            Section("본문") {
                Toggle("HTML로 보내기", isOn: $isHTML)
                TextEditor(text: $bodyText)
                    .frame(minHeight: 140)
                    .font(isHTML ? .system(.footnote, design: .monospaced) : .body)
            }
            Section("사진") {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Text(imageData == nil ? "사진 고르기" : "사진 바꾸기")
                }
                if let imageData, let image = UIImage(data: imageData) {
                    HStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 120)
                        Spacer()
                        Button("빼기", role: .destructive) {
                            self.imageData = nil
                            self.pickerItem = nil
                        }
                    }
                }
            }
            if !captchaKey.isEmpty {
                Section("캡챠") {
                    if let captchaImage {
                        Image(uiImage: captchaImage).resizable().scaledToFit().frame(maxHeight: 60)
                    }
                    TextField("캡챠 코드", text: $captchaCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            Section {
                Button("등록") {
                    Task { await submit() }
                }
                .disabled(gallery.trimmingCharacters(in: .whitespaces).isEmpty || subject.isEmpty)
            }
            if !resultText.isEmpty {
                Section("결과") {
                    Text(resultText).font(.footnote).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("글쓰기")
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    imageData = data
                }
            }
        }
    }

    private func submit() async {
        let galleryID = gallery.trimmingCharacters(in: .whitespaces)
        let captcha = captchaKey.isEmpty ? nil : (captchaKey, captchaCode.trimmingCharacters(in: .whitespaces))
        let error = await model.run("글쓰기 \(galleryID)") {
            do {
                var blocks: [DCWriteBlock] = []
                if isHTML {
                    blocks.append(.html(bodyText))
                } else {
                    blocks.append(.text(bodyText))
                }
                if let imageData {
                    blocks.append(.image(DCFilePart(field: "", filename: "photo.jpg", mimeType: "image/jpeg", data: imageData)))
                }
                let result = try await model.client.write(
                    gallery: galleryID,
                    subject: subject,
                    blocks: blocks,
                    captcha: captcha
                )
                captchaKey = ""
                captchaCode = ""
                captchaImage = nil
                resultText = DCJson.pretty(result)
                return String(resultText.prefix(300))
            } catch let e as DCError {
                if case .captcha = e {
                    let key = DCCaptcha.newKey()
                    captchaKey = key
                    if let data = await model.client.fetchCaptchaImage(kind: "article", key: key, gallery: galleryID),
                       let image = UIImage(data: data) {
                        captchaImage = image
                    } else {
                        captchaImage = nil
                    }
                }
                throw e
            }
        }
        if let error { resultText = error }
    }
}
