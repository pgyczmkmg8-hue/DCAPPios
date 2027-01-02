import Foundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 업로드 API(`DCAPIMedia.swift`) 화면입니다.
struct DCAPIMediaView: View {
    @State private var busy = false
    @State private var resultTitle = ""
    @State private var resultText = ""
    @State private var finishedCount = 0
    @State private var pending: PendingAction?

    @State private var gallery = ""

    @State private var imageItems: [PhotosPickerItem] = []
    @State private var movieItem: PhotosPickerItem?

    @State private var thumbnail = ""
    @State private var width = ""
    @State private var height = ""
    @State private var movieDescription = ""
    @State private var movieTags = ""
    @State private var allowDownload = false
    @State private var movieToken = ""
    @State private var movieNo = ""

    @State private var showVoiceImporter = false
    @State private var voiceFile: DCFilePart?
    @State private var voiceFileError = ""
    @State private var voiceName = ""
    @State private var voiceDownloadable = false
    @State private var voiceKey = ""

    private var galleryID: String { trimmed(gallery) }
    private var hasGallery: Bool { !galleryID.isEmpty }

    var body: some View {
        screen("미디어 업로드") {
            inputSection
            imageSection
            movieUploadSection
            movieInfoSection
            voiceSection
            voiceDownloadSection
        }
        .fileImporter(isPresented: $showVoiceImporter, allowedContentTypes: [.audio]) { result in
            loadVoice(result)
        }
    }

    private var inputSection: some View {
        Section("공통 입력") {
            field("갤러리 ID (동영상·보이스용)", $gallery)
        }
    }

    private var imageSection: some View {
        Section {
            PhotosPicker(
                selection: $imageItems,
                maxSelectionCount: 20,
                matching: .images,
                preferredItemEncoding: .compatible
            ) {
                Label(imageItems.isEmpty ? "사진 고르기" : "사진 \(imageItems.count)장 선택됨", systemImage: "photo.on.rectangle")
            }
            action("이미지 업로드", api: "uploadImages", enabled: !imageItems.isEmpty) {
                var files: [DCFilePart] = []
                for (index, item) in imageItems.enumerated() {
                    files.append(try await imagePart(item, index: index))
                }
                return try await client.uploadImages(files)
            }
        } header: {
            Text("이미지")
        } footer: {
            Text("결과의 이미지 주소는 자동짤 화면에서 쓸 수 있어요.")
        }
    }

    private var movieUploadSection: some View {
        Section {
            PhotosPicker(selection: $movieItem, matching: .videos, preferredItemEncoding: .compatible) {
                Label(movieItem == nil ? "동영상 고르기" : "동영상 선택됨", systemImage: "video")
            }
            action("동영상 업로드", api: "uploadMovie", enabled: hasGallery && movieItem != nil) {
                guard let movieItem else { throw DCError.message("동영상을 고르세요.") }
                let result = try await client.uploadMovie(gallery: galleryID, file: try await moviePart(movieItem))
                fillMovieInfo(result)
                return result
            }
        } header: {
            Text("동영상 업로드")
        } footer: {
            Text("업로드하면 아래 정보 등록 칸에 썸네일과 크기가 채워집니다.")
        }
    }

    private var movieInfoSection: some View {
        Section("동영상 정보") {
            Group {
                field("썸네일 (mv_thumb)", $thumbnail)
                field("너비", $width, number: true)
                field("높이", $height, number: true)
                field("설명 (선택)", $movieDescription)
                field("태그 (선택)", $movieTags)
                Toggle("다운로드 허용", isOn: $allowDownload)
            }
            action("정보 등록", api: "uploadMovieInfo", enabled: hasGallery && !trimmed(thumbnail).isEmpty && isNumber(width) && isNumber(height)) {
                let result = try await client.uploadMovieInfo(
                    gallery: galleryID,
                    thumbnail: trimmed(thumbnail),
                    width: try requiredNumber(width, "너비"),
                    height: try requiredNumber(height, "높이"),
                    allowDownload: allowDownload,
                    description: optionalText(movieDescription),
                    tags: optionalText(movieTags)
                )
                let token = DCJson.str(result["mv_token"])
                let number = DCJson.str(result["mv_no"])
                if !token.isEmpty { movieToken = token }
                if !number.isEmpty { movieNo = number }
                return result
            }
            Group {
                field("mv_token (수정용)", $movieToken)
                field("mv_no (수정용)", $movieNo)
            }
            action("정보 수정", api: "uploadModifyMovieInfo", enabled: hasGallery && !trimmed(movieToken).isEmpty && !trimmed(movieNo).isEmpty) {
                try await client.uploadModifyMovieInfo(
                    gallery: galleryID,
                    token: trimmed(movieToken),
                    movieNo: trimmed(movieNo),
                    allowDownload: allowDownload,
                    description: optionalText(movieDescription),
                    tags: optionalText(movieTags)
                )
            }
        }
    }

    private var voiceSection: some View {
        Section {
            Button {
                showVoiceImporter = true
            } label: {
                Label(voiceFile?.filename ?? "음성 파일 고르기", systemImage: "waveform")
            }
            if !voiceFileError.isEmpty {
                Text(voiceFileError).font(.footnote).foregroundStyle(.red)
            }
            field("닉네임 (로그인하지 않았을 때)", $voiceName)
            Toggle("다운로드 허용", isOn: $voiceDownloadable)
            action("보이스 올리기", api: "uploadVoice", confirm: "\(galleryID) 갤러리에 음성 파일을 올립니다.", enabled: hasGallery && voiceFile != nil) {
                guard let voiceFile else { throw DCError.message("음성 파일을 고르세요.") }
                return try await client.uploadVoice(
                    gallery: galleryID,
                    file: voiceFile,
                    name: optionalText(voiceName),
                    downloadable: voiceDownloadable
                )
            }
        } header: {
            Text("보이스")
        }
    }

    private var voiceDownloadSection: some View {
        Section("보이스 주소") {
            field("보이스 키 (vr)", $voiceKey)
            action("보이스 다운로드 주소", api: "uploadVoiceDownload", enabled: !trimmed(voiceKey).isEmpty) {
                try await client.uploadVoiceDownload(vr: trimmed(voiceKey))
            }
        }
    }

    private func optionalText(_ text: String) -> String? {
        trimmed(text).isEmpty ? nil : trimmed(text)
    }

    /// 업로드 응답의 썸네일·크기를 정보 등록 칸에 채웁니다.
    private func fillMovieInfo(_ result: [String: Any]) {
        if let first = (result["thum_url_arr"] as? [Any])?.first { thumbnail = DCJson.str(first) }
        let newWidth = DCJson.int(result["width"])
        let newHeight = DCJson.int(result["height"])
        if newWidth > 0 { width = String(newWidth) }
        if newHeight > 0 { height = String(newHeight) }
    }

    /// 고른 사진을 파일로 만듭니다. 실제 데이터로 형식을 판별하고 HEIC는 JPEG로 바꿉니다.
    private func imagePart(_ item: PhotosPickerItem, index: Int) async throws -> DCFilePart {
        guard let data = try await item.loadTransferable(type: Data.self) else {
            throw DCError.message("\(index + 1)번째 사진을 읽지 못했어요.")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              let type = UTType(identifier as String) else {
            throw DCError.message("\(index + 1)번째 사진의 형식을 알 수 없어요.")
        }
        if type.conforms(to: .heic) || type.conforms(to: .heif) {
            guard let jpeg = UIImage(data: data)?.jpegData(compressionQuality: 0.95) else {
                throw DCError.message("\(index + 1)번째 사진을 JPEG로 바꾸지 못했어요.")
            }
            return DCFilePart(field: "upload[\(index)]", filename: "image_\(index).jpg", mimeType: "image/jpeg", data: jpeg)
        }
        return DCFilePart(
            field: "upload[\(index)]",
            filename: "image_\(index).\(type.preferredFilenameExtension ?? "jpg")",
            mimeType: type.preferredMIMEType ?? "image/jpeg",
            data: data
        )
    }

    private func moviePart(_ item: PhotosPickerItem) async throws -> DCFilePart {
        guard let data = try await item.loadTransferable(type: Data.self) else {
            throw DCError.message("동영상을 읽지 못했어요.")
        }
        let type = item.supportedContentTypes.first { $0.conforms(to: .movie) } ?? .mpeg4Movie
        return DCFilePart(
            field: "avatar",
            filename: "movie.\(type.preferredFilenameExtension ?? "mp4")",
            mimeType: type.preferredMIMEType ?? "video/mp4",
            data: data
        )
    }

    private func loadVoice(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let type = UTType(filenameExtension: url.pathExtension)
            voiceFile = DCFilePart(
                field: "upfile",
                filename: url.lastPathComponent,
                mimeType: type?.preferredMIMEType ?? "application/octet-stream",
                data: try Data(contentsOf: url)
            )
            voiceFileError = ""
        } catch {
            voiceFile = nil
            voiceFileError = "음성 파일을 읽지 못했어요: \(error.localizedDescription)"
        }
    }
}

// MARK: - 실행·결과 공통

private typealias APIOperation = @MainActor () async throws -> Any

/// 확인을 기다리는 동작입니다.
private struct PendingAction {
    let title: String
    let message: String
    let operation: APIOperation
}

private extension DCAPIMediaView {
    var client: DCClient { DCAPIBridge.shared.client }

    /// 입력 Section 뒤에 결과 Section과 확인 창을 붙인 화면입니다.
    func screen<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        let sections = content()
        return ScrollViewReader { proxy in
            Form {
                sections
                resultSection
            }
            .onChange(of: finishedCount) { _ in
                withAnimation { proxy.scrollTo("result", anchor: .top) }
            }
        }
        .navigationTitle(title)
        .overlay { if busy { ProgressView() } }
        .confirmationDialog(
            pending?.title ?? "",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible,
            presenting: pending
        ) { item in
            Button("실행", role: .destructive) { run(item.title, item.operation) }
            Button("취소", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
    }

    var resultSection: some View {
        Section {
            Text(resultText.isEmpty ? "아직 실행한 API가 없어요" : resultText)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .id("result")
        } header: {
            Text(resultTitle.isEmpty ? "결과" : "결과 · \(resultTitle)")
                .textCase(nil)
        }
    }

    func field(_ title: String, _ text: Binding<String>, number: Bool = false) -> some View {
        TextField(title, text: text)
            .keyboardType(number ? .numberPad : .default)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    /// API 하나를 실행하는 버튼입니다. `confirm`이 있으면 확인을 받은 뒤에 실행합니다.
    func action(
        _ title: String,
        api: String,
        confirm: String? = nil,
        enabled: Bool = true,
        operation: @escaping APIOperation
    ) -> some View {
        Button(role: confirm == nil ? nil : .destructive) {
            let name = "\(title) (\(api))"
            if let confirm {
                pending = PendingAction(title: name, message: confirm, operation: operation)
            } else {
                run(name, operation)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(api).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .disabled(busy || !enabled)
    }

    func run(_ title: String, _ operation: @escaping APIOperation) {
        guard !busy else { return }
        busy = true
        resultTitle = title
        resultText = "실행 중…"
        Task {
            do {
                resultText = DCJson.pretty(try await operation())
            } catch {
                resultText = "오류: " + ((error as? LocalizedError)?.errorDescription ?? "\(error)")
            }
            busy = false
            finishedCount += 1
        }
    }

    func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private func requiredNumber(_ text: String, _ name: String) throws -> Int {
    guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        throw DCError.message("\(name)에 숫자를 입력하세요.")
    }
    return value
}

private func isNumber(_ text: String) -> Bool {
    Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
}
