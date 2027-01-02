import SwiftUI

struct DCAPISearchView: View {
    @State private var keyword = ""
    @State private var type: DCSearchType = .searchMain
    @State private var pageText = ""
    @State private var sortSelection = ""
    @State private var busy = false
    @State private var resultText = ""
    @State private var lastAction = ""

    var body: some View {
        Form {
            Section("검색 옵션") {
                TextField("검색어 (keyword)", text: $keyword)
                Picker("검색 종류 (search_type)", selection: $type) {
                    Text("통합 (search_main)").tag(DCSearchType.searchMain)
                    Text("갤러리명 (gall_name)").tag(DCSearchType.gallName)
                    Text("위키 (wiki)").tag(DCSearchType.wiki)
                    Text("게시글 (gall_content)").tag(DCSearchType.gallContent)
                    Text("동영상 (movie)").tag(DCSearchType.movie)
                    Text("펌 갤러리 (pum_gall)").tag(DCSearchType.pumGall)
                    Text("자동완성 (default)").tag(DCSearchType.default)
                }
                TextField("페이지 (선택)", text: $pageText)
                    .keyboardType(.numberPad)
                Picker("정렬 (gall_content 전용)", selection: $sortSelection) {
                    Text("기본").tag("")
                    Text("랭크업 (rankup)").tag("rankup")
                    Text("최신순 (recency)").tag("recency")
                }
            }

            Section {
                Button("통합 검색 실행 (search)") {
                    let kw = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                    let opts = DCSearchOptions(
                        type: type,
                        page: Int(pageText.trimmingCharacters(in: .whitespacesAndNewlines)),
                        sort: DCSearchSort(rawValue: sortSelection)
                    )
                    run("search(\(type.rawValue))") {
                        try await DCAPIBridge.shared.client.search(kw, options: opts)
                    }
                }
                .disabled(busy || keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
        .navigationTitle("통합 검색 API")
        .overlay {
            if busy { ProgressView() }
        }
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
