import SwiftUI
import Combine

/// 지정 닉네임은 같은 글자를 직접 입력한 일반 닉네임과 전송 방식이 다르다.
struct AnonNickname {
    let designated: String
    let locked: Bool
    private let galleryKey: String?
    var editing: Bool
    var text: String

    init(info: [String: Any] = [:], gallery: String? = nil) {
        let anon = info["anon"] as? Bool == true
        designated = anon ? (info["galleryNick"] as? String ?? "") : ""
        locked = designated.isEmpty && info["nickLocked"] as? Bool == true
        galleryKey = anon && !locked && info["mode"] as? String != "modify" ? gallery : nil
        let preferred = galleryKey.flatMap { AnonStore.preferredNick(for: $0) }
        editing = designated.isEmpty || preferred != nil
        if let preferred {
            text = preferred
        } else if !editing || !anon {
            text = ""
        } else {
            // 지정 닉네임이 없는 갤러리만 공통 설정을 사용한다. 잠긴 칸·글 수정은 원본 우선.
            let original = info["nick"] as? String ?? ""
            let common = AnonStore.nick
            text = galleryKey == nil && !original.isEmpty ? original : (common.isEmpty ? "ㅇㅇ" : common)
        }
    }

    var usesGallery: Bool {
        !designated.isEmpty && (!editing || text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    var value: String { usesGallery ? designated : text }
    func rememberAfterSuccess() {
        guard let galleryKey else { return }
        AnonStore.rememberNick(usesGallery ? "" : text, for: galleryKey)
    }
}

struct AnonNicknameField: View {
    @Binding var nickname: AnonNickname
    let focusInput: () -> Void

    var body: some View {
        if nickname.editing {
            TextField("닉네임", text: $nickname.text)
                .disabled(nickname.locked)
                .opacity(nickname.locked ? 0.6 : 1)
        } else {
            HStack(spacing: 4) {
                Text(nickname.designated).lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    nickname.editing = true
                    DispatchQueue.main.async { focusInput() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("지정 닉네임 대신 직접 입력")
            }
        }
    }
}

/// 앱 댓글 입력창에서 쓰는 내용 (등록은 디시 댓글 양식에 채워서 디시 페이지가 처리)
@MainActor
final class CommentComposeSession: ObservableObject, Identifiable {
    let id = UUID()
    /// 대댓글인지, 누구에게 다는지
    let isReply: Bool
    let replyNick: String
    /// 대댓글 대상 댓글 번호 (페이지가 다시 불려온 뒤 답글 칸을 다시 찾을 때 씀)
    let replyCh: String
    let anon: Bool
    @Published var hasCode = false
    @Published var codeImage: UIImage?
    /// 코드 입력칸에 회색으로 보이는 안내 (디시 페이지의 안내 문구, 예: 코드 3자리 입력)
    @Published var codePlaceholder = "코드 입력"
    var codeMaxLength = 0
    var codeExpectedLength: Int? {
        CaptchaOCR.expectedLength(from: codePlaceholder) ?? ((codeMaxLength >= 1 && codeMaxLength <= 8) ? codeMaxLength : nil)
    }

    @Published var text: String
    @Published var nickname: AnonNickname
    @Published var pw: String
    @Published var code = ""
    @Published var sending = false
    /// 등록을 눌렀는데 보안 코드를 요구해 OCR로 채운 뒤 자동으로 다시 등록할지 (한 번만)
    var autoSubmitAfterCode = false
    var autoCodeTried = false
    /// 등록 중에 다른 글로 감 → 남은 전송 단계를 이어 하지 않음
    var leftPage = false
    /// 앱이 보내고 있는 등록 번호 (nil이면 아직 보내기 전이거나 끝남)
    var jobID: String?
    /// 쓰던 글을 보관·복구할 때 쓰는 키 (글 주소 + 댓글/대댓글 대상)
    var draftKey = ""
    /// 이 입력창이 붙은 페이지 (글 주소, # 뒤 제외) — 다른 페이지로 가면 닫음
    var pageKey = ""

    init(info: [String: Any], gallery: String? = nil) {
        isReply = info["reply"] as? Bool ?? false
        replyNick = info["replyNick"] as? String ?? ""
        replyCh = info["ch"] as? String ?? ""
        anon = info["anon"] as? Bool ?? false
        hasCode = info["code"] as? Bool ?? false
        if let ph = info["codePh"] as? String, !ph.isEmpty { codePlaceholder = ph }
        codeMaxLength = (info["codeLen"] as? NSNumber)?.intValue ?? 0
        codeImage = Self.codeImage(from: info["codeImg"] as? String)
        text = info["text"] as? String ?? ""
        let pagePw = info["pw"] as? String ?? ""
        nickname = AnonNickname(info: info, gallery: gallery)
        pw = !pagePw.isEmpty ? pagePw : AnonStore.password(for: gallery)
    }

    static func codeImage(from s: String?) -> UIImage? {
        guard let s, let comma = s.firstIndex(of: ","),
              let data = Data(base64Encoded: String(s[s.index(after: comma)...])) else { return nil }
        return UIImage(data: data)
    }

    /// 같은 칸을 다시 눌렀는지 (입력창을 새로 만들지 않고 그대로 둠)
    func sameTarget(_ info: [String: Any]) -> Bool {
        (info["reply"] as? Bool ?? false) == isReply && (info["replyNick"] as? String ?? "") == replyNick
    }
}

/// 브라우저 화면 맨 아래에 뜨는 앱 댓글 입력창 (키보드 위)
struct CommentComposerHost: View {
    @ObservedObject var model: WebViewModel
    /// 키보드 윗변의 창(window) 좌표계 y (키보드가 없으면 nil) / 키보드가 창 아래를 가린 높이
    /// SwiftUI의 키보드 안전 영역 값은 글자를 칠 때(추천 줄이 바뀔 때) 실제 키보드와 10pt쯤 어긋나
    /// 입력창과 키보드 사이에 틈이 남음 → 입력창의 실제 아래 끝 위치를 재서 키보드 윗변에 맞게 보정
    @State private var keyboardTop: CGFloat?
    @State private var keyboardCover: CGFloat = 0
    @State private var correction: CGFloat = 0

    var body: some View {
        if let s = model.commentCompose {
            GeometryReader { hostGeo in
                let hostW = hostGeo.size.width
                // 듀오 옆 세로 줄(왼쪽이든 오른쪽이든)이 있으면 그 자리까지 입력창을 채움 (줄은 맨 위 시계 자리라 아래쪽은 비어 있음)
                let fillColumn = BrowserView.hasSideColumnOnly
                let cardW = hostW + (fillColumn ? hostGeo.safeAreaInsets.leading + hostGeo.safeAreaInsets.trailing : 0)
                // 세로 컨트롤바는 입력창(과 어두운 막)이 덮으므로 비워 두지 않고 화면 끝까지 씀.
                // 다만 기기의 실제 안전 영역(바형 아이폰 가로의 카메라 자리 등)은 침범하지 않음
                let sides = fillColumn ? (left: CGFloat(0), right: CGFloat(0)) : Self.hardwareSides(hostGeo.frame(in: .global))
                ZStack(alignment: .bottom) {
                    Color.black.opacity(0.22)
                        .ignoresSafeArea()
                        .onTapGesture { model.closeCommentCompose(sync: true) }
                    CommentComposer(session: s, model: model, sideLeading: sides.left, sideTrailing: sides.right, isNarrow: cardW - sides.left - sides.right < 440)
                        // 폭을 못 박지 않음: 못 박은 채 안전 영역으로 넓히면 카드가 줄 폭만큼 밀려 화면 밖으로 잘림
                        .ignoresSafeArea(.container, edges: fillColumn ? .horizontal : [])
                        .background {
                            GeometryReader { g in
                                Color.clear
                                    .onChangeCompat(of: g.frame(in: .global).maxY) { _, y in realign(composerBottom: y) }
                                    .onAppear { realign(composerBottom: g.frame(in: .global).maxY) }
                            }
                        }
                        .padding(.bottom, max(0, keyboardCover - Self.windowBottomInset + correction))
                        .transition(.move(edge: .bottom))
                }
                .frame(width: hostW, height: hostGeo.size.height, alignment: .bottom)
            }
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .id(s.id)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { n in
                guard let end = (n.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue else { return }
                let d = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                let (kbTop, cover) = Self.keyboardMetrics(fromScreenFrame: end)
                withAnimation(.easeOut(duration: d)) {
                    keyboardTop = kbTop
                    keyboardCover = cover
                    correction = 0
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { n in
                let d = (n.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
                withAnimation(.easeOut(duration: d)) { keyboardTop = nil; keyboardCover = 0; correction = 0 }
            }
        }
    }

    /// 입력창 자리가 창의 왼쪽·오른쪽 안전 영역에 걸친 폭
    private static func hardwareSides(_ frame: CGRect) -> (left: CGFloat, right: CGFloat) {
        guard let win = activeWindow else { return (0, 0) }
        let safe = win.safeAreaInsets
        return (max(0, safe.left - frame.minX), max(0, frame.maxX - (win.bounds.width - safe.right)))
    }

    /// 입력창 아래 끝이 키보드 윗변과 어긋나면 그만큼 보정 (듀오 동영상 분할처럼 앱 창이 화면 일부일 때 큰 어긋남도 여기서 맞춤)
    private func realign(composerBottom: CGFloat) {
        guard let top = keyboardTop else { return }
        let gap = top - composerBottom
        guard abs(gap) > 0.5, abs(gap) < 600 else { return }
        correction -= gap
    }

    /// 화면 좌표계의 키보드 프레임을 현재 활성 창(UIWindow) 좌표계로 변환하여 Split View에서도 정확한 높이와 y를 계산
    private static func keyboardMetrics(fromScreenFrame end: CGRect) -> (top: CGFloat?, cover: CGFloat) {
        if let win = activeWindow {
            let kbInWin = win.convert(end, from: nil)
            let overlap = win.bounds.intersection(kbInWin)
            if !overlap.isNull && overlap.height > 1 {
                let cover = max(0, win.bounds.maxY - overlap.minY)
                return (cover > 1 ? overlap.minY : nil, cover)
            }
            return (nil, 0)
        }
        let kbTop = end.minY, winH = UIScreen.main.bounds.height
        return (kbTop < winH - 1 ? kbTop : nil, max(0, winH - kbTop))
    }

    private static var activeWindow: UIWindow? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { $0.windowLevel == .normal && !$0.isHidden }
        return windows.first(where: \.isKeyWindow) ?? windows.first
    }

    private static var windowBottomInset: CGFloat {
        activeWindow?.safeAreaInsets.bottom ?? 0
    }
}

private struct CommentComposer: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject var session: CommentComposeSession
    let model: WebViewModel
    var sideLeading: CGFloat = 0
    var sideTrailing: CGFloat = 0
    var isNarrow = false
    private enum Field: Hashable { case text, nick, pw, code }
    @FocusState private var focus: Field?
    private enum Panel { case dccon, txtcon }
    @State private var panel: Panel?
    /// 댓글 입력칸(UIKit)에 키보드를 띄울지 — SwiftUI FocusState와 따로 둠 (FocusState가 UIKit 칸의 포커스를 비우는 일을 막음)
    @State private var textFocus = false
    @State private var contentH: CGFloat = 0
    @State private var textH: CGFloat = 0

    /// 댓글 입력칸 높이: 2~8줄 사이
    private static func textBoxHeight(_ h: CGFloat) -> CGFloat {
        let line = UIFont.preferredFont(forTextStyle: .body).lineHeight
        return min(max(h, line * 2), line * 8)
    }

    private func togglePanel(_ p: Panel) {
        panel = panel == p ? nil : p
        textFocus = panel == nil      // 디시콘·글자콘을 보는 동안은 키보드를 내림
        focus = nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if session.isReply {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.turn.down.right").font(.footnote)
                    Text(session.replyNick.isEmpty ? "대댓글" : "\(session.replyNick)에게 대댓글")
                        .font(fonts.styleFont(.footnote, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(.secondary)
            }
            if session.anon {
                HStack(spacing: 8) {
                    AnonNicknameField(nickname: $session.nickname) { textFocus = false; focus = .nick }
                        .focused($focus, equals: .nick)
                        .fieldBox()
                    SecureField("비밀번호", text: $session.pw)
                        .focused($focus, equals: .pw)
                        .fieldBox()
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            if session.hasCode {
                HStack(spacing: 8) {
                    if let img = session.codeImage {
                        Image(uiImage: img)
                            .resizable().scaledToFit()
                            .frame(height: 30)
                    } else {
                        Text("코드").font(fonts.styleFont(.footnote)).foregroundStyle(.secondary)
                    }
                    Button { model.refreshCommentCode() } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.borderless)
                    TextField(session.codePlaceholder, text: $session.code)
                        .focused($focus, equals: .code)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .fieldBox()
                    if !session.code.isEmpty {
                        Button { session.code = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("코드 지우기")
                    }
                }
            }
            CommentTextView(
                text: $session.text,
                placeholder: session.isReply ? "대댓글을 입력해주세요" : "댓글을 입력해주세요",
                isFocused: $textFocus,
                contentHeight: $textH,
                onCommandReturn: { model.submitComment() })
                .frame(height: Self.textBoxHeight(textH))      // 입력칸이 잰 실제 높이로 못 박음 (글이 늘 때 상자가 안 따라 늘어 글자가 상자 밖으로 나오던 문제)
                .fieldBox(minHeight: 70)
            HStack(spacing: isNarrow ? 8 : 14) {
                Button { togglePanel(.dccon) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: panel == .dccon ? "keyboard" : "face.smiling")
                        Text("디시콘")
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(fonts.styleFont(isNarrow ? .footnote : .subheadline))
                }
                .disabled(session.sending)
                Button { togglePanel(.txtcon) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: panel == .txtcon ? "keyboard" : "textformat")
                        Text("글자콘")
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .font(fonts.styleFont(isNarrow ? .footnote : .subheadline))
                }
                .disabled(session.sending)
                Spacer(minLength: 4)
                Text("\(session.text.count)자")
                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Button { model.closeCommentCompose(sync: true) } label: {
                    Text("닫기")
                        .font(fonts.styleFont(isNarrow ? .footnote : .subheadline))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Button { model.submitComment() } label: {
                    Text(session.sending ? "등록 중…" : "등록")
                        .font(fonts.styleFont(isNarrow ? .footnote : .subheadline, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(.white)
                        .padding(.horizontal, isNarrow ? 12 : 16).padding(.vertical, 7)
                        .background(DCTheme.navy.opacity(session.sending ? 0.5 : 1), in: Capsule())
                }
                .disabled(session.sending)
            }
            .buttonStyle(.plain)
            if panel != nil {
                // 디시콘·글자콘 목록은 듀오 옆 세로 줄(시계·세로 막대 자리)과 겹치지 않게 비움
                Group {
                    if panel == .dccon {
                        CommentDcconPanel(model: model)
                            .frame(height: 280)
                    } else {
                        CommentTxtconPanel(model: model)
                    }
                }
                .padding(.leading, BrowserView.hasSideColumnOnly && BrowserView.windowLeftColumn ? BrowserView.windowTrailingInset : 0)
                .padding(.trailing, BrowserView.hasSideColumnOnly && !BrowserView.windowLeftColumn ? BrowserView.windowTrailingInset : 0)
            }
        }
        // 내용이 원래 필요한 높이를 재도록 세로는 제안받은 크기에 맞추지 않음 (안 그러면 바깥 높이를 못 박은 상태에서 줄어든 크기만 재서, 글이 늘어도 상자가 안 따라 늘어남)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in contentH = h }
        .padding(.leading, max(14, sideLeading)).padding(.trailing, max(14, sideTrailing)).padding(.top, 12).padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        // 글자를 칠 때 시스템이 바깥에서 주는 높이가 131↔150pt로 번갈아 바뀌어(아래 끝은 키보드에 붙은 채 위쪽만 움직임)
        // 입력창이 위로 뜨던 것 → 내용 높이를 직접 재서 입력창 높이를 못 박음
        .frame(height: contentH > 0 ? contentH + 22 : nil, alignment: .top)
        // 배경은 아래로 길게 늘려 키보드 뒤·화면 맨 아래까지 깔음 (키보드의 둥근 모서리 뒤나 키보드가 내려갈 때 흰 바탕이 보이지 않게, 화면 모서리에서 잘려 둥글게 보임) — 기기에서 키보드 윗변 값이 실제 보이는 키보드보다 10pt쯤 높게 나와
        // 입력창과 키보드 사이에 틈이 보이는 경우가 있어서, 틈이 생겨도 입력창 배경이 이어지게 함
        .background(alignment: .top) {
            UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18, style: .continuous)
                .fill(.regularMaterial)
                .padding(.bottom, -20)
        }
        // 입력창 아래(키보드 뒤)는 키보드와 같은 회색으로 채움 — 키보드의 둥근 모서리 뒤로 흰색이 비치지 않게
        .background(alignment: .bottom) {
            Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.17, alpha: 1) : UIColor(red: 0.82, green: 0.83, blue: 0.86, alpha: 1) })
                .frame(height: 700)
                .offset(y: 700 + 20)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: -2)
        .onAppear {
            Task {
                try? await Task.sleep(for: .milliseconds(250))
                textFocus = true
            }
        }
    }
}

private extension View {
    func fieldBox(minHeight: CGFloat = 0) -> some View {
        self
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// 앱 댓글 입력창 아래에 펼치는 디시콘 목록 (고르면 바로 댓글로 등록)
private struct CommentDcconPanel: View {
    @ObservedObject var fonts = FontStore.shared
    let model: WebViewModel
    @State private var rawTabs: [DcconTab] = []
    @State private var tabs: [DcconTab] = []
    @State private var showOrder = false
    @State private var current = ""
    @State private var items: [DcconItem] = []
    @State private var loading = true
    @State private var failed = false
    @State private var picking: String?
    @State private var doubleOn = false
    @State private var firstPick: DcconItem?      // 더블콘: 먼저 고른 것
    @State private var autoDouble = false      // 꾹 눌러서 더블콘이 켜짐 → 닫으면 다시 끔
    @State private var bigOn = false
    @State private var bigStatus: DcconBigStatus?
    @State private var bigNotice = false
    @State private var bigChecking = false

    var body: some View {
        VStack(spacing: 6) {
            optionRow
            if let first = firstPick {
                DcconPickBar(item: first, hint: "두 번째를 고르면 등록돼요") { closeFirst() }
            }
            ScrollView {
                if loading {
                    ProgressView().padding(40)
                } else if items.isEmpty {
                    Text(failed ? "디시콘 목록을 불러오지 못했어요" : (CredentialStore.currentAccountID == nil ? "로그인하면 보유한 디시콘을 쓸 수 있어요" : "디시콘이 없어요"))
                        .font(fonts.styleFont(.subheadline)).foregroundStyle(.secondary).padding(40)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                        ForEach(items) { it in
                            DcconStickerCell(item: it, size: 64, busy: picking == it.id,
                                             tap: { if picking == nil { pick(it) } }, hold: { hold(it) })
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            if !tabs.isEmpty {
                HStack(spacing: 6) {
                    Button { showOrder = true } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 16))
                            .foregroundStyle(.secondary)
                            .frame(width: 32, height: 32)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("디시콘 순서 설정")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tabs) { t in
                                Button { select(t) } label: {
                                    DcconTabIcon(tab: t)
                                    .frame(width: 32, height: 32)
                                    .padding(4)
                                    .background(current == t.idx ? DCTheme.accent.opacity(0.18) : .clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(t.idx == "0" ? "최근 사용" : t.name)
                            }
                        }
                    }
                }
            }
        }
        .alert("대왕콘", isPresented: $bigNotice) {
            if let s = bigStatus, s.canIssue {
                Button("사용권 받기") { issueBig() }
                Button("취소", role: .cancel) {}
            } else {
                Button("확인", role: .cancel) {}
            }
        } message: {
            Text(bigStatus?.message ?? "대왕콘 상태를 확인하지 못했어요. 잠시 뒤 다시 눌러 주세요")
        }
        .sheet(isPresented: $showOrder) {
            DcconOrderSheet(rawTabs: rawTabs, model: model)
        }
        .onReceive(NotificationCenter.default.publisher(for: DC.sessionChanged)) { _ in
            Task { await reloadAll() }
        }
        .onReceive(NotificationCenter.default.publisher(for: DcconOrderStore.serverChanged)) { _ in
            Task {
                guard let r = await model.dcconTabs() else { return }
                rawTabs = r.tabs
                tabs = DcconOrderStore.pickerTabs(r.tabs)
                if !tabs.contains(where: { $0.idx == current }), let first = tabs.first { select(first) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: DcconOrderStore.changed)) { _ in
            tabs = DcconOrderStore.pickerTabs(rawTabs)
            if !tabs.contains(where: { $0.idx == current }), let first = tabs.first {
                select(first)
            } else if let folder = DcconFavorites.folderID(of: current) {
                items = DcconFavorites.items(of: folder)      // 보고 있는 즐겨찾기 폴더의 내용이 바뀜
            }
        }
        .task {
            guard rawTabs.isEmpty else { return }
            await reloadAll()
        }
    }

    private func reloadAll() async {
        rawTabs = []
        tabs = []
        items = []
        current = ""
        firstPick = nil
        doubleOn = false
        autoDouble = false
        bigOn = false
        bigStatus = nil
        failed = false
        loading = true
        if let r = await model.dcconTabs() {
            rawTabs = r.tabs
            tabs = DcconOrderStore.pickerTabs(r.tabs)
            if let recent = tabs.first(where: { $0.idx == "0" }) {
                current = recent.idx
                if r.current == "0" {
                    items = r.items
                } else {
                    items = await model.dcconItems(recent)
                }
            } else {
                current = r.current.isEmpty ? (tabs.first?.idx ?? "") : r.current
                items = r.items
            }
        } else {
            failed = true
        }
        loading = false
    }

    private func select(_ t: DcconTab) {
        guard t.idx != current else { return }
        current = t.idx
        loading = true
        Task {
            let list = await model.dcconItems(t)
            guard current == t.idx else { return }
            items = list
            loading = false
        }
    }

    /// 더블콘(두 개를 한 댓글에)·대왕콘(크게) 고르기
    private var optionRow: some View {
        HStack(spacing: 8) {
            chip("더블콘", on: doubleOn) {
                doubleOn.toggle()
                firstPick = nil
                autoDouble = false
            }
            chip("대왕콘", on: bigOn) { toggleBig() }
            if bigChecking { ProgressView().controlSize(.small) }
            if firstPick == nil, doubleOn {
                Text("첫 번째를 골라 주세요").font(fonts.styleFont(.footnote)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: on ? "checkmark.circle.fill" : "circle")
                .font(fonts.styleFont(.footnote, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(on ? DCTheme.accent.opacity(0.18) : Color(uiColor: .secondarySystemBackground), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func toggleBig() {
        if bigOn { bigOn = false; return }
        guard !bigChecking else { return }
        bigChecking = true
        Task {
            bigStatus = await model.dcconBigStatus()
            bigChecking = false
            if bigStatus?.enabled == true { bigOn = true } else { bigNotice = true }
        }
    }

    private func issueBig() {
        bigChecking = true
        Task {
            let expire = await model.issueDcconBig()
            bigChecking = false
            if expire > 0 {
                bigOn = true
                model.showToast("대왕콘 사용권을 받았어요 (\(DcconBigStatus.date(expire))까지)")
            } else {
                model.showToast("대왕콘 사용권을 받지 못했어요. 잠시 뒤 다시 해 주세요")
            }
        }
    }

    /// 꾹 누름: 더블콘을 켜고 첫 번째 칸에 넣음 (등록하지 않음)
    private func hold(_ it: DcconItem) {
        guard picking == nil else { return }
        if !doubleOn { doubleOn = true; autoDouble = true }
        firstPick = it
    }

    private func closeFirst() {
        firstPick = nil
        if autoDouble { doubleOn = false; autoDouble = false }
    }

    private func pick(_ it: DcconItem) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if doubleOn && firstPick == nil {
            firstPick = it
            return
        }
        picking = it.id
        let first = doubleOn ? firstPick : nil
        Task {
            if await model.sendCommentDccon(it, first: first, big: bigOn) { firstPick = nil }
            picking = nil
        }
    }
}

/// 대왕콘 사용권 상태 (디시: 식별 코드 기준 당일 글 2개·댓글 4개 작성 시 1일간 사용)
struct DcconBigStatus {
    let has: Bool          // 디시가 상태를 내려준 계정인지 (로그인한 식별 코드)
    let loggedIn: Bool
    let enabled: Bool
    let expire: Int
    let articles: Int
    let comments: Int

    var canIssue: Bool { has && !enabled && articles >= 2 && comments >= 4 }

    var message: String {
        let rule = "당일 글 2개, 댓글 4개를 쓰면 1일간 대왕콘을 쓸 수 있어요."
        if !has { return loggedIn ? "이 계정에서는 대왕콘을 쓸 수 없어요.\n\(rule)" : "대왕콘은 로그인한 식별 코드(고정닉)만 쓸 수 있어요.\n\(rule)" }
        if canIssue { return "조건을 채웠어요. 사용권을 받을까요?" }
        return "\(rule)\n지금 글 \(articles)개, 댓글 \(comments)개를 썼어요."
    }

    static func date(_ seconds: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.dateFormat = "M월 d일 HH:mm"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

// MARK: - 글자콘

struct TxtconColor: Hashable {
    let hex: String
    let on: Bool
}

struct TxtconInfo {
    let bg: [TxtconColor]
    let font: [TxtconColor]
    let recent: [String]
    let max: Int
}

private extension Color {
    init(txtconHex hex: String) {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xff) / 255, green: Double((v >> 8) & 0xff) / 255, blue: Double(v & 0xff) / 255)
    }
}

/// 앱 댓글 입력창 아래에 펼치는 글자콘 만들기 (글자·배경색·글자색 → 등록)
private struct CommentTxtconPanel: View {
    @ObservedObject var fonts = FontStore.shared
    let model: WebViewModel
    @State private var info: TxtconInfo?
    @State private var failed = false
    @State private var text = ""
    @State private var bg = "3b4890"
    @State private var font = "ffffff"
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if let info {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8).fill(Color(txtconHex: bg))
                            Text(text.isEmpty ? "미리보기" : text)
                                .font(fonts.uiFont(size: 22, weight: .heavy))
                                .foregroundStyle(Color(txtconHex: text.isEmpty ? font : font).opacity(text.isEmpty ? 0.5 : 1))
                                .multilineTextAlignment(.center)
                                .minimumScaleFactor(0.4)
                                .padding(6)
                        }
                        .frame(width: 100, height: 100)
                        VStack(alignment: .leading, spacing: 8) {
                            colorRow("배경색", info.bg, selected: bg) { hex in
                                bg = hex; model.txtconSetColor("bg", hex)
                            }
                            colorRow("글자색", info.font, selected: font) { hex in
                                font = hex; model.txtconSetColor("font", hex)
                            }
                            HStack {
                                TextField("글자콘 내용 입력 (최대 \(info.max)자)", text: $text, axis: .vertical)
                                    .lineLimit(1...3)
                                    .focused($focused)
                                    .submitLabel(.done)
                                    .onChangeCompat(of: text) { _, v in
                                        Task {
                                            let kept = await model.txtconSetText(v)
                                            if kept != v { text = kept }      // 디시가 못 쓰는 글자·글자수는 되돌림
                                        }
                                    }
                                Text("\(text.count)/\(info.max)")
                                    .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    if !info.recent.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                Text("최근").font(fonts.styleFont(.footnote)).foregroundStyle(.secondary)
                                ForEach(info.recent, id: \.self) { r in
                                    Button { text = r } label: {
                                        Text(r).font(fonts.styleFont(.footnote)).lineLimit(1)
                                            .padding(.horizontal, 10).padding(.vertical, 5)
                                            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    Button {
                        sending = true
                        Task {
                            _ = await model.sendCommentTxtcon()
                            sending = false
                        }
                    } label: {
                        Text(sending ? "등록 중…" : "글자콘 등록")
                            .font(fonts.styleFont(.subheadline, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(DCTheme.navy.opacity(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending ? 0.4 : 1), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                }
            } else if failed {
                Text("글자콘을 불러오지 못했어요").font(fonts.styleFont(.subheadline)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(30)
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(30)
            }
        }
        .task {
            guard info == nil else { return }
            if let r = await model.txtconOpen() {
                info = r
                if let b = r.bg.first(where: \.on) ?? r.bg.first { bg = b.hex }
                if let f = r.font.first(where: \.on) ?? r.font.first { font = f.hex }
            } else {
                failed = true
            }
        }
        .onDisappear { model.txtconClose() }
    }

    private func colorRow(_ title: String, _ colors: [TxtconColor], selected: String, pick: @escaping (String) -> Void) -> some View {
        HStack(spacing: 8) {
            Text(title).font(fonts.styleFont(.footnote)).foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            ForEach(colors, id: \.hex) { c in
                Button { pick(c.hex) } label: {
                    Circle().fill(Color(txtconHex: c.hex))
                        .frame(width: 26, height: 26)
                        .overlay(Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 1))
                        .overlay(Circle().stroke(DCTheme.accent, lineWidth: selected == c.hex ? 3 : 0).padding(-3))
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
    }
}


/// 앱 댓글 입력창에 쓰던 글 보관 (다른 앱에 갔다 와서 페이지가 다시 불려와 입력창이 닫혀도 같은 글의 댓글칸을 다시 누르면 이어 쓰게)
@MainActor
enum CommentDraftStore {
    private static let key = "commentDrafts"
    private struct Item: Codable { var key: String; var text: String; var at: Date }

    private static var items: [Item] {
        get {
            guard let d = Profile.defaults.data(forKey: key), let l = try? JSONDecoder().decode([Item].self, from: d) else { return [] }
            return l
        }
        set { Profile.defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func pageKey(_ url: URL?) -> String {
        var c = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        c?.fragment = nil
        return c?.string ?? ""
    }

    static func draftKey(url: URL?, isReply: Bool, replyNick: String) -> String {
        var c = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }
        c?.fragment = nil
        return "\(c?.string ?? "")|\(isReply ? "r" : "c")|\(replyNick)"
    }

    static func save(_ s: CommentComposeSession) { save(key: s.draftKey, text: s.text) }

    static func save(key draftKey: String, text: String) {
        guard !draftKey.isEmpty, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var l = items.filter { $0.key != draftKey }
        l.insert(Item(key: draftKey, text: text, at: Date()), at: 0)
        items = Array(l.prefix(20))
    }

    /// 하루 안에 보관한 글만
    static func text(for key: String) -> String? {
        items.first { $0.key == key && Date().timeIntervalSince($0.at) < 86400 }?.text
    }

    static func remove(_ key: String) {
        guard !key.isEmpty else { return }
        items = items.filter { $0.key != key }
    }
}


/// 댓글 입력칸 (UITextView) — SwiftUI 여러 줄 입력칸은 줄이 늘어나면 하드웨어 키보드 입력이 끊기는 일이 있어 UIKit으로 만듦
/// 2~8줄 높이 안에서 줄이 늘고, 넘치면 칸 안에서 스크롤. 엔터 = 줄바꿈, ⌘엔터 = 등록
private struct CommentTextView: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    @Binding var isFocused: Bool
    @Binding var contentHeight: CGFloat      // 글 전체가 차지하는 높이 (이 칸의 실제 너비로 잰 값)
    let onCommandReturn: () -> Void

    final class TV: UITextView {
        var onCommandReturn: (() -> Void)?
        var onLayout: (() -> Void)?
        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?()      // 너비가 정해지거나 바뀌면 높이를 다시 잼
        }
        override var keyCommands: [UIKeyCommand]? {
            let c = UIKeyCommand(input: "\r", modifierFlags: .command, action: #selector(cmdReturn))
            c.wantsPriorityOverSystemBehavior = true
            return [c]
        }
        @objc private func cmdReturn() { onCommandReturn?() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> TV {
        let v = TV()
        v.delegate = context.coordinator
        v.backgroundColor = .clear
        v.font = .preferredFont(forTextStyle: .body)
        v.textContainerInset = .zero
        v.textContainer.lineFragmentPadding = 0
        v.autocorrectionType = .default
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.onCommandReturn = onCommandReturn
        v.onLayout = { [weak v, weak c = context.coordinator] in if let v { c?.measure(v) } }
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let ph = UILabel()
        ph.text = placeholder
        ph.font = v.font
        ph.textColor = .placeholderText
        ph.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(ph)
        NSLayoutConstraint.activate([ph.topAnchor.constraint(equalTo: v.topAnchor), ph.leadingAnchor.constraint(equalTo: v.leadingAnchor)])
        context.coordinator.placeholderLabel = ph
        return v
    }

    func updateUIView(_ v: TV, context: Context) {
        v.onCommandReturn = onCommandReturn
        if v.text != text && v.markedTextRange == nil { v.text = text }
        context.coordinator.placeholderLabel?.text = placeholder
        context.coordinator.placeholderLabel?.isHidden = !v.text.isEmpty
        if isFocused, !v.isFirstResponder { DispatchQueue.main.async { v.becomeFirstResponder() } }
        if !isFocused, v.isFirstResponder { DispatchQueue.main.async { v.resignFirstResponder() } }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView v: TV, context: Context) -> CGSize? {
        let w = proposal.width ?? 300
        let line = v.font?.lineHeight ?? 20
        let h = v.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        return CGSize(width: w, height: min(max(h, line * 2), line * 8))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: CommentTextView
        weak var placeholderLabel: UILabel?
        init(_ p: CommentTextView) { parent = p }
        /// 실제 너비로 글 높이를 재서 SwiftUI에 알림 (바뀌었을 때만)
        func measure(_ tv: UITextView) {
            guard tv.bounds.width > 1 else { return }
            let h = ceil(tv.sizeThatFits(CGSize(width: tv.bounds.width, height: .greatestFiniteMagnitude)).height)
            if abs(h - parent.contentHeight) > 0.5 {
                DispatchQueue.main.async { [weak self] in self?.parent.contentHeight = h }
            }
        }
        func textViewDidChange(_ tv: UITextView) {
            parent.text = tv.text
            placeholderLabel?.isHidden = !tv.text.isEmpty
            measure(tv)
            tv.invalidateIntrinsicContentSize()
            // 커서가 보이게 (줄이 8줄을 넘으면 칸 안에서 스크롤)
            if let r = tv.selectedTextRange { tv.scrollRectToVisible(tv.caretRect(for: r.end), animated: false) }
        }
        func textViewDidBeginEditing(_ tv: UITextView) { if !parent.isFocused { parent.isFocused = true } }
        func textViewDidEndEditing(_ tv: UITextView) { if parent.isFocused { parent.isFocused = false } }
    }
}
