import SwiftUI

struct DCAPIGallogView: View {
    @State private var userId = ""
    @State private var category: DCGallogCategory = .all
    @State private var pageText = "1"
    @State private var gallCode = ""
    @State private var gallType = "G"
    @State private var busy = false
    @State private var resultText = ""
    @State private var lastAction = ""

    var body: some View {
        Form {
            Section("공통 입력") {
                TextField("갤로그 user_id", text: $userId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("분류 (category)", selection: $category) {
                    Text("전체 (all)").tag(DCGallogCategory.all)
                    Text("메인 (board)").tag(DCGallogCategory.board)
                    Text("마이너 (minor)").tag(DCGallogCategory.minor)
                    Text("미니 (mini)").tag(DCGallogCategory.mini)
                    Text("인물 (person)").tag(DCGallogCategory.person)
                }
                TextField("페이지 (기본 1)", text: $pageText)
                    .keyboardType(.numberPad)
            }

            Section("갤로그 조회") {
                Button("갤로그 웹뷰 URL (gallogURL)") {
                    let uid = trimmed(userId)
                    run("gallogURL") {
                        let url = try await DCAPIBridge.shared.client.gallogURL(userId: uid)
                        return url.absoluteString
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)

                Button("갤로그 홈 요약 (gallogHome)") {
                    let uid = trimmed(userId)
                    run("gallogHome") {
                        let home = try await DCAPIBridge.shared.client.gallogHome(userId: uid)
                        return formatHome(home)
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)

                Button("작성 글 목록 (gallogPosts: \(category.rawValue))") {
                    let uid = trimmed(userId)
                    let cat = category
                    let page = max(1, Int(trimmed(pageText)) ?? 1)
                    run("gallogPosts") {
                        let list = try await DCAPIBridge.shared.client.gallogPosts(userId: uid, category: cat, page: page)
                        return formatList(list)
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)

                Button("작성 댓글 목록 (gallogComments: \(category.rawValue))") {
                    let uid = trimmed(userId)
                    let cat = category
                    let page = max(1, Int(trimmed(pageText)) ?? 1)
                    run("gallogComments") {
                        let list = try await DCAPIBridge.shared.client.gallogComments(userId: uid, category: cat, page: page)
                        return formatList(list)
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)

                Button("스크랩 목록 (gallogScraps)") {
                    let uid = trimmed(userId)
                    let page = max(1, Int(trimmed(pageText)) ?? 1)
                    run("gallogScraps") {
                        let list = try await DCAPIBridge.shared.client.gallogScraps(userId: uid, page: page)
                        return formatList(list)
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)

                Button("방명록 (gallogGuestbook)") {
                    let uid = trimmed(userId)
                    let page = max(1, Int(trimmed(pageText)) ?? 1)
                    run("gallogGuestbook") {
                        let entries = try await DCAPIBridge.shared.client.gallogGuestbook(userId: uid, page: page)
                        return formatGuestbook(entries)
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)
            }

            Section("갤러리 코드 해석 (resolveGallogGallery)") {
                TextField("gallCode (숫자)", text: $gallCode)
                    .keyboardType(.numberPad)
                TextField("gallType (G/E/N/P/R/D/I/L 등)", text: $gallType)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                Button("갤러리 ID 변환 (resolveGallogGallery)") {
                    let code = trimmed(gallCode)
                    let type = trimmed(gallType)
                    run("resolveGallogGallery") {
                        try await DCAPIBridge.shared.client.resolveGallogGallery(gallCode: code, gallType: type)
                    }
                }
                .disabled(busy || trimmed(gallCode).isEmpty || trimmed(gallType).isEmpty)
            }

            if !resultText.isEmpty {
                Section(lastAction.isEmpty ? "결과" : "결과 — \(lastAction)") {
                    ScrollView([.vertical, .horizontal]) {
                        Text(resultText)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 400)
                }
            }
        }
        .navigationTitle("갤로그 API")
        .overlay {
            if busy { ProgressView() }
        }
    }

    private func formatHome(_ home: DCGallogHome) -> [String: Any] {
        var dict: [String: Any] = [
            "userId": home.userId,
            "nickname": home.nickname,
            "profileImage": home.profileImage
        ]
        if let todayVisitors = home.todayVisitors { dict["todayVisitors"] = todayVisitors }
        if let totalVisitors = home.totalVisitors { dict["totalVisitors"] = totalVisitors }
        if let postCount = home.postCount { dict["postCount"] = postCount }
        if let commentCount = home.commentCount { dict["commentCount"] = commentCount }
        return dict
    }

    private func formatList(_ list: DCGallogList) -> [String: Any] {
        var countsDict: [String: Int] = [:]
        for (key, value) in list.counts {
            countsDict[key.rawValue] = value
        }
        let items: [[String: Any]] = list.items.map { item in
            var dict: [String: Any] = [
                "gallCode": item.gallCode,
                "no": item.no,
                "gallType": item.gallType,
                "text": item.text,
                "galleryName": item.galleryName,
                "date": item.date
            ]
            if let commentCount = item.commentCount { dict["commentCount"] = commentCount }
            if let badge = item.badge { dict["badge"] = badge }
            if let originalTitle = item.originalTitle { dict["originalTitle"] = originalTitle }
            return dict
        }
        var result: [String: Any] = [
            "public": list.isPublic,
            "page": list.page,
            "counts": countsDict,
            "items": items
        ]
        if let nextPage = list.nextPage { result["nextPage"] = nextPage }
        return result
    }

    private func formatGuestbook(_ entries: [DCGuestbookEntry]) -> [[String: Any]] {
        entries.map { entry in
            var dict: [String: Any] = [
                "nickname": entry.nickname,
                "text": entry.text,
                "date": entry.date,
                "secret": entry.secret
            ]
            if let userId = entry.userId { dict["userId"] = userId }
            return dict
        }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func run(_ name: String, work: @escaping () async throws -> Any) {
        guard !busy else { return }
        busy = true
        lastAction = name
        Task {
            defer { busy = false }
            do {
                let value = try await work()
                resultText = DCJson.pretty(value)
            } catch {
                resultText = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            }
        }
    }
}
