import SwiftUI

struct NotificationsView: View {
    @EnvironmentObject private var model: APIModel

    @State private var gallery = ""
    @State private var alarmKind = "I"
    @State private var messageLines: [String] = []
    @State private var settingsText = ""
    @State private var subsText = ""
    @State private var keyword = ""
    @State private var articleNo = ""
    @State private var resultText = ""

    private var galleryID: String { gallery.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Form {
            Section("갤러리 ID (구독 기능에 사용)") {
                TextField("예: programming, mi$abc", text: $gallery)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section("알림함") {
                Picker("종류", selection: $alarmKind) {
                    Text("I 내 글/댓글").tag("I")
                    Text("U 구독").tag("U")
                }
                .pickerStyle(.segmented)
                Button("알림함 조회") {
                    Task {
                        await model.run("알림함 \(alarmKind)") {
                            let items = try await model.client.alarmMessages(type: alarmKind, page: 1)
                            messageLines = items.map { item in
                                let line = "[\(DCJson.str(item["alarm_type"]))] \(DCJson.str(item["title"]))"
                                    + " — \(DCJson.str(item["gall_ko_name"]))"
                                    + " / \(DCJson.str(item["message"]))"
                                    + " (idx \(DCJson.str(item["idx"])), 글 \(DCJson.str(item["content_no"])), 댓글 \(DCJson.str(item["comment_no"])))"
                                    + " \(DCJson.str(item["regdate"]))"
                                return line.trimmingCharacters(in: .whitespaces)
                            }
                            return "\(messageLines.count)개"
                        }
                    }
                }
                ForEach(messageLines, id: \.self) { line in
                    Text(line).font(.footnote).textSelection(.enabled)
                }
            }

            Section("알림 설정") {
                Button("설정 조회") {
                    Task {
                        await model.run("알림 설정 조회") {
                            let result = try await model.client.alarmSettings()
                            settingsText = DCJson.pretty(result)
                            return String(settingsText.prefix(300))
                        }
                    }
                }
                HStack {
                    Button("use_yn 켜기") { Task { await updateUseYn("1") } }
                    Button("use_yn 끄기") { Task { await updateUseYn("0") } }
                }
                .buttonStyle(.borderless)
                if !settingsText.isEmpty {
                    Text(settingsText).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }

            Section("구독 목록") {
                Button("구독 목록 조회") {
                    Task { await loadSubscriptions() }
                }
                if !subsText.isEmpty {
                    Text(subsText).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }

            Section("키워드 알림") {
                TextField("키워드", text: $keyword)
                    .autocorrectionDisabled()
                HStack {
                    Button("키워드 구독") { Task { await keywordAction(true) } }
                    Button("키워드 해제") { Task { await keywordAction(false) } }
                }
                .buttonStyle(.borderless)
            }

            Section("개념글 / 공지 알림") {
                HStack {
                    Button("개념글 구독") { Task { await topicAction("recom", true) } }
                    Button("개념글 해제") { Task { await topicAction("recom", false) } }
                }
                .buttonStyle(.borderless)
                HStack {
                    Button("공지 구독") { Task { await topicAction("notify", true) } }
                    Button("공지 해제") { Task { await topicAction("notify", false) } }
                }
                .buttonStyle(.borderless)
            }

            Section("글 알림") {
                TextField("글 번호", text: $articleNo)
                    .keyboardType(.numberPad)
                HStack {
                    Button("글 구독") { Task { await articleAction("sub") } }
                    Button("글 구독 해제") { Task { await articleAction("unsub") } }
                }
                .buttonStyle(.borderless)
                HStack {
                    Button("이 글 수신 끄기") { Task { await setReceive(false) } }
                    Button("이 글 수신 켜기") { Task { await setReceive(true) } }
                }
                .buttonStyle(.borderless)
            }

            if !resultText.isEmpty {
                Section("결과") {
                    Text(resultText).font(.footnote).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("알림")
    }

    private func updateUseYn(_ value: String) async {
        let error = await model.run("알림 설정 use_yn=\(value)") {
            let result = try await model.client.updateAlarmSettings([("use_yn", value)])
            resultText = DCJson.pretty(result)
            return resultText
        }
        if let error { resultText = error }
    }

    private func loadSubscriptions() async {
        let error = await model.run("구독 목록 조회") {
            var parts: [String] = []
            let kinds: [(String, String?)] = [
                ("article", "type=\(alarmKind)"),
                ("user", nil),
                ("keyword", nil),
                ("recomm", nil),
                ("notify", nil)
            ]
            for (kind, note) in kinds {
                do {
                    let result = try await model.client.alarmSubscriptions(
                        kind: kind,
                        gallery: galleryID.isEmpty ? nil : galleryID,
                        type: kind == "article" ? alarmKind : nil
                    )
                    let items = DCJson.list(result["lists"])
                    let header = "■ \(kind)\(note.map { " (\($0))" } ?? "") — \(items.count)개"
                    let lines = items.map { "  " + DCJson.pretty($0) }
                    parts.append(([header] + lines).joined(separator: "\n"))
                } catch {
                    parts.append("■ \(kind) — 오류: \((error as? LocalizedError)?.errorDescription ?? "\(error)")")
                }
            }
            subsText = parts.joined(separator: "\n\n")
            return String(subsText.prefix(200))
        }
        if let error { resultText = error }
    }

    private func keywordAction(_ subscribe: Bool) async {
        let value = keyword.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        let error = await model.run(subscribe ? "키워드 구독" : "키워드 해제") {
            let result = subscribe
                ? try await model.client.subscribeKeyword(gallery: galleryID, keyword: value)
                : try await model.client.unsubscribeKeyword(gallery: galleryID, keyword: value)
            resultText = DCJson.pretty(result)
            return "\(value) → \(resultText)"
        }
        if let error { resultText = error }
    }

    private func topicAction(_ kind: String, _ enabled: Bool) async {
        let name = kind == "recom" ? "개념글" : "공지"
        let error = await model.run("\(name) \(enabled ? "구독" : "해제")") {
            let result = try await model.client.subscribeGalleryTopic(gallery: galleryID, kind: kind, enabled: enabled)
            resultText = DCJson.pretty(result)
            return "\(galleryID) → \(resultText)"
        }
        if let error { resultText = error }
    }

    private func articleAction(_ action: String) async {
        guard let no = Int(articleNo) else { return }
        let error = await model.run(action == "sub" ? "글 구독 \(no)" : "글 구독 해제 \(no)") {
            let result = action == "sub"
                ? try await model.client.subscribeArticle(gallery: galleryID, no: no)
                : try await model.client.unsubscribeArticle(gallery: galleryID, no: no)
            resultText = DCJson.pretty(result)
            return resultText
        }
        if let error { resultText = error }
    }

    private func setReceive(_ receive: Bool) async {
        guard let no = Int(articleNo) else { return }
        let error = await model.run("글 수신 \(receive ? "켜기" : "끄기") \(no)") {
            let result = try await model.client.setReceive(gallery: galleryID, no: no, receive: receive)
            resultText = DCJson.pretty(result)
            return resultText
        }
        if let error { resultText = error }
    }
}
