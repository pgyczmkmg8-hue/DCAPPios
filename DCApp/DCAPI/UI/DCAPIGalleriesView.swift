import SwiftUI

struct DCAPIGalleriesView: View {
    @State private var userId = ""
    @State private var galleriesCSV = "programming,mi$abc"
    @State private var kind: DCGalleryKind = .main
    @State private var recommendKey = ""
    @State private var busy = false
    @State private var resultText = ""
    @State private var lastAction = ""

    var body: some View {
        Form {
            Section("입력") {
                TextField("갤로그 user_id", text: $userId)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("순위 조회 갤러리 ID (쉼표 구분)", text: $galleriesCSV)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Picker("갤러리 종류 (kind)", selection: $kind) {
                    Text("메인 (main)").tag(DCGalleryKind.main)
                    Text("마이너 (minor)").tag(DCGalleryKind.minor)
                    Text("미니 (mini)").tag(DCGalleryKind.mini)
                    Text("인물 (person)").tag(DCGalleryKind.person)
                }
                TextField("추천 탭 key (recommend_{key})", text: $recommendKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section("갤로그 / 순위") {
                Button("갤로그 글/댓글 수 (gallogCount)") {
                    let uid = trimmed(userId)
                    run("gallogCount") {
                        try await DCAPIBridge.shared.client.gallogCount(userId: uid)
                    }
                }
                .disabled(busy || trimmed(userId).isEmpty)

                Button("갤러리 현재 순위 (galleryRank)") {
                    let ids = galleriesCSV
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    run("galleryRank") {
                        try await DCAPIBridge.shared.client.galleryRank(galleries: ids)
                    }
                }
                .disabled(busy || trimmed(galleriesCSV).isEmpty)
            }

            Section("랭킹 / 흥한 갤러리 / 메인") {
                Button("갤러리 랭킹 (galleryRanking: \(kind.rawValue))") {
                    let selected = kind
                    run("galleryRanking(\(selected.rawValue))") {
                        try await DCAPIBridge.shared.client.galleryRanking(kind: selected)
                    }
                }
                .disabled(busy)

                Button("흥한 갤러리 (hotGalleries: \(kind.rawValue))") {
                    let selected = kind
                    run("hotGalleries(\(selected.rawValue))") {
                        try await DCAPIBridge.shared.client.hotGalleries(kind: selected)
                    }
                }
                .disabled(busy)

                Button("카테고리별 추천 글 (recommendedArticles)") {
                    let key = trimmed(recommendKey)
                    run("recommendedArticles(\(key))") {
                        try await DCAPIBridge.shared.client.recommendedArticles(key: key)
                    }
                }
                .disabled(busy || trimmed(recommendKey).isEmpty)

                Button("앱 메인 화면 구성 (mainContent)") {
                    run("mainContent") {
                        try await DCAPIBridge.shared.client.mainContent()
                    }
                }
                .disabled(busy)

                Button("실시간 베스트 (liveBest)") {
                    run("liveBest") {
                        try await DCAPIBridge.shared.client.liveBest()
                    }
                }
                .disabled(busy)

                Button("카테고리 목록 (galleryCategories)") {
                    run("galleryCategories") {
                        try await DCAPIBridge.shared.client.galleryCategories()
                    }
                }
                .disabled(busy)

                Button("전체 갤러리 이름 (galleryNames, 대용량)") {
                    run("galleryNames") {
                        try await DCAPIBridge.shared.client.galleryNames()
                    }
                }
                .disabled(busy)
            }

            if !resultText.isEmpty {
                Section(lastAction.isEmpty ? "결과" : "결과 — \(lastAction)") {
                    ScrollView([.vertical, .horizontal]) {
                        Text(resultText)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 360)
                }
            }
        }
        .navigationTitle("갤러리 API")
        .overlay {
            if busy { ProgressView() }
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
