import SwiftUI

/// 알림 API 전체 화면 — 알림함·삭제·복원·설정·구독 전부
struct DCAPINotificationsFullView: View {
    private let client = DCAPIBridge.shared.client

    @State private var gallery = ""
    @State private var galleryName = ""
    @State private var articleNo = ""
    @State private var commentNo = ""
    @State private var keyword = ""
    @State private var type = "I"
    @State private var page = "1"
    @State private var idxList = ""
    @State private var restoreData = ""
    @State private var userId = ""
    @State private var nickname = ""
    @State private var subject = ""
    @State private var writeTime = ""
    @State private var configUser = ""
    @State private var managerNo = ""
    @State private var receiveOn = true
    @State private var useYn = ""
    @State private var sKeyword = ""
    @State private var sAttention = ""
    @State private var sRecomm = ""
    @State private var sActivity = ""
    @State private var sNotify = ""
    @State private var sUser = ""
    @State private var sRecommArticle = ""
    @State private var sPum = ""
    @State private var sGuestbook = ""
    @State private var sImgComment = ""
    @State private var result = ""
    @State private var busy = false
    @State private var confirmAction: ConfirmAction?

    private enum ConfirmAction: String, Identifiable {
        case deleteAll, commentAlert
        var id: String { rawValue }
    }

    var body: some View {
        Form {
            Section("공통 입력") {
                TextField("갤러리 ID", text: $gallery)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("갤러리 이름 (ko_name)", text: $galleryName)
                TextField("글 번호", text: $articleNo).keyboardType(.numberPad)
                TextField("댓글 번호", text: $commentNo).keyboardType(.numberPad)
                Picker("알림 종류", selection: $type) {
                    Text("I 내 글/댓글").tag("I")
                    Text("U 구독").tag("U")
                }
                TextField("페이지", text: $page).keyboardType(.numberPad)
            }

            Section("알림함") {
                Button("알림함 조회") { run("알림함 \(type) \(page)") { try await client.alarmMessages(type: type, page: int(page)) } }
                Button("알림함 전체 페이지") { run("알림함 전체") { try await client.alarmAllMessages(type: type) } }
                TextField("지울 idx (쉼표로 구분)", text: $idxList)
                Button("선택 알림 삭제", role: .destructive) {
                    run("알림 삭제") { try await client.alarmDeleteMessages(idxList.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }
                }
                Button("알림함 비우기", role: .destructive) { confirmAction = .deleteAll }
                TextField("복원 데이터(JSON)", text: $restoreData)
                Button("알림 복원") { run("알림 복원") { try await client.alarmRestoreMessages(data: restoreData) } }
            }

            Section("알림 설정") {
                Button("설정 조회") { run("알림 설정 조회") { try await client.alarmSettings() } }
                Group {
                    settingField("use_yn", $useYn)
                    settingField("keyword", $sKeyword)
                    settingField("attention", $sAttention)
                    settingField("recomm", $sRecomm)
                    settingField("activity", $sActivity)
                    settingField("notify", $sNotify)
                    settingField("user", $sUser)
                    settingField("recomm_article", $sRecommArticle)
                    settingField("pum", $sPum)
                    settingField("guestbook", $sGuestbook)
                    settingField("img_comment", $sImgComment)
                }
                Button("설정 변경 (빈 칸은 그대로)") {
                    run("알림 설정 변경") {
                        var update = DCAlarmSettingUpdate()
                        if let v = Int(useYn) { update.useYn = v }
                        if let v = Int(sKeyword) { update.keyword = v }
                        if let v = Int(sAttention) { update.attention = v }
                        if let v = Int(sRecomm) { update.recomm = v }
                        if let v = Int(sActivity) { update.activity = v }
                        if let v = Int(sNotify) { update.notify = v }
                        if let v = Int(sUser) { update.user = v }
                        if let v = Int(sRecommArticle) { update.recommArticle = v }
                        if let v = Int(sPum) { update.pum = v }
                        if let v = Int(sGuestbook) { update.guestbook = v }
                        if let v = Int(sImgComment) { update.imgComment = v }
                        return try await client.updateAlarmSettingsValues(update)
                    }
                }
            }

            Section("구독 목록") {
                Button("구독 글 목록 (전체)") { run("구독 글 전체") { try await client.notificationsArticles(type: type) } }
                Button("개념글 구독 목록") { run("개념글 구독") { try await client.notificationsRecommends() } }
                Button("공지 구독 목록") { run("공지 구독") { try await client.notificationsNotices() } }
                Button("갤러리 구독 글 목록") { run("갤러리 구독 글") { try await client.galleryAlarmArticles(gallery: gallery, type: type) } }
                Button("갤러리 이용자 구독 목록") { run("이용자 구독") { try await client.galleryAlarmUsers(gallery: gallery) } }
                Button("갤러리 키워드 목록") { run("키워드 목록") { try await client.galleryAlarmKeywords(gallery: gallery) } }
            }

            Section("글 구독") {
                TextField("작성자 닉네임", text: $nickname)
                TextField("제목", text: $subject)
                TextField("작성 시각 (선택)", text: $writeTime)
                Button("글 구독 (정보 직접 입력)") {
                    run("글 구독") {
                        try await client.subscribeArticleExplicit(gallery: gallery, no: int(articleNo), galleryName: galleryName, nickname: nickname, subject: subject, writeTime: writeTime.isEmpty ? nil : writeTime)
                    }
                }
                Button("글 구독 (글 정보 자동)") { run("글 구독 자동") { try await client.subscribeArticle(gallery: gallery, no: int(articleNo)) } }
                Button("글 구독 해제") { run("글 구독 해제") { try await client.unsubscribeArticle(gallery: gallery, no: int(articleNo)) } }
                TextField("이용자 user_id", text: $userId)
                Button("이용자 구독") {
                    run("이용자 구독") {
                        try await client.subscribeUser(gallery: gallery, userId: userId, galleryName: galleryName.isEmpty ? nil : galleryName, nickname: nickname.isEmpty ? nil : nickname)
                    }
                }
                Button("이용자 구독 해제") { run("이용자 구독 해제") { try await client.unsubscribeUser(gallery: gallery, userId: userId) } }
            }

            Section("키워드 · 개념글 · 공지") {
                TextField("키워드", text: $keyword)
                Button("키워드 구독") {
                    run("키워드 구독") { try await client.subscribeKeyword(gallery: gallery, keyword: keyword, galleryName: galleryName.isEmpty ? nil : galleryName) }
                }
                Button("키워드 해제") {
                    run("키워드 해제") { try await client.unsubscribeKeyword(gallery: gallery, keyword: keyword, galleryName: galleryName.isEmpty ? nil : galleryName) }
                }
                Button("키워드 전체 해제") { run("키워드 전체 해제") { try await client.unsubscribeAllKeywords(gallery: gallery) } }
                Button("개념글 구독") { run("개념글 구독") { try await client.subscribeRecommend(gallery: gallery, galleryName: galleryName.isEmpty ? nil : galleryName) } }
                Button("개념글 해제") { run("개념글 해제") { try await client.unsubscribeRecommend(gallery: gallery, galleryName: galleryName.isEmpty ? nil : galleryName) } }
                Button("공지 구독") { run("공지 구독") { try await client.subscribeNotice(gallery: gallery, galleryName: galleryName.isEmpty ? nil : galleryName) } }
                Button("공지 해제") { run("공지 해제") { try await client.unsubscribeNotice(gallery: gallery, galleryName: galleryName.isEmpty ? nil : galleryName) } }
            }

            Section("댓글 · 글 알림") {
                Button("댓글 알림 켜기", role: .destructive) { confirmAction = .commentAlert }
                Button("글 알림 구독 상태") {
                    run("글 알림 상태") { try await client.articleAlarmConfig(gallery: gallery, no: int(articleNo), user: configUser.isEmpty ? nil : configUser) }
                }
                TextField("상태 조회 user (선택)", text: $configUser)
                Toggle("이 글 알림 수신", isOn: $receiveOn)
                Button("이 글 수신 설정 저장") {
                    run("이 글 수신 설정") { try await client.setReceive(gallery: gallery, no: int(articleNo), receive: receiveOn) }
                }
            }

            Section("마이너 갤러리 매니저 알림") {
                TextField("알림 번호", text: $managerNo).keyboardType(.numberPad)
                Button("매니저 알림 조회") { run("매니저 알림") { try await client.minorNotification(gallery: gallery) } }
                Button("매니저 알림 확인") { run("매니저 알림 확인") { try await client.confirmMinorNotification(gallery: gallery, no: int(managerNo)) } }
            }

            if !result.isEmpty {
                Section("결과") {
                    Text(result).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("알림 API")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(busy)
        .overlay { if busy { ProgressView() } }
        .confirmationDialog("실행할까요?", isPresented: Binding(get: { confirmAction != nil }, set: { if !$0 { confirmAction = nil } }), titleVisibility: .visible) {
            switch confirmAction {
            case .deleteAll:
                Button("알림함 비우기", role: .destructive) { run("알림함 비우기") { try await client.alarmDeleteAll() } }
            case .commentAlert:
                Button("댓글 알림 켜기", role: .destructive) {
                    run("댓글 알림 켜기") { try await client.subscribeCommentAlert(gallery: gallery, no: int(articleNo), commentNo: int(commentNo)) }
                }
            case .none:
                EmptyView()
            }
            Button("취소", role: .cancel) {}
        }
    }

    private func settingField(_ title: String, _ text: Binding<String>) -> some View {
        TextField("\(title) (0/1, 비움=변경 안 함)", text: text).keyboardType(.numberPad)
    }

    private func int(_ s: String) -> Int { Int(s.trimmingCharacters(in: .whitespaces)) ?? 0 }

    private func run(_ label: String, _ work: @escaping () async throws -> Any?) {
        busy = true
        result = "실행 중… \(label)"
        Task {
            do {
                let value = try await work()
                result = "[\(label)]\n" + DCJson.pretty(value)
            } catch {
                result = "[\(label)] 오류: " + ((error as? LocalizedError)?.errorDescription ?? "\(error)")
            }
            busy = false
        }
    }
}
