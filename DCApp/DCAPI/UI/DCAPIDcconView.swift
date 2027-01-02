import Foundation
import SwiftUI
import UIKit

/// 디시콘 API(`DCAPIDccons.swift`) 화면입니다.
struct DCAPIDcconView: View {
    @State private var busy = false
    @State private var resultTitle = ""
    @State private var resultText = ""
    @State private var finishedCount = 0
    @State private var pending: PendingAction?

    @State private var packageIdx = ""
    @State private var detailIdx = ""
    @State private var dcconTitle = ""
    @State private var folderName = ""

    @State private var keyword = ""
    @State private var settingData = ""
    @State private var deleteList = ""
    @State private var newFolderName = ""
    @State private var folderIcons = ""
    @State private var folderListJSON = ""

    private var folder: String { trimmed(folderName) }
    private var hasPackage: Bool { isNumber(packageIdx) }
    private var hasDetail: Bool { isNumber(detailIdx) }

    var body: some View {
        screen("디시콘") {
            inputSection
            listSection
            searchSection
            useSection
            settingSection
            folderSection
            folderItemSection
        }
    }

    private var inputSection: some View {
        Section {
            field("패키지 번호 (package_idx)", $packageIdx, number: true)
            field("디시콘 번호 (detail_idx)", $detailIdx, number: true)
            field("디시콘 이름 (title, 선택)", $dcconTitle)
            field("폴더 이름", $folderName)
        } header: {
            Text("공통 입력")
        } footer: {
            Text("번호는 보유 목록이나 최근 사용 결과에서 확인할 수 있어요.")
        }
    }

    private var listSection: some View {
        Section("목록") {
            action("보유 목록", api: "dcconList") { try await client.dcconList() }
            action("최근 사용", api: "dcconRecent") { try await client.dcconRecent() }
            action("큰 디시콘 사용 가능 여부", api: "dcconBigDccon") { try await client.dcconBigDccon() }
            action("패키지 상세", api: "dcconDetail", enabled: hasPackage) {
                try await client.dcconDetail(packageIdx: try requiredNumber(packageIdx, "패키지 번호"))
            }
            action("탭별 보유 디시콘 (패키지 번호 선택)", api: "dcconTab") {
                try await client.dcconTab(packageIdx: try optionalNumber(packageIdx, "패키지 번호"))
            }
            action("탭 안의 디시콘", api: "dcconTabItems", enabled: hasPackage) {
                try await client.dcconTabItems(packageIdx: try requiredNumber(packageIdx, "패키지 번호"))
            }
        }
    }

    private var searchSection: some View {
        Section("검색") {
            field("검색어", $keyword)
            action("보유 디시콘 검색", api: "dcconSearch", enabled: !trimmed(keyword).isEmpty) {
                try await client.dcconSearch(keyword: trimmed(keyword))
            }
            action("별칭 아이콘 목록", api: "dcconAliasIcons", enabled: hasDetail) {
                try await client.dcconAliasIcons(detailIdx: try requiredNumber(detailIdx, "디시콘 번호"))
            }
        }
    }

    private var useSection: some View {
        Section("삽입·구매·삭제") {
            action("삽입 태그 받기", api: "dcconInsert", enabled: hasPackage && hasDetail) {
                try await client.dcconInsert(try dcconRef())
            }
            action("패키지 구매", api: "dcconBuy", confirm: "패키지 \(trimmed(packageIdx))번을 구매합니다. 유료 디시콘이면 만두가 차감될 수 있어요.", enabled: hasPackage) {
                try await client.dcconBuy(packageIdx: try requiredNumber(packageIdx, "패키지 번호"))
            }
            field("지울 패키지 번호 (쉼표로 구분)", $deleteList)
            action("보유 패키지 삭제", api: "dcconDeletePackages", confirm: "패키지 \(trimmed(deleteList))번을 보유 목록에서 지웁니다.", enabled: !trimmed(deleteList).isEmpty) {
                try await client.dcconDeletePackages(try numberList(deleteList, "지울 패키지 번호"))
            }
        }
    }

    private var settingSection: some View {
        Section("탭 설정") {
            action("탭 설정 조회", api: "dcconSettings") { try await client.dcconSettings() }
            multilineField("setting_data 값 (한 줄에 하나)", $settingData)
            action("탭 설정 저장", api: "dcconSaveSettings", confirm: "탭 정렬/숨김 설정을 입력한 \(textLines(settingData).count)개 값으로 덮어씁니다.", enabled: !textLines(settingData).isEmpty) {
                try await client.dcconSaveSettings(textLines(settingData))
            }
        }
    }

    private var folderSection: some View {
        Section("폴더") {
            action("폴더 목록", api: "dcconFolders") { try await client.dcconFolders() }
            action("폴더 추가", api: "dcconAddFolder", enabled: !folder.isEmpty) {
                try await client.dcconAddFolder(name: folder)
            }
            action("폴더 삭제", api: "dcconDeleteFolder", confirm: "'\(folder)' 폴더를 지웁니다.", enabled: !folder.isEmpty) {
                try await client.dcconDeleteFolder(name: folder)
            }
            field("새 폴더 이름", $newFolderName)
            field("폴더 아이콘 값 (icons, 선택)", $folderIcons)
            action("폴더 이름/아이콘 수정", api: "dcconUpdateFolder", enabled: !folder.isEmpty && !trimmed(newFolderName).isEmpty) {
                try await client.dcconUpdateFolder(
                    oldName: folder,
                    newName: trimmed(newFolderName),
                    icons: trimmed(folderIcons).isEmpty ? nil : trimmed(folderIcons)
                )
            }
            multilineField("folder_list JSON 배열", $folderListJSON)
            action("폴더 순서 저장", api: "dcconUpdateFolderList", confirm: "폴더 목록을 입력한 JSON으로 덮어씁니다.", enabled: !trimmed(folderListJSON).isEmpty) {
                try await client.dcconUpdateFolderList(try folderList())
            }
        }
    }

    private var folderItemSection: some View {
        Section {
            action("폴더에 디시콘 넣기", api: "dcconAddToFolder", enabled: hasPackage && hasDetail && !folder.isEmpty) {
                try await client.dcconAddToFolder(try dcconRef(), folderNames: folder)
            }
            action("폴더에서 디시콘 빼기", api: "dcconRemoveFromFolder", confirm: "'\(folder)' 폴더에서 디시콘 \(trimmed(detailIdx))번을 뺍니다.", enabled: hasPackage && hasDetail && !folder.isEmpty) {
                try await client.dcconRemoveFromFolder(try dcconRef(), folderName: folder)
            }
        } header: {
            Text("폴더 안의 디시콘")
        } footer: {
            Text("넣을 때는 위의 폴더 이름을 folder_names 값으로 그대로 보냅니다.")
        }
    }

    private func multilineField(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text, axis: .vertical)
            .lineLimit(2...8)
            .font(.system(.footnote, design: .monospaced))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func dcconRef() throws -> DCDcconRef {
        DCDcconRef(
            packageIdx: try requiredNumber(packageIdx, "패키지 번호"),
            detailIdx: try requiredNumber(detailIdx, "디시콘 번호"),
            title: trimmed(dcconTitle).isEmpty ? nil : trimmed(dcconTitle)
        )
    }

    private func folderList() throws -> [Any] {
        // iOS 자동 구두점이 바꾼 따옴표는 JSON 문법에 맞게 되돌립니다.
        let text = folderListJSON
            .replacingOccurrences(of: "\u{201C}", with: "\"")
            .replacingOccurrences(of: "\u{201D}", with: "\"")
        guard let list = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [Any] else {
            throw DCError.message("folder_list가 올바른 JSON 배열이 아닙니다.")
        }
        return list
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

private extension DCAPIDcconView {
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

/// 쉼표나 공백으로 나눈 번호 목록입니다.
private func numberList(_ text: String, _ name: String) throws -> [Int] {
    let parts = text.components(separatedBy: CharacterSet(charactersIn: ", \n\t")).filter { !$0.isEmpty }
    guard !parts.isEmpty else { throw DCError.message("\(name)을(를) 입력하세요.") }
    return try parts.map { try requiredNumber($0, name) }
}

/// 빈 줄을 뺀 줄 목록입니다.
private func textLines(_ text: String) -> [String] {
    text.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}
