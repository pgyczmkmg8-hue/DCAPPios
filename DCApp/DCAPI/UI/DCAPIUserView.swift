import Foundation
import SwiftUI
import UIKit

/// 사용자 API(`DCAPIUser.swift`) 화면입니다.
struct DCAPIUserView: View {
    @State private var busy = false
    @State private var resultTitle = ""
    @State private var resultText = ""
    @State private var finishedCount = 0
    @State private var pending: PendingAction?

    @State private var favoriteOrder = ""

    @State private var folderNo = ""
    @State private var folderName = ""
    @State private var moveTo = ""
    @State private var sortTarget = ""

    @State private var scrapGallery = ""
    @State private var scrapNo = ""
    @State private var scrapType = ""
    @State private var scrapList = ""
    @State private var moveScrapNo = ""
    @State private var scrapVisible = true

    private var hasFolder: Bool { isNumber(folderNo) }
    private var hasScrapTarget: Bool { !trimmed(scrapGallery).isEmpty && isNumber(scrapNo) }

    var body: some View {
        screen("사용자") {
            gallerySection
            hitconSection
            folderSection
            folderSortSection
            scrapSection
            scrapListSection
            scrapMoveSection
        }
    }

    private var gallerySection: some View {
        Section {
            action("내 갤러리와 즐겨찾기", api: "userMyGalleries") { try await client.userMyGalleries() }
            action("관리 중인 갤러리", api: "userManagedGalleries") { try await client.userManagedGalleries() }
            action("가입한 미니 갤러리", api: "userJoinedMiniGalleries") { try await client.userJoinedMiniGalleries() }
            multilineField("즐겨찾기 순서 (갤러리 ID를 한 줄에 하나)", $favoriteOrder)
            action("즐겨찾기 순서 저장", api: "userSortFavorites", confirm: "즐겨찾기 순서를 입력한 \(textLines(favoriteOrder).count)개 갤러리 순서로 저장합니다.", enabled: !textLines(favoriteOrder).isEmpty) {
                try await client.userSortFavorites(textLines(favoriteOrder))
            }
            action("즐겨찾기 모두 삭제", api: "userClearFavorites", confirm: "계정의 즐겨찾기를 전부 지웁니다. 되돌릴 수 없어요.") {
                try await client.userClearFavorites()
            }
        } header: {
            Text("내 갤러리·즐겨찾기")
        } footer: {
            Text("이 화면의 기능은 모두 로그인이 필요합니다.")
        }
    }

    private var hitconSection: some View {
        Section("힛콘") {
            action("사용 여부 조회", api: "userHitcon") { try await client.userHitcon() }
            action("힛콘 켜기", api: "userHitcon · use=1") { try await client.userHitcon(use: true) }
            action("힛콘 끄기", api: "userHitcon · use=0") { try await client.userHitcon(use: false) }
        }
    }

    private var folderSection: some View {
        Section("스크랩 폴더") {
            action("폴더 목록", api: "userScrapFolders") { try await client.userScrapFolders() }
            field("폴더 번호 (아래 기능 공통)", $folderNo, number: true)
            field("폴더 이름", $folderName)
            action("새 폴더 만들기", api: "userEditScrapFolder · mode=add", enabled: !trimmed(folderName).isEmpty) {
                try await client.userEditScrapFolder(mode: "add", name: trimmed(folderName))
            }
            action("폴더 이름 변경", api: "userEditScrapFolder · mode=modify", enabled: hasFolder && !trimmed(folderName).isEmpty) {
                try await client.userEditScrapFolder(
                    mode: "modify",
                    name: trimmed(folderName),
                    folderNo: try requiredNumber(folderNo, "폴더 번호")
                )
            }
            field("삭제할 때 스크랩을 옮길 폴더 번호 (선택)", $moveTo, number: true)
            action("폴더 삭제", api: "userDeleteScrapFolder", confirm: deleteFolderMessage, enabled: hasFolder) {
                try await client.userDeleteScrapFolder(
                    folderNo: try requiredNumber(folderNo, "폴더 번호"),
                    moveTo: try optionalNumber(moveTo, "옮길 폴더 번호")
                )
            }
        }
    }

    private var deleteFolderMessage: String {
        let destination = trimmed(moveTo)
        let folder = "스크랩 폴더 \(trimmed(folderNo))번을 지웁니다."
        return destination.isEmpty
            ? folder + " 옮길 폴더를 정하지 않아 안의 스크랩도 지워질 수 있어요."
            : folder + " 안의 스크랩은 \(destination)번 폴더로 옮깁니다."
    }

    private var folderSortSection: some View {
        Section("스크랩 폴더 순서") {
            field("기준 폴더 번호", $sortTarget, number: true)
            action("기준 폴더 앞으로", api: "userSortScrapFolder · prev", enabled: hasFolder && isNumber(sortTarget)) {
                try await sortFolder(.prev)
            }
            action("기준 폴더 뒤로", api: "userSortScrapFolder · next", enabled: hasFolder && isNumber(sortTarget)) {
                try await sortFolder(.next)
            }
        }
    }

    private var scrapSection: some View {
        Section("스크랩") {
            field("갤러리 ID", $scrapGallery)
            field("글 번호", $scrapNo, number: true)
            field("스크랩 종류 (type, 선택)", $scrapType)
            action("글 스크랩", api: "userAddScrap", enabled: hasScrapTarget) {
                try await client.userAddScrap(try scrapTarget())
            }
            action("스크랩 삭제", api: "userDeleteScrap", confirm: "\(trimmed(scrapGallery)) \(trimmed(scrapNo))번 글의 스크랩을 지웁니다.", enabled: hasScrapTarget) {
                try await client.userDeleteScrap(try scrapTarget())
            }
        }
    }

    private var scrapListSection: some View {
        Section {
            multilineField("갤러리ID 글번호 [type]", $scrapList)
            action("여러 글 스크랩", api: "userAddScraps", enabled: hasFolder && !textLines(scrapList).isEmpty) {
                try await client.userAddScraps(
                    folderNo: try requiredNumber(folderNo, "폴더 번호"),
                    targets: try scrapTargets()
                )
            }
        } header: {
            Text("여러 글 스크랩")
        } footer: {
            Text("한 줄에 글 하나씩, 공백으로 구분해 적으세요. 위의 폴더 번호에 저장합니다.")
        }
    }

    private var scrapMoveSection: some View {
        Section {
            field("스크랩 번호 (scrap)", $moveScrapNo)
            Toggle("공개", isOn: $scrapVisible)
            action("폴더 이동/공개 여부 변경", api: "userMoveScrap", enabled: hasFolder && !trimmed(moveScrapNo).isEmpty) {
                try await client.userMoveScrap(
                    trimmed(moveScrapNo),
                    folderNo: try requiredNumber(folderNo, "폴더 번호"),
                    visible: scrapVisible
                )
            }
        } header: {
            Text("스크랩 이동")
        } footer: {
            Text("위의 폴더 번호로 옮깁니다.")
        }
    }

    private func multilineField(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical)
            .lineLimit(2...8)
            .font(.system(.footnote, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func sortFolder(_ direction: DCUserScrapDirection) async throws -> [String: Any] {
        try await client.userSortScrapFolder(
            folderNo: try requiredNumber(folderNo, "폴더 번호"),
            direction: direction,
            target: try requiredNumber(sortTarget, "기준 폴더 번호")
        )
    }

    private func scrapTarget() throws -> DCUserScrapTarget {
        DCUserScrapTarget(
            id: trimmed(scrapGallery),
            no: try requiredNumber(scrapNo, "글 번호"),
            type: trimmed(scrapType).isEmpty ? nil : trimmed(scrapType)
        )
    }

    private func scrapTargets() throws -> [DCUserScrapTarget] {
        try textLines(scrapList).map { line in
            let parts = line.split(separator: " ").map { String($0) }
            guard parts.count == 2 || parts.count == 3, let no = Int(parts[1]) else {
                throw DCError.message("'\(line)' 줄을 '갤러리ID 글번호 [type]' 형식으로 고치세요.")
            }
            return DCUserScrapTarget(id: parts[0], no: no, type: parts.count == 3 ? parts[2] : nil)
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

private extension DCAPIUserView {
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

/// 비어 있으면 nil, 숫자가 아니면 오류입니다.
private func optionalNumber(_ text: String, _ name: String) throws -> Int? {
    text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : try requiredNumber(text, name)
}

/// 빈 줄을 뺀 줄 목록입니다.
private func textLines(_ text: String) -> [String] {
    text.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}
