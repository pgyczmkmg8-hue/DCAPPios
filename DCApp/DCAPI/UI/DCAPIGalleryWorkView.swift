import SwiftUI
import PhotosUI

struct DCAPIGalleryWorkView: View {
    private enum PendingAction: Identifiable {
        case deleteArticle
        case upvote
        case downvote
        case hitRecommend
        case bestRecommend
        case quitMini
        case cancelTransfer
        case finishPoll

        var id: String {
            switch self {
            case .deleteArticle: return "deleteArticle"
            case .upvote: return "upvote"
            case .downvote: return "downvote"
            case .hitRecommend: return "hitRecommend"
            case .bestRecommend: return "bestRecommend"
            case .quitMini: return "quitMini"
            case .cancelTransfer: return "cancelTransfer"
            case .finishPoll: return "finishPoll"
            }
        }

        var title: String {
            switch self {
            case .deleteArticle: return "게시글을 삭제할까요?"
            case .upvote: return "게시글을 추천할까요?"
            case .downvote: return "게시글을 비추천할까요?"
            case .hitRecommend: return "실베 추천(힛추, deprecated)을 보낼까요?"
            case .bestRecommend: return "베스트 콘텐츠 추천을 보낼까요?"
            case .quitMini: return "미니 갤러리에서 탈퇴할까요?"
            case .cancelTransfer: return "내 글 이전을 취소할까요?"
            case .finishPoll: return "투표를 종료할까요?"
            }
        }

        var confirmLabel: String {
            switch self {
            case .deleteArticle: return "삭제"
            case .upvote: return "추천"
            case .downvote: return "비추천"
            case .hitRecommend: return "실베 추천"
            case .bestRecommend: return "베스트 추천"
            case .quitMini: return "탈퇴"
            case .cancelTransfer: return "이전 취소"
            case .finishPoll: return "투표 종료"
            }
        }

        var isDestructive: Bool {
            switch self {
            case .deleteArticle, .quitMini, .cancelTransfer, .finishPoll: return true
            default: return false
            }
        }
    }

    // 공통 입력
    @State private var gallery = ""
    @State private var articleNoText = ""

    // 목록 옵션
    @State private var pageText = "1"
    @State private var maxPagesText = "3"
    @State private var searchKeyword = ""
    @State private var searchType: DCArticleSearchType = .subjectM
    @State private var searchPos = ""
    @State private var headIdText = ""
    @State private var filterSelection = ""
    @State private var thumbnail = false
    @State private var lastHeadNum = ""
    @State private var listDate = ""

    // 갤러리 정보 / 미니갤 / 즐겨찾기
    @State private var infoMain = false
    @State private var uploadKind: DCUploadRestrictionKind = .img
    @State private var favoriteName = ""
    @State private var miniJoinAnswer = ""

    // 글 읽기 / 투표 / 캡챠
    @State private var readPassword = ""
    @State private var checkDeleteLimit = false
    @State private var captchaKey = ""
    @State private var captchaCode = ""

    // 확장 글쓰기
    @State private var writeSubject = ""
    @State private var writeBody = ""
    @State private var writeIsHTML = false
    @State private var writeHeadNo = ""
    @State private var writeHeadName = ""
    @State private var writeAdultCode = ""
    @State private var writeSecret = false
    @State private var writeSecretPassword = ""
    @State private var writeAutoDeleteTime = ""
    @State private var writeFix = false
    @State private var writeUseGallNick = false
    @State private var writeVote = ""
    @State private var writeAiVote = ""
    @State private var writeMoviesCSV = ""
    @State private var writeDeleteFilesCSV = ""
    @State private var writePumPairs = ""
    @State private var writeValidateOnly = false
    @State private var writeImageItem: PhotosPickerItem?
    @State private var writeImageData: Data?
    @State private var writeDcconTag = ""
    @State private var writeDcconDetailIdx = ""
    @State private var writeDcconPackageIdx = ""

    // 일반 투표
    @State private var pollTitle = ""
    @State private var pollItemsText = ""
    @State private var pollMultiple = ""
    @State private var pollPreview = false
    @State private var pollEndDate = ""
    @State private var pollPermission = ""
    @State private var pollImageItem: PhotosPickerItem?
    @State private var pollImageData: Data?
    @State private var pollVoteConfirm = ""
    @State private var pollConKey = ""
    @State private var pollId = ""
    @State private var pollFinishPassword = ""

    // AI 투표
    @State private var aiPollKey = ""
    @State private var aiPollSubject = ""
    @State private var aiPollMemo = ""
    @State private var aiPollSrcGallery = ""
    @State private var aiPollSrcNo = ""
    @State private var aiPollMultiple = false
    @State private var aiPollPermission = ""
    @State private var aiPollEndsAt = ""
    @State private var aiPollDraftTitle = ""
    @State private var aiPollDraftOptions = ""

    // 링크 미리보기 / 글 이전
    @State private var linkURL = ""

    // 상태
    @State private var busy = false
    @State private var resultText = ""
    @State private var lastAction = ""
    @State private var pendingAction: PendingAction?

    var body: some View {
        Form {
            commonSection
            listSection
            galleryInfoSection
            articleSection
            writeFullSection
            pollSection
            aiPollSection
            miscSection
            resultSection
        }
        .navigationTitle("갤러리·게시글 작업")
        .overlay {
            if busy { ProgressView() }
        }
        .confirmationDialog(
            pendingAction?.title ?? "",
            isPresented: Binding(
                get: { pendingAction != nil },
                set: { if !$0 { pendingAction = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let action = pendingAction {
                Button(action.confirmLabel, role: action.isDestructive ? .destructive : nil) {
                    executeConfirmed(action)
                }
            }
            Button("취소", role: .cancel) {
                pendingAction = nil
            }
        }
        .onChange(of: writeImageItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    writeImageData = data
                }
            }
        }
        .onChange(of: pollImageItem) { item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    pollImageData = data
                }
            }
        }
    }

    // MARK: - Sections

    private var commonSection: some View {
        Section("공통 입력") {
            TextField("갤러리 ID (예: programming, mi$abc)", text: $gallery)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("글 번호 (no)", text: $articleNoText)
                .keyboardType(.numberPad)
            TextField("캡챠 키 (선택)", text: $captchaKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("캡챠 코드 (선택)", text: $captchaCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private var listSection: some View {
        Section("목록 조회 (listGalleryFull / galleryPages)") {
            TextField("페이지 (기본 1)", text: $pageText)
                .keyboardType(.numberPad)
            TextField("검색어 (선택)", text: $searchKeyword)
            Picker("검색 대상", selection: $searchType) {
                Text("제목+내용 (subject_m)").tag(DCArticleSearchType.subjectM)
                Text("제목 (subject)").tag(DCArticleSearchType.subject)
                Text("내용 (memo)").tag(DCArticleSearchType.memo)
                Text("작성자 (name)").tag(DCArticleSearchType.name)
                Text("댓글 (comment)").tag(DCArticleSearchType.comment)
                Text("날짜 (date)").tag(DCArticleSearchType.date)
            }
            TextField("ser_pos (선택)", text: $searchPos)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("말머리 번호 headId (선택)", text: $headIdText)
                .keyboardType(.numberPad)
            Picker("필터", selection: $filterSelection) {
                Text("없음").tag("")
                Text("개념글 (recommend)").tag("recommend")
                Text("공지 (notice)").tag("notice")
                Text("베스트 (best)").tag("best")
            }
            Toggle("썸네일형 (boardtype=I)", isOn: $thumbnail)
            TextField("pageLastHeadnum (선택)", text: $lastHeadNum)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("date (선택)", text: $listDate)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("목록 조회 (listGalleryFull)") {
                let g = trimmed(gallery)
                let opts = buildListOptions()
                run("listGalleryFull") {
                    try await DCAPIBridge.shared.client.listGalleryFull(g, options: opts)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            TextField("순회 최대 페이지 (기본 3)", text: $maxPagesText)
                .keyboardType(.numberPad)
            Button("페이지 순회 (galleryPages)") {
                let g = trimmed(gallery)
                let opts = buildListOptions()
                let limit = max(1, Int(trimmed(maxPagesText)) ?? 3)
                run("galleryPages(max \(limit))") {
                    var collected: [[String: Any]] = []
                    for try await page in DCAPIBridge.shared.client.galleryPages(g, options: opts) {
                        collected.append(page)
                        if collected.count >= limit { break }
                    }
                    return collected
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)
        }
    }

    private var galleryInfoSection: some View {
        Section("갤러리 정보 / 미니갤 / 즐겨찾기") {
            Toggle("메인 갤러리로 조회 (gall_info)", isOn: $infoMain)
            Button("갤러리 정보 (galleryInfo)") {
                let g = trimmed(gallery)
                let main = infoMain
                run("galleryInfo(main: \(main))") {
                    try await DCAPIBridge.shared.client.galleryInfo(gallery: g, main: main)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            Button("연관 갤러리/디시콘 (relatedGalleryArticles)") {
                let g = trimmed(gallery)
                run("relatedGalleryArticles") {
                    try await DCAPIBridge.shared.client.relatedGalleryArticles(gallery: g)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            Button("인물 갤러리 프로필 (personGalleryProfile)") {
                let g = trimmed(gallery)
                run("personGalleryProfile") {
                    try await DCAPIBridge.shared.client.personGalleryProfile(gallery: g)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            Button("펌 갤러리 정보 (pumGalleryInfo)") {
                let g = trimmed(gallery)
                run("pumGalleryInfo") {
                    try await DCAPIBridge.shared.client.pumGalleryInfo(gallery: g)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            Picker("업로드 제한 대상", selection: $uploadKind) {
                Text("이미지 (img)").tag(DCUploadRestrictionKind.img)
                Text("동영상 (movie)").tag(DCUploadRestrictionKind.movie)
            }
            Button("업로드 제한 확인 (uploadRestriction)") {
                let g = trimmed(gallery)
                let k = uploadKind
                run("uploadRestriction(\(k.rawValue))") {
                    try await DCAPIBridge.shared.client.uploadRestriction(gallery: g, kind: k)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            TextField("즐겨찾기 갤러리 이름 (gall_nm)", text: $favoriteName)
            Button("즐겨찾기 추가 (addFavoriteGallery)") {
                let g = trimmed(gallery)
                let name = trimmed(favoriteName)
                run("addFavoriteGallery") {
                    try await DCAPIBridge.shared.client.addFavoriteGallery(gallery: g, name: name)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty || trimmed(favoriteName).isEmpty)

            Button("미니갤 가입 시작 (joinMiniGallery)") {
                let g = trimmed(gallery)
                run("joinMiniGallery") {
                    try await DCAPIBridge.shared.client.joinMiniGallery(gallery: g)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            TextField("미니갤 가입 질문 답 (선택)", text: $miniJoinAnswer)
            Button("미니갤 가입 신청 확인 (confirmMiniJoin)") {
                let g = trimmed(gallery)
                let ans = trimmed(miniJoinAnswer)
                run("confirmMiniJoin") {
                    try await DCAPIBridge.shared.client.confirmMiniJoin(gallery: g, answer: ans.isEmpty ? nil : ans)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            Button("미니갤 가입 신청 취소 (cancelMiniJoin)") {
                let g = trimmed(gallery)
                run("cancelMiniJoin") {
                    try await DCAPIBridge.shared.client.cancelMiniJoin(gallery: g)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty)

            Button("미니갤 탈퇴 (quitMiniGallery)", role: .destructive) {
                pendingAction = .quitMini
            }
            .disabled(busy || trimmed(gallery).isEmpty)
        }
    }

    private var articleSection: some View {
        Section("게시글 작업") {
            TextField("비밀글 비밀번호 (선택)", text: $readPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("본문 읽기 옵션 포함 (readArticleFull)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                let g = trimmed(gallery)
                let pw = trimmed(readPassword)
                let hId = Int(trimmed(headIdText))
                run("readArticleFull") {
                    try await DCAPIBridge.shared.client.readArticleFull(
                        gallery: g,
                        no: no,
                        password: pw.isEmpty ? nil : pw,
                        headId: hId
                    )
                }
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("원본 이미지 목록 (articleImages)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                let g = trimmed(gallery)
                run("articleImages") {
                    try await DCAPIBridge.shared.client.articleImages(gallery: g, no: no)
                }
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("수정 정보 조회 (articleModifyInfo)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                let g = trimmed(gallery)
                run("articleModifyInfo") {
                    try await DCAPIBridge.shared.client.articleModifyInfo(gallery: g, no: no)
                }
            }
            .disabled(busy || !hasGalleryAndNo)

            Toggle("삭제 제한 체크 (del_limit_chk)", isOn: $checkDeleteLimit)
            Button("게시글 삭제 (articleDelete)", role: .destructive) {
                pendingAction = .deleteArticle
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("추천 (upvoteArticle)") {
                pendingAction = .upvote
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("비추천 (downvoteArticle)") {
                pendingAction = .downvote
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("실베 추천/힛추 (hitRecommendArticle, deprecated)") {
                pendingAction = .hitRecommend
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("베스트 추천 (bestRecommendArticle)") {
                pendingAction = .bestRecommend
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("신고 웹 URL (articleReportURL)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                let g = trimmed(gallery)
                run("articleReportURL") {
                    let url = try await DCAPIBridge.shared.client.articleReportURL(gallery: g, no: no)
                    return url.absoluteString
                }
            }
            .disabled(busy || !hasGalleryAndNo)

            Button("펌 이력 조회 (articlePumHistory)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                let g = trimmed(gallery)
                run("articlePumHistory") {
                    try await DCAPIBridge.shared.client.articlePumHistory(gallery: g, no: no)
                }
            }
            .disabled(busy || !hasGalleryAndNo)
        }
    }

    private var writeFullSection: some View {
        Section("전체 옵션 글쓰기/수정/검증 (writeArticleFull)") {
            TextField("제목", text: $writeSubject)
            Toggle("본문을 HTML로 전송", isOn: $writeIsHTML)
            TextEditor(text: $writeBody)
                .frame(minHeight: 80)
                .font(writeIsHTML ? .system(.footnote, design: .monospaced) : .body)
            PhotosPicker(selection: $writeImageItem, matching: .images) {
                Text(writeImageData == nil ? "첨부 이미지 선택 (선택)" : "첨부 이미지 선택됨 (\(writeImageData?.count ?? 0) bytes)")
            }
            if writeImageData != nil {
                Button("첨부 이미지 제거", role: .destructive) {
                    writeImageData = nil
                    writeImageItem = nil
                }
            }
            TextField("말머리 번호 head_no (선택)", text: $writeHeadNo)
                .keyboardType(.numberPad)
            TextField("말머리 이름 head_name (선택)", text: $writeHeadName)
            TextField("adult_code (선택)", text: $writeAdultCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("비밀글 (secret)", isOn: $writeSecret)
            TextField("비밀글 비밀번호 (선택)", text: $writeSecretPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("auto_del_time (선택)", text: $writeAutoDeleteTime)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Toggle("매니저 고정글 (fix)", isOn: $writeFix)
            Toggle("갤러리 닉네임 사용", isOn: $writeUseGallNick)
            Toggle("검증만 수행 (validateOnly)", isOn: $writeValidateOnly)
            TextField("vote 키 (선택)", text: $writeVote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("aivote 키 (선택)", text: $writeAiVote)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("movie_data (쉼표 구분, 선택)", text: $writeMoviesCSV)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("file_del_img (쉼표 구분, 수정용)", text: $writeDeleteFilesCSV)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("pum 필드 (key=value 쉼표 구분, 선택)", text: $writePumPairs)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("디시콘 img_tag (선택)", text: $writeDcconTag)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("디시콘 detailIdx (선택)", text: $writeDcconDetailIdx)
                .keyboardType(.numberPad)
            TextField("디시콘 packageIdx (선택)", text: $writeDcconPackageIdx)
                .keyboardType(.numberPad)
            Button("글쓰기/수정/검증 실행 (writeArticleFull)") {
                submitWriteFull()
            }
            .disabled(busy || trimmed(gallery).isEmpty || trimmed(writeSubject).isEmpty)
        }
    }

    private var pollSection: some View {
        Section("투표 (createPoll / modifyArticlePoll / finishPoll)") {
            TextField("투표 제목", text: $pollTitle)
            TextField("투표 항목 (쉼표 구분)", text: $pollItemsText)
            TextField("복수 선택 최대 수 (선택)", text: $pollMultiple)
                .keyboardType(.numberPad)
            Toggle("투표 전 미리보기 (preview)", isOn: $pollPreview)
            TextField("마감 시각 endDate (선택)", text: $pollEndDate)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("참여 권한 permission (선택)", text: $pollPermission)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            PhotosPicker(selection: $pollImageItem, matching: .images) {
                Text(pollImageData == nil ? "투표 항목 0번 이미지 선택 (선택)" : "투표 이미지 선택됨 (\(pollImageData?.count ?? 0) bytes)")
            }
            if pollImageData != nil {
                Button("투표 이미지 제거", role: .destructive) {
                    pollImageData = nil
                    pollImageItem = nil
                }
            }
            Button("투표 생성 (createPoll)") {
                let g = trimmed(gallery)
                let items = splitCSV(pollItemsText)
                let opts = DCPollCreateOptions(
                    title: trimmed(pollTitle),
                    items: items,
                    images: pollImageData.map { [DCFilePart(field: "", filename: "vote0.jpg", mimeType: "image/jpeg", data: $0)] } ?? [],
                    multiple: Int(trimmed(pollMultiple)),
                    preview: pollPreview,
                    endDate: nonEmpty(pollEndDate),
                    permission: nonEmpty(pollPermission)
                )
                run("createPoll") {
                    try await DCAPIBridge.shared.client.createPoll(gallery: g, options: opts)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty || trimmed(pollTitle).isEmpty || splitCSV(pollItemsText).isEmpty)

            TextField("vote_confirm (투표 마감일 수정용)", text: $pollVoteConfirm)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("투표 마감일 수정 (modifyArticlePoll)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                let g = trimmed(gallery)
                let confirm = trimmed(pollVoteConfirm)
                let endDate = nonEmpty(pollEndDate)
                run("modifyArticlePoll") {
                    try await DCAPIBridge.shared.client.modifyArticlePoll(gallery: g, no: no, voteConfirm: confirm, endDate: endDate)
                }
            }
            .disabled(busy || !hasGalleryAndNo || trimmed(pollVoteConfirm).isEmpty)

            TextField("con_key (투표 종료용)", text: $pollConKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("poll id (투표 종료용)", text: $pollId)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("비밀번호 pw (선택)", text: $pollFinishPassword)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("투표 종료 (finishPoll)", role: .destructive) {
                pendingAction = .finishPoll
            }
            .disabled(busy || trimmed(pollConKey).isEmpty || trimmed(pollId).isEmpty)
        }
    }

    private var aiPollSection: some View {
        Section("AI 투표 (createAiPoll / aiPollDraft / saveAiPollDraft)") {
            TextField("AI 투표 제목 (subject)", text: $aiPollSubject)
            TextField("AI 투표 내용 (memo)", text: $aiPollMemo)
            TextField("원본 갤러리 src_gall_id (선택)", text: $aiPollSrcGallery)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("원본 글 번호 src_no (선택)", text: $aiPollSrcNo)
                .keyboardType(.numberPad)
            Toggle("복수 선택 (multi)", isOn: $aiPollMultiple)
            TextField("permission (선택)", text: $aiPollPermission)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("ends_at (선택)", text: $aiPollEndsAt)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("AI 투표 초안 생성 (createAiPoll)") {
                let g = trimmed(gallery)
                let srcGall = trimmed(aiPollSrcGallery)
                let srcNo = Int(trimmed(aiPollSrcNo))
                let source: (String, Int)? = (!srcGall.isEmpty && srcNo != nil) ? (srcGall, srcNo!) : nil
                let opts = DCAiPollCreateOptions(
                    subject: trimmed(aiPollSubject),
                    memo: trimmed(aiPollMemo),
                    articleNo: Int(trimmed(articleNoText)),
                    source: source,
                    multiple: aiPollMultiple,
                    permission: nonEmpty(aiPollPermission),
                    endsAt: nonEmpty(aiPollEndsAt)
                )
                run("createAiPoll") {
                    try await DCAPIBridge.shared.client.createAiPoll(gallery: g, options: opts)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty || trimmed(aiPollSubject).isEmpty)

            TextField("초안 key", text: $aiPollKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("AI 투표 초안 조회 (aiPollDraft)") {
                let g = trimmed(gallery)
                let key = trimmed(aiPollKey)
                run("aiPollDraft") {
                    try await DCAPIBridge.shared.client.aiPollDraft(gallery: g, key: key)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty || trimmed(aiPollKey).isEmpty)

            TextField("수정할 title (선택)", text: $aiPollDraftTitle)
            TextField("수정할 options (쉼표 구분, 선택)", text: $aiPollDraftOptions)
            Button("AI 투표 초안 저장 (saveAiPollDraft)") {
                let g = trimmed(gallery)
                let key = trimmed(aiPollKey)
                let options = splitCSV(aiPollDraftOptions)
                let draft = DCAiPollDraftUpdate(
                    title: nonEmpty(aiPollDraftTitle),
                    options: options.isEmpty ? nil : options,
                    multiple: aiPollMultiple,
                    permission: nonEmpty(aiPollPermission),
                    endsAt: nonEmpty(aiPollEndsAt)
                )
                run("saveAiPollDraft") {
                    try await DCAPIBridge.shared.client.saveAiPollDraft(gallery: g, key: key, draft: draft)
                }
            }
            .disabled(busy || trimmed(gallery).isEmpty || trimmed(aiPollKey).isEmpty)
        }
    }

    private var miscSection: some View {
        Section("링크 미리보기 / 내 글 이전") {
            TextField("미리보기 URL (oglink)", text: $linkURL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("링크 미리보기 (linkPreview)") {
                let url = trimmed(linkURL)
                run("linkPreview") {
                    try await DCAPIBridge.shared.client.linkPreview(url: url)
                }
            }
            .disabled(busy || trimmed(linkURL).isEmpty)

            Button("내 글 이전 정보 조회 (articleTransferInfo)") {
                guard let no = Int(trimmed(articleNoText)) else { return }
                run("articleTransferInfo") {
                    try await DCAPIBridge.shared.client.articleTransferInfo(no: no)
                }
            }
            .disabled(busy || Int(trimmed(articleNoText)) == nil)

            Button("내 글 이전 취소 (cancelArticleTransfer)", role: .destructive) {
                pendingAction = .cancelTransfer
            }
            .disabled(busy || Int(trimmed(articleNoText)) == nil)
        }
    }

    @ViewBuilder
    private var resultSection: some View {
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

    // MARK: - Helpers

    private var hasGalleryAndNo: Bool {
        !trimmed(gallery).isEmpty && Int(trimmed(articleNoText)) != nil
    }

    private var currentCaptcha: (key: String, code: String)? {
        let key = trimmed(captchaKey)
        let code = trimmed(captchaCode)
        return (!key.isEmpty && !code.isEmpty) ? (key, code) : nil
    }

    private func buildListOptions() -> DCArticleListOptions {
        DCArticleListOptions(
            page: max(1, Int(trimmed(pageText)) ?? 1),
            searchKeyword: nonEmpty(searchKeyword),
            searchType: searchType,
            searchPos: nonEmpty(searchPos),
            headId: Int(trimmed(headIdText)),
            filter: DCGalleryListFilter(rawValue: filterSelection),
            thumbnail: thumbnail,
            lastHeadNum: nonEmpty(lastHeadNum),
            date: nonEmpty(listDate)
        )
    }

    private func submitWriteFull() {
        let g = trimmed(gallery)
        var blocks: [DCWriteBlock] = []
        if writeIsHTML {
            blocks.append(.html(writeBody))
        } else {
            blocks.append(.text(writeBody))
        }
        if let writeImageData {
            blocks.append(.image(DCFilePart(field: "", filename: "photo.jpg", mimeType: "image/jpeg", data: writeImageData)))
        }
        if !trimmed(writeDcconTag).isEmpty, let detailIdx = Int(trimmed(writeDcconDetailIdx)) {
            blocks.append(.dccon(
                tag: trimmed(writeDcconTag),
                detailIdx: detailIdx,
                packageIdx: Int(trimmed(writeDcconPackageIdx))
            ))
        }
        let headText: (Int, String)?
        if let hNo = Int(trimmed(writeHeadNo)), !trimmed(writeHeadName).isEmpty {
            headText = (hNo, trimmed(writeHeadName))
        } else {
            headText = nil
        }
        let pumPairs: [(String, String)] = splitCSV(writePumPairs).compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { return nil }
            return (parts[0].trimmingCharacters(in: .whitespaces), parts[1].trimmingCharacters(in: .whitespaces))
        }
        let opts = DCArticleWriteOptions(
            articleNo: Int(trimmed(articleNoText)),
            headText: headText,
            captcha: currentCaptcha,
            adultCode: nonEmpty(writeAdultCode),
            secret: writeSecret,
            secretPassword: nonEmpty(writeSecretPassword),
            autoDeleteTime: nonEmpty(writeAutoDeleteTime),
            fix: writeFix,
            useGalleryNickname: writeUseGallNick,
            vote: nonEmpty(writeVote),
            aiVote: nonEmpty(writeAiVote),
            movies: splitCSV(writeMoviesCSV),
            deleteFiles: splitCSV(writeDeleteFilesCSV),
            pum: pumPairs,
            validateOnly: writeValidateOnly
        )
        let subject = writeSubject
        run("writeArticleFull") {
            try await DCAPIBridge.shared.client.writeArticleFull(
                gallery: g,
                subject: subject,
                blocks: blocks,
                options: opts
            )
        }
    }

    private func executeConfirmed(_ action: PendingAction) {
        pendingAction = nil
        let g = trimmed(gallery)
        let no = Int(trimmed(articleNoText))
        let captcha = currentCaptcha

        switch action {
        case .deleteArticle:
            guard let no else { return }
            let checkLimit = checkDeleteLimit
            run("articleDelete") {
                try await DCAPIBridge.shared.client.articleDelete(gallery: g, no: no, checkLimit: checkLimit)
            }
        case .upvote:
            guard let no else { return }
            run("upvoteArticle") {
                try await DCAPIBridge.shared.client.upvoteArticle(gallery: g, no: no, captcha: captcha)
            }
        case .downvote:
            guard let no else { return }
            run("downvoteArticle") {
                try await DCAPIBridge.shared.client.downvoteArticle(gallery: g, no: no, captcha: captcha)
            }
        case .hitRecommend:
            guard let no else { return }
            run("hitRecommendArticle") {
                try await DCAPIBridge.shared.client.hitRecommendArticle(gallery: g, no: no)
            }
        case .bestRecommend:
            guard let no else { return }
            run("bestRecommendArticle") {
                try await DCAPIBridge.shared.client.bestRecommendArticle(gallery: g, no: no)
            }
        case .quitMini:
            run("quitMiniGallery") {
                try await DCAPIBridge.shared.client.quitMiniGallery(gallery: g)
            }
        case .cancelTransfer:
            guard let no else { return }
            run("cancelArticleTransfer") {
                try await DCAPIBridge.shared.client.cancelArticleTransfer(no: no)
            }
        case .finishPoll:
            let conKey = trimmed(pollConKey)
            let poll = trimmed(pollId)
            let pw = nonEmpty(pollFinishPassword)
            run("finishPoll") {
                try await DCAPIBridge.shared.client.finishPoll(conKey: conKey, poll: poll, password: pw)
            }
        }
    }

    private func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func nonEmpty(_ text: String) -> String? {
        let t = trimmed(text)
        return t.isEmpty ? nil : t
    }

    private func splitCSV(_ text: String) -> [String] {
        text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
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
