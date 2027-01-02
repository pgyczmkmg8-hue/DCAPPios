import SwiftUI
import UniformTypeIdentifiers

/// 댓글 API 전체 테스트 화면 (댓글 목록·이미지 댓글·검색·작성·답글·수정·보이스·삭제)
struct DCAPICommentsView: View {
    private let client = DCAPIBridge.shared.client

    @State private var gallery = ""
    @State private var articleNo = ""
    @State private var commentNo = ""
    @State private var parentNo = ""
    @State private var parentUser = ""
    @State private var keyword = ""
    @State private var fileNo = ""
    @State private var content = ""
    @State private var sort = ""
    @State private var page = "1"
    @State private var password = ""
    @State private var bestChk = "N"
    @State private var bestComno = "0"
    @State private var useGalleryNickname = false
    @State private var bigDccon = false
    @State private var captchaKey = ""
    @State private var captchaCode = ""
    @State private var dcconTag = ""
    @State private var dcconDetail = ""
    @State private var result = ""
    @State private var busy = false
    @State private var confirmDelete = false
    @State private var showVoiceImporter = false

    var body: some View {
        Form {
            Section("대상") {
                TextField("갤러리 ID (예: programming, mi$abc)", text: $gallery)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("글 번호", text: $articleNo).keyboardType(.numberPad)
                TextField("댓글 번호 (수정/삭제/위치)", text: $commentNo).keyboardType(.numberPad)
                TextField("답글 대상 댓글 번호", text: $parentNo).keyboardType(.numberPad)
                TextField("답글 대상 user_id (선택)", text: $parentUser)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("비밀글 비밀번호 (선택)", text: $password)
            }

            Section("목록 옵션") {
                TextField("정렬 (new/reply 또는 비움)", text: $sort)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("페이지", text: $page).keyboardType(.numberPad)
                TextField("이미지 댓글 fileNo (이미지 댓글 조회용)", text: $fileNo)
        }

            Section("목록 / 검색") {
                Button("댓글 목록") { run("댓글 목록") { try await client.commentList(gallery: gallery, no: int(articleNo), options: listOptions()) } }
                Button("댓글 전체 페이지") { run("댓글 전체") { try await client.allComments(gallery: gallery, no: int(articleNo), options: listOptions()) } }
                Button("이미지 댓글 목록") { run("이미지 댓글") { try await client.imageComments(gallery: gallery, no: int(articleNo), fileNo: fileNo, options: listOptions()) } }
                TextField("검색어", text: $keyword)
                Button("댓글 검색") { run("댓글 검색") { try await client.searchComments(gallery: gallery, no: int(articleNo), keyword: keyword.isEmpty ? nil : keyword) } }
                Button("내 댓글 검색") { run("내 댓글 검색") { try await client.searchComments(gallery: gallery, no: int(articleNo), keyword: keyword.isEmpty ? nil : keyword, mine: true) } }
            }

            Section("작성") {
                TextEditor(text: $content).frame(minHeight: 90)
                Toggle("갤러리 닉네임 사용", isOn: $useGalleryNickname)
                Toggle("큰 디시콘", isOn: $bigDccon)
                TextField("디시콘 태그 (선택)", text: $dcconTag)
                TextField("디시콘 detailIdx (선택)", text: $dcconDetail).keyboardType(.numberPad)
                TextField("캡차 키 (rand_code)", text: $captchaKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("캡차 코드", text: $captchaCode)
                TextField("best_chk", text: $bestChk)
                TextField("best_comno", text: $bestComno).keyboardType(.numberPad)
                Button("댓글 등록") { run("댓글 등록") { try await client.writeCommentContent(gallery: gallery, no: int(articleNo), content: writeContent(), options: writeOptions()) } }
                Button("답글 등록") {
                    run("답글 등록") {
                        let parent = DCCommentParent(commentNo: int(parentNo), userId: parentUser.isEmpty ? nil : parentUser)
                        return try await client.replyComment(gallery: gallery, no: int(articleNo), parent: parent, content: writeContent(), options: writeOptions())
                    }
                }
                Button("댓글 수정") {
                    run("댓글 수정") {
                        try await client.modifyComment(gallery: gallery, no: int(articleNo), commentNo: int(commentNo), content: writeContent(), options: writeOptions())
                    }
                }
                Button("댓글 수정 정보") { run("댓글 수정 정보") { try await client.commentModifyInfo(gallery: gallery, no: int(articleNo), commentNo: int(commentNo)) } }
            }

            Section("보이스 댓글") {
                Button("음성 파일 고르기") { showVoiceImporter = true }
                Button("보이스 댓글 등록") {
                    run("보이스 댓글") {
                        guard let part = pickedVoice else { throw DCError.message("음성 파일을 먼저 고르세요") }
                        return try await client.writeVoiceComment(gallery: gallery, no: int(articleNo), file: part, options: voiceOptions())
                    }
                }
            }

            Section("삭제") {
                Button("댓글 삭제", role: .destructive) { confirmDelete = true }
            }

            if !result.isEmpty {
                Section("결과") {
                    Text(result).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("댓글 API")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .confirmationDialog("댓글을 삭제할까요?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("삭제", role: .destructive) {
                run("댓글 삭제") {
                    let best = DCCommentArticleContext(bestChk: bestChk, bestComno: int(bestComno))
                    return try await client.deleteComment(gallery: gallery, no: int(articleNo), commentNo: int(commentNo), article: best)
                }
            }
            Button("취소", role: .cancel) {}
        }
        .fileImporter(isPresented: $showVoiceImporter, allowedContentTypes: [.audio], allowsMultipleSelection: false) { response in
            if case .success(let urls) = response, let url = urls.first {
                pickedVoice = try? loadFile(url)
            }
        }
    }

    @State private var pickedVoice: DCFilePart?

    private func listOptions() -> DCCommentListOptions {
        DCCommentListOptions(page: max(1, int(page)), sort: sort.isEmpty ? nil : sort, password: password.isEmpty ? nil : password, commentNo: commentNo.isEmpty ? nil : Int(commentNo))
    }

    private func writeOptions() -> DCCommentWriteOptions {
        var options = DCCommentWriteOptions()
        options.parent = parentNo.isEmpty ? nil : DCCommentParent(commentNo: int(parentNo), userId: parentUser.isEmpty ? nil : parentUser)
        options.article = DCCommentArticleContext(bestChk: bestChk, bestComno: int(bestComno))
        options.useGalleryNickname = useGalleryNickname
        options.bigDccon = bigDccon
        if !captchaKey.isEmpty { options.captcha = (captchaKey, captchaCode) }
        return options
    }

    private func voiceOptions() -> DCVoiceCommentOptions {
        var options = DCVoiceCommentOptions()
        options.text = content.isEmpty ? nil : content
        options.useGalleryNickname = useGalleryNickname
        options.article = DCCommentArticleContext(bestChk: bestChk, bestComno: int(bestComno))
        return options
    }

    private func writeContent() -> DCCommentContent {
        if !dcconTag.isEmpty {
            return .dccons([DCCommentDccon(tag: dcconTag, detailIdx: int(dcconDetail))])
        }
        return .text(content)
    }

    private func loadFile(_ url: URL) throws -> DCFilePart {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "audio/mpeg"
        return DCFilePart(field: "upfile", filename: url.lastPathComponent, mimeType: mime, data: data)
    }

    private func int(_ s: String) -> Int { Int(s.trimmingCharacters(in: .whitespaces)) ?? 0 }

    private func run(_ label: String, _ work: @escaping () async throws -> Any?) {
        busy = true
        result = "실행 중… \(label)"
        Task {
            do {
                let value = try await work()
                result = "[\(label)]\n" + (value is URL ? (value as! URL).absoluteString : DCJson.pretty(value))
            } catch {
                result = "[\(label)] 오류: " + ((error as? LocalizedError)?.errorDescription ?? "\(error)")
            }
            busy = false
        }
    }
}
