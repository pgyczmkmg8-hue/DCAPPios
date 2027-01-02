import SwiftUI
import UIKit

struct CommentRow: Identifiable {
    let id: String
    let commentNo: Int
    let name: String
    let userId: String
    let memo: String
}

struct CommentView: View {
    @EnvironmentObject private var model: APIModel

    @State private var gallery = ""
    @State private var articleNo = ""
    @State private var commentText = ""
    @State private var replyNo = ""
    @State private var replyUserId = ""
    @State private var captchaKey = ""
    @State private var captchaCode = ""
    @State private var captchaImage: UIImage?
    @State private var articleText = ""
    @State private var comments: [CommentRow] = []
    @State private var resultText = ""

    var body: some View {
        Form {
            Section("대상") {
                TextField("갤러리 ID", text: $gallery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("글 번호", text: $articleNo)
                    .keyboardType(.numberPad)
                HStack {
                    Button("글 읽기") { Task { await loadArticle() } }
                    Spacer()
                    Button("댓글 목록") { Task { await loadComments() } }
                }
                .buttonStyle(.borderless)
            }

            if !articleText.isEmpty {
                Section("글") {
                    Text(articleText).font(.footnote).textSelection(.enabled)
                }
            }

            if !comments.isEmpty {
                Section("댓글 \(comments.count)개") {
                    ForEach(comments) { comment in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("#\(comment.commentNo) \(comment.name)\(comment.userId.isEmpty ? "" : " (\(comment.userId))")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(comment.memo).font(.footnote)
                            Button("답글 대상으로 지정") {
                                replyNo = String(comment.commentNo)
                                replyUserId = comment.userId
                            }
                            .font(.caption)
                        }
                    }
                }
            }

            Section("댓글 쓰기") {
                TextField("답글 대상 댓글 번호 (비움=새 댓글)", text: $replyNo)
                    .keyboardType(.numberPad)
                TextField("답글 대상 user_id (선택)", text: $replyUserId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextEditor(text: $commentText)
                    .frame(minHeight: 80)
                if !captchaKey.isEmpty {
                    if let captchaImage {
                        Image(uiImage: captchaImage).resizable().scaledToFit().frame(maxHeight: 60)
                    }
                    TextField("캡챠 코드", text: $captchaCode)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Button("등록") { Task { await submitComment() } }
                    .disabled(commentText.isEmpty)
            }

            if !resultText.isEmpty {
                Section("결과") {
                    Text(resultText).font(.footnote).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("댓글 · 글 보기")
    }

    private func loadArticle() async {
        guard let no = Int(articleNo) else { return }
        await model.run("글 읽기 \(gallery)/\(no)") {
            let view = try await model.client.readArticle(gallery: gallery, no: no)
            let info = DCJson.first(view["view_info"])
            let main = DCJson.first(view["view_main"])
            articleText = "제목: \(DCJson.str(info["subject"]))\n작성자: \(DCJson.str(info["name"]))\n\n\(DCJson.str(main["memo"]))"
            if articleText.count > 3000 { articleText = String(articleText.prefix(3000)) + "…" }
            return "제목: \(DCJson.str(info["subject"]))"
        }
    }

    private func loadComments() async {
        guard let no = Int(articleNo) else { return }
        await model.run("댓글 목록 \(gallery)/\(no)") {
            let result = try await model.client.listComments(gallery: gallery, no: no)
            let list = DCJson.list(result["comment_list"])
            comments = list.enumerated().map { index, item in
                let commentNo = DCJson.int(item["comment_no"])
                let name = DCJson.str(item["name"])
                let userId = DCJson.str(item["user_id"])
                let memo = DCJson.str(item["comment_memo"])
                return CommentRow(id: "\(index)-\(commentNo)", commentNo: commentNo, name: name, userId: userId, memo: memo)
            }
            return "\(comments.count)개 (total \(DCJson.int(result["total_comment"])))"
        }
    }

    private func submitComment() async {
        guard let no = Int(articleNo) else { return }
        let replyTargetNo = Int(replyNo)
        let parent: (commentNo: Int, userId: String)? = replyTargetNo.map { ($0, replyUserId) }
        let captcha = captchaKey.isEmpty ? nil : (captchaKey, captchaCode.trimmingCharacters(in: .whitespaces))
        let error = await model.run("댓글 쓰기 \(gallery)/\(no)") {
            do {
                let result = try await model.client.writeComment(
                    gallery: gallery,
                    no: no,
                    content: commentText,
                    parent: parent,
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
                    if let data = await model.client.fetchCaptchaImage(kind: "comment", key: key, gallery: gallery),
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
