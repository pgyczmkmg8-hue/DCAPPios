import Foundation
import SwiftUI
import UIKit

/// 갤러리 관리 API(`DCAPIManagement.swift`) 화면입니다.
struct DCAPIManagementView: View {
    @State private var busy = false
    @State private var resultTitle = ""
    @State private var resultText = ""
    @State private var finishedCount = 0
    @State private var pending: PendingAction?

    @State private var gallery = ""
    @State private var no = ""
    @State private var commentNo = ""

    @State private var headNo = ""
    @State private var noticeOrder = ""

    @State private var rel1 = ""
    @State private var rel2 = ""
    @State private var imgSrc = ""
    @State private var imageSubject = ""

    @State private var historyCategory = ""
    @State private var historyPage = 1
    @State private var historyMine = false
    @State private var historySearch = ""

    @State private var entrustMemo = ""
    @State private var appointMode = ""

    @State private var blockHours = "1"
    @State private var blockCategory = DCManagementBlockCategory.custom.rawValue
    @State private var blockReason = ""

    @State private var useProxyUntil = false
    @State private var proxyUntil = Date()
    @State private var useCellularUntil = false
    @State private var cellularUntil = Date()
    @State private var useImageUntil = false
    @State private var imageUntil = Date()
    @State private var imageStatus = ""

    @State private var isMainGallery = false

    private var galleryID: String { trimmed(gallery) }
    private var hasGallery: Bool { !galleryID.isEmpty }
    private var hasArticle: Bool { hasGallery && isNumber(no) }
    private var hasImage: Bool { !trimmed(rel1).isEmpty && !trimmed(rel2).isEmpty }
    private var target: String { "\(galleryID) \(trimmed(no))번 글" }

    var body: some View {
        screen("갤러리 관리") {
            inputSection
            articleSection
            imageSection
            historySection
            managerSection
            blockUserSection
            noMemberSection
            urlSection
        }
    }

    private var inputSection: some View {
        Section {
            field("갤러리 ID (미니 mi$, 인물 pr$)", $gallery)
            field("글 번호", $no, number: true)
            field("댓글 번호 (댓글 작성자 차단용, 선택)", $commentNo, number: true)
        } header: {
            Text("공통 입력")
        } footer: {
            Text("로그인과 해당 갤러리의 매니저 권한이 필요합니다.")
        }
    }

    private var articleSection: some View {
        Section("글 관리") {
            action("공지 지정/해제", api: "managementSetNotice", confirm: "\(target)의 공지 상태를 바꿉니다.", enabled: hasArticle) {
                try await client.managementSetNotice(gallery: galleryID, no: try requiredNumber(no, "글 번호"))
            }
            action("개념글 지정/해제", api: "managementSetRecommend", confirm: "\(target)의 개념글 상태를 바꿉니다.", enabled: hasArticle) {
                try await client.managementSetRecommend(gallery: galleryID, no: try requiredNumber(no, "글 번호"))
            }
            action("끌어올리기", api: "managementBump", confirm: "\(target)을 끌어올립니다.", enabled: hasArticle) {
                try await client.managementBump(gallery: galleryID, no: try requiredNumber(no, "글 번호"))
            }
            action("오늘의 글로 고정", api: "managementFixToday", confirm: "\(target)을 오늘의 글로 고정합니다.", enabled: hasArticle) {
                try await client.managementFixToday(gallery: galleryID, no: try requiredNumber(no, "글 번호"))
            }
            field("말머리 번호", $headNo, number: true)
            action("말머리 변경", api: "managementChangeHeadText", confirm: "\(target)의 말머리를 \(trimmed(headNo))번으로 바꿉니다.", enabled: hasArticle && isNumber(headNo)) {
                try await client.managementChangeHeadText(
                    gallery: galleryID,
                    no: try requiredNumber(no, "글 번호"),
                    headNo: try requiredNumber(headNo, "말머리 번호")
                )
            }
            field("공지 순서 (글 번호를 쉼표로 구분)", $noticeOrder)
            action("공지 순서 변경", api: "managementReorderNotices", confirm: "\(galleryID) 공지 순서를 \(trimmed(noticeOrder))(으)로 바꿉니다.", enabled: hasArticle && !trimmed(noticeOrder).isEmpty) {
                try await client.managementReorderNotices(
                    gallery: galleryID,
                    no: try requiredNumber(no, "글 번호"),
                    order: try numberList(noticeOrder, "공지 순서")
                )
            }
        }
    }

    private var imageSection: some View {
        Section {
            field("rel1 (data-rel1)", $rel1)
            field("rel2 (data-rel2)", $rel2)
            field("이미지 주소 (imgSrc, 차단용)", $imgSrc)
            field("글 제목 (subject, 차단용)", $imageSubject)
            action("이미지 차단", api: "managementBlockImage", confirm: "\(target)의 이미지를 차단합니다.", enabled: hasArticle && hasImage && !trimmed(imgSrc).isEmpty) {
                try await client.managementBlockImage(
                    gallery: galleryID,
                    no: try requiredNumber(no, "글 번호"),
                    target: imageTarget,
                    imgSrc: trimmed(imgSrc),
                    subject: imageSubject
                )
            }
            action("이미지 차단 해제", api: "managementClearImageBlock", confirm: "\(galleryID)에서 이 이미지의 차단을 풉니다.", enabled: hasGallery && hasImage) {
                try await client.managementClearImageBlock(gallery: galleryID, target: imageTarget)
            }
        } header: {
            Text("이미지 차단")
        }
    }

    private var imageTarget: DCManagementImageTarget {
        DCManagementImageTarget(rel1: trimmed(rel1), rel2: trimmed(rel2))
    }

    private var historySection: some View {
        Section("관리 내역") {
            Picker("분류", selection: $historyCategory) {
                Text("지정 안 함").tag("")
                Text("차단").tag(DCManagementHistoryCategory.avoid.rawValue)
                Text("삭제").tag(DCManagementHistoryCategory.delete.rawValue)
                Text("설정").tag(DCManagementHistoryCategory.setting.rawValue)
            }
            Stepper("페이지 \(historyPage)", value: $historyPage, in: 1...9999)
            Toggle("내 처리 내역만", isOn: $historyMine)
            field("검색어 (선택)", $historySearch)
            action("관리 내역 조회", api: "managementHistory", enabled: hasGallery) {
                try await client.managementHistory(
                    gallery: galleryID,
                    category: DCManagementHistoryCategory(rawValue: historyCategory),
                    page: historyPage,
                    mine: historyMine,
                    search: trimmed(historySearch).isEmpty ? nil : trimmed(historySearch)
                )
            }
        }
    }

    private var managerSection: some View {
        Section("매니저") {
            action("매니저 정보 조회", api: "managementManagerInfo", enabled: hasGallery) {
                try await client.managementManagerInfo(gallery: galleryID)
            }
            field("위임 메모", $entrustMemo)
            action("매니저 위임 신청", api: "managementEntrust", confirm: "\(galleryID) 매니저 위임을 신청합니다.", enabled: hasGallery && !trimmed(entrustMemo).isEmpty) {
                try await client.managementEntrust(gallery: galleryID, memo: entrustMemo)
            }
            field("임명 응답 mode 값", $appointMode)
            action("임명 수락", api: "managementRespondAppointment · agree=1", confirm: "\(galleryID) 매니저 임명을 수락합니다.", enabled: hasGallery && !trimmed(appointMode).isEmpty) {
                try await client.managementRespondAppointment(gallery: galleryID, mode: trimmed(appointMode), agree: true)
            }
            action("임명 거절", api: "managementRespondAppointment · agree=0", confirm: "\(galleryID) 매니저 임명을 거절합니다.", enabled: hasGallery && !trimmed(appointMode).isEmpty) {
                try await client.managementRespondAppointment(gallery: galleryID, mode: trimmed(appointMode), agree: false)
            }
        }
    }

    private var blockUserSection: some View {
        Section {
            field("차단 시간 (시간 단위)", $blockHours, number: true)
            Picker("사유", selection: $blockCategory) {
                Text("음란성").tag(DCManagementBlockCategory.obscene.rawValue)
                Text("광고").tag(DCManagementBlockCategory.advertisement.rawValue)
                Text("욕설").tag(DCManagementBlockCategory.cussWords.rawValue)
                Text("도배").tag(DCManagementBlockCategory.spamming.rawValue)
                Text("저작권 침해").tag(DCManagementBlockCategory.piracy.rawValue)
                Text("명예훼손").tag(DCManagementBlockCategory.defamation.rawValue)
                Text("직접 입력").tag(DCManagementBlockCategory.custom.rawValue)
            }
            if blockCategory == DCManagementBlockCategory.custom.rawValue {
                field("차단 사유", $blockReason)
            }
            action("이용자 차단", api: "managementBlockUser", confirm: blockUserMessage, enabled: hasArticle && isNumber(blockHours)) {
                try await client.managementBlockUser(
                    gallery: galleryID,
                    no: try requiredNumber(no, "글 번호"),
                    commentNo: try optionalNumber(commentNo, "댓글 번호"),
                    hours: try requiredNumber(blockHours, "차단 시간"),
                    category: DCManagementBlockCategory(rawValue: blockCategory) ?? .custom,
                    reason: blockReason
                )
            }
        } header: {
            Text("이용자 차단")
        } footer: {
            Text("공식 앱 5.3.40에서 없어진 요청이라 실패할 수 있어요. 아래 차단 페이지 주소를 쓰는 방식이 공식 앱과 같습니다.")
        }
    }

    private var blockUserMessage: String {
        let comment = trimmed(commentNo)
        let who = comment.isEmpty ? "\(target) 작성자" : "\(target)의 \(comment)번 댓글 작성자"
        return "\(who)를 \(trimmed(blockHours))시간 차단합니다."
    }

    private var noMemberSection: some View {
        Section {
            Toggle("프록시 IP 차단", isOn: $useProxyUntil)
            if useProxyUntil { DatePicker("종료", selection: $proxyUntil) }
            Toggle("통신사 IP 차단", isOn: $useCellularUntil)
            if useCellularUntil { DatePicker("종료", selection: $cellularUntil) }
            Toggle("이미지 차단", isOn: $useImageUntil)
            if useImageUntil {
                DatePicker("종료", selection: $imageUntil)
                Picker("imgStatus 값", selection: $imageStatus) {
                    Text("빈 값").tag("")
                    Text("A").tag("A")
                    Text("P").tag("P")
                    Text("M").tag("M")
                    Text("P,M").tag("P,M")
                }
            }
            action("비회원 차단 설정", api: "managementBlockNoMember", confirm: "\(galleryID)의 비회원 차단 설정을 덮어씁니다. 꺼 둔 항목은 빈 값으로 보냅니다.", enabled: hasGallery) {
                try await client.managementBlockNoMember(
                    gallery: galleryID,
                    proxyUntil: useProxyUntil ? proxyUntil : nil,
                    cellularUntil: useCellularUntil ? cellularUntil : nil,
                    image: useImageUntil
                        ? (until: imageUntil, status: DCManagementImageBlockStatus(rawValue: imageStatus) ?? DCManagementImageBlockStatus.none)
                        : nil
                )
            }
        } header: {
            Text("비회원 차단")
        } footer: {
            Text("공식 앱 5.3.40에서 없어진 요청이라 실패할 수 있어요. 종료 시각은 서울 시간으로 바꿔 보냅니다.")
        }
    }

    private var urlSection: some View {
        Section {
            Toggle("메인 갤러리", isOn: $isMainGallery)
            action("갤러리 설정 페이지 주소", api: "managementSettingsURL", enabled: hasGallery) {
                try await client.managementSettingsURL(gallery: galleryID, main: isMainGallery)
            }
            action("이용자 차단 페이지 주소", api: "managementBlockUserURL", enabled: hasArticle) {
                try await client.managementBlockUserURL(
                    gallery: galleryID,
                    no: try requiredNumber(no, "글 번호"),
                    commentNo: try optionalNumber(commentNo, "댓글 번호")
                )
            }
        } header: {
            Text("관리 웹페이지 주소")
        } footer: {
            Text("주소에 인증 값(app_id)이 들어 있으니 다른 사람에게 공유하지 마세요.")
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

private extension DCAPIManagementView {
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
