import SwiftUI
import PhotosUI
import Photos
import UniformTypeIdentifiers
import Combine
import ImageIO
import WebKit

// MARK: - 앱 글쓰기 화면 (공식 앱 스타일)
// 화면은 앱이 그리고, 등록은 뒤에 열린 디시 글쓰기 양식에 채워서 디시가 처리하게 함
// (로그인·보안 토큰·Cloudflare 체크는 디시 웹이 원래대로)

/// 앱 글쓰기 사진 크기 — 디시 글쓰기 '이미지 크기 일괄 설정'과 같은 값 (등록할 때 디시 imgSize 칸에도 넣음)
enum WriteImageSize: String, CaseIterable, Identifiable {
    case original = "ori", w1024 = "1024", w850 = "850", w640 = "640", w480 = "480"
    static let key = "writeImageSize"
    var id: String { rawValue }
    var label: String { self == .original ? "원본 크기" : "가로 \(rawValue)px" }
    /// 사진 위 작은 배지용
    var short: String { self == .original ? "원본" : "\(rawValue)px" }
    /// 클수록 큰 크기 (원본 > 1024 > 850 > 640 > 480) — 사진마다 크기가 다를 때 등록에 넘길 '가장 큰 크기'를 고르는 데 씀
    var rank: Int { self == .original ? Int.max : (Int(rawValue) ?? 0) }
    /// 앱에서 줄일 가로 크기 (원본이면 nil)
    nonisolated var maxWidth: CGFloat? { Double(rawValue).map { CGFloat($0) } }
    static var current: WriteImageSize {
        WriteImageSize(rawValue: Profile.defaults.string(forKey: key) ?? "") ?? .original
    }
}

struct WriteImage: Identifiable {
    var id = UUID()
    /// 지금 등록에 쓰이는 사진 (크기를 바꾸면 originalData에서 다시 만들어 바뀜)
    var data: Data
    var mime: String
    var ext: String
    var preview: UIImage?
    var isAuto = false
    /// 글 수정: 이미 올라가 있는 사진·디시콘·동영상 등 → 디시 편집기의 칸(HTML)을 그대로 다시 넣음
    var rawHTML: String? = nil
    var remoteURL: URL? = nil
    var label: String? = nil
    /// 줄이기 전 원본(고른 그대로). 크기를 줄였다가 다시 키워도 여기서 다시 만들어 화질이 떨어지지 않음.
    /// 예전 임시저장에서 복원한 사진처럼 원본이 없으면 nil (그땐 지금 사진이 기준이라 지금보다 크게는 못 키움)
    var originalData: Data? = nil
    /// 지금 사진을 준비한 크기 (nil이면 알 수 없음: 자짤·예전 임시저장 사진)
    var size: WriteImageSize? = nil
    /// 올리는 중인 영상 (본문의 자리 표시 카드). 끝나면 rawHTML 칸으로 바뀜
    var movie: MovieJob? = nil

    // 임시저장 복원 때도 별도 파일 없이 두 번째 콘까지 표시한다.
    private static let stickerSource = try? NSRegularExpression(
        pattern: #"<img\b(?=[^>]*\bwritten_dccon\b)[^>]*?\ssrc=["']([^"']+)["']"#, options: .caseInsensitive)
    var pairedStickers: (URL, URL)? {
        guard let html = rawHTML, html.contains("written_dccon"), let pattern = Self.stickerSource else { return nil }
        let matches = pattern.matches(in: html, range: NSRange(html.startIndex..., in: html))
        guard matches.count == 2 else { return nil }
        func url(_ match: NSTextCheckingResult) -> URL? {
            guard let range = Range(match.range(at: 1), in: html) else { return nil }
            let src = html[range].replacingOccurrences(of: "&amp;", with: "&")
            guard let url = URL(string: src.hasPrefix("//") ? "https:" + src : src),
                  url.scheme == "https", url.host?.hasSuffix(".dcinside.com") == true else { return nil }
            return url
        }
        guard let first = url(matches[0]), let second = url(matches[1]) else { return nil }
        return (first, second)
    }

    /// 크기를 고를 수 있는 사진인지 — 앱이 가진 사진만 (글 수정으로 불러온 기존 칸·디시콘·동영상·유튜브·투표 제외, 움짤은 그대로 올림)
    var isResizable: Bool { rawHTML == nil && label != "디시콘" && mime != "image/gif" && !data.isEmpty }

    /// 글쓰기 미리보기용 이미지: 움짤(GIF)이면 프레임을 살려 애니메이션 이미지로 반환
    nonisolated static func previewImage(from data: Data, mime: String) -> UIImage {
        if mime == "image/gif", let anim = ImageViewer.decode(data) {
            return anim
        }
        return UIImage(data: data) ?? UIImage()
    }
}

/// 본문 한 칸: 글자 또는 사진 (순서대로 등록됨)
struct WriteBlock: Identifiable {
    let id = UUID()
    /// 글자 칸 내용 (꾸미기 포함)
    var rich: NSAttributedString
    var image: WriteImage?
    /// 글 수정으로 불러온 문단들의 원본 (고치지 않은 줄은 원본 HTML 그대로 올림)
    var originals: [RichOriginal] = []

    init(text: String = "", image: WriteImage? = nil) {
        rich = RichText.plain(text)
        self.image = image
    }

    /// 꾸미기 뺀 글자만
    var text: String {
        get { rich.string }
        set { rich = RichText.plain(newValue) }
    }
}

/// 사진 칸을 끌 때 실어 보내는 값 — 글자(String)로 보내면 내용 칸(TextField)이 받아서 글자로 넣어 버림
/// → 앱 전용 형식으로 보내서 글자 칸은 못 받고, 우리 놓기 자리만 받게 함
nonisolated struct WriteBlockDrag: Codable, Transferable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .dcappWriteBlock)
    }
}

extension UTType {
    nonisolated static let dcappWriteBlock = UTType(exportedAs: "MACHU.DCApp.writeblock")
}

struct WriteHead: Identifiable, Hashable {
    let no: String
    let name: String
    /// 이 말머리를 고르면 본문 빈 칸에 보이는 안내 문구 (글자만, 줄바꿈 포함). 디시에 없으면 빈 문자열
    var guide = ""
    var id: String { no }
}

@MainActor
/// 디시 금지어가 있는 자리: 제목, 또는 글자 칸(블록) 안의 UTF-16 범위
enum BannedWordSpot {
    case title(NSRange)
    case body(UUID, NSRange)
}

/// 금지어 범위를 입력칸에서 선택하고 화면에 보이게 하는 도우미 (제목 UITextField · 본문 UITextView 모두 UITextInput)
enum NativeTextSelect {
    /// 키보드 포커스를 가진 제목 칸(UITextField)
    @MainActor static func focusedTextField() -> UITextField? {
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in scene.windows {
                if let f = firstResponder(in: w) as? UITextField { return f }
            }
        }
        return nil
    }

    @MainActor private static func firstResponder(in v: UIView) -> UIView? {
        if v.isFirstResponder { return v }
        for s in v.subviews {
            if let f = firstResponder(in: s) { return f }
        }
        return nil
    }

    /// UTF-16 범위를 입력칸의 선택으로 (디시 bwFocusWord의 setSelectionRange와 같은 자리)
    @MainActor static func select(_ r: NSRange, in input: UITextInput) {
        guard let start = input.position(from: input.beginningOfDocument, offset: r.location),
              let end = input.position(from: start, offset: r.length),
              let range = input.textRange(from: start, to: end) else { return }
        input.selectedTextRange = range
    }

    /// 선택한 자리가 글쓰기 화면의 바깥 스크롤 안에서 보이도록 스크롤 (위·아래 여유를 줘서 키보드 뒤로 숨지 않게)
    @MainActor static func revealSelection(in view: UIView) {
        guard let input = view as? UITextInput, let range = input.selectedTextRange else { return }
        let caret = input.firstRect(for: range)
        guard !caret.isNull, !caret.isEmpty else { return }
        var v: UIView? = view.superview
        while let s = v, !(s is UIScrollView) { v = s.superview }
        guard let sv = v as? UIScrollView else { return }
        let rect = view.convert(caret, to: sv).insetBy(dx: -8, dy: -120)
        sv.scrollRectToVisible(rect, animated: true)
    }
}

/// 클립보드(UIPasteboard) 이미지·텍스트 추출 도우미 (⌘V · 길게 눌러 '붙여넣기' 공통)
enum PasteboardImageReader {
    enum RawPiece: Sendable {
        case text(String)
        case imageData(Data)
    }

    /// 움짤(GIF) 원본 보존을 최우선으로 두고 PNG · JPEG · WebP · HEIC 순으로 원본 바이트를 읽음
    nonisolated static let preferredImageTypes: [String] = [
        UTType.gif.identifier,
        "com.compuserve.gif",
        UTType.png.identifier,
        UTType.jpeg.identifier,
        UTType.webP.identifier,
        "org.webmproject.webp",
        UTType.heic.identifier,
        UTType.heif.identifier,
        UTType.tiff.identifier,
        UTType.bmp.identifier,
        UTType.image.identifier,
    ]

    nonisolated private static let textTypes: [String] = [
        UTType.utf8PlainText.identifier,
        UTType.plainText.identifier,
        "public.text",
    ]

    /// 실제 데이터를 읽지 않고(붙여넣기 배너 유발 없이) 클립보드에 붙여넣을 이미지가 있는지 확인
    @MainActor static func hasImage(_ pb: UIPasteboard = .general) -> Bool {
        if pb.hasImages { return true }
        if pb.contains(pasteboardTypes: preferredImageTypes) { return true }
        return pb.itemProviders.contains { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }
    }

    /// paste(_:) 호출 시점에 동기 항목은 즉시 스냅샷하고, 지연 제공(NSItemProvider) 항목은 비동기로 읽어 순서대로 반환
    @MainActor static func extract(from pb: UIPasteboard = .general) async -> [RawPiece] {
        let providers = pb.itemProviders
        let count = max(pb.numberOfItems, providers.count)
        guard count > 0 else {
            if let imgs = pb.images, !imgs.isEmpty {
                return imgs.compactMap { $0.pngData() ?? $0.jpegData(compressionQuality: 0.95) }.map(RawPiece.imageData)
            }
            return []
        }

        struct ItemSnapshot {
            let syncImage: Data?
            let syncText: String?
            let provider: NSItemProvider?
        }

        var snapshots: [ItemSnapshot] = []
        snapshots.reserveCapacity(count)
        for i in 0..<count {
            let set = IndexSet(integer: i)
            var foundData: Data?
            if i < pb.numberOfItems {
                for t in preferredImageTypes {
                    if let d = pb.data(forPasteboardType: t, inItemSet: set)?.first, !d.isEmpty {
                        foundData = d
                        break
                    }
                }
            }
            var foundText: String?
            if i < pb.numberOfItems {
                for t in textTypes {
                    if let val = pb.values(forPasteboardType: t, inItemSet: set)?.first {
                        if let s = val as? String, !s.isEmpty { foundText = s; break }
                        if let d = val as? Data, let s = String(data: d, encoding: .utf8), !s.isEmpty { foundText = s; break }
                    }
                }
            }
            let prov = i < providers.count ? providers[i] : nil
            snapshots.append(ItemSnapshot(syncImage: foundData, syncText: foundText, provider: prov))
        }

        var out: [RawPiece] = []
        for snap in snapshots {
            var imgData = snap.syncImage
            if imgData == nil, let prov = snap.provider, prov.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                imgData = await loadImageData(from: prov)
            }
            var text = snap.syncText
            if text == nil, let prov = snap.provider, prov.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                text = await loadText(from: prov)
            }
            if let imgData, !imgData.isEmpty {
                // 같은 항목에 이미지와 일반 텍스트가 함께 있을 때: Safari '이미지 복사'가 덧붙이는 이미지 URL·파일명은 건너뛰고 실제 문장만 함께 넣음
                if let text, !isRedundantImageCompanionText(text) {
                    out.append(.text(text))
                }
                out.append(.imageData(imgData))
            } else if let text, !text.isEmpty {
                out.append(.text(text))
            }
        }

        if !out.contains(where: { if case .imageData = $0 { return true } else { return false } }),
           let imgs = pb.images, !imgs.isEmpty {
            for img in imgs {
                if let d = img.pngData() ?? img.jpegData(compressionQuality: 0.95) {
                    out.append(.imageData(d))
                }
            }
        }
        return out
    }

    nonisolated private static func isRedundantImageCompanionText(_ raw: String) -> Bool {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return true }
        if !s.contains(where: \.isWhitespace), let u = URL(string: s), let scheme = u.scheme?.lowercased(),
           ["http", "https", "file", "data", "blob"].contains(scheme) {
            return true
        }
        if !s.contains("\n"),
           s.range(of: #"^[^/\\:\n]{1,120}\.(jpg|jpeg|png|gif|webp|heic|heif|tif|tiff|bmp)$"#,
                   options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    nonisolated private static func loadImageData(from provider: NSItemProvider) async -> Data? {
        let registered = provider.registeredTypeIdentifiers
        var candidates: [String] = []
        for pref in preferredImageTypes where registered.contains(pref) || provider.hasItemConformingToTypeIdentifier(pref) {
            if !candidates.contains(pref) { candidates.append(pref) }
        }
        for reg in registered where !candidates.contains(reg) {
            if UTType(reg)?.conforms(to: .image) == true { candidates.append(reg) }
        }
        for typeID in candidates {
            if let d = await loadDataRepresentation(provider, typeIdentifier: typeID), !d.isEmpty {
                return d
            }
        }
        if provider.canLoadObject(ofClass: UIImage.self), let img = await loadUIImage(provider) {
            return img.pngData() ?? img.jpegData(compressionQuality: 0.95)
        }
        return nil
    }

    nonisolated private static func loadText(from provider: NSItemProvider) async -> String? {
        for t in textTypes where provider.hasItemConformingToTypeIdentifier(t) {
            if let d = await loadDataRepresentation(provider, typeIdentifier: t),
               let s = String(data: d, encoding: .utf8), !s.isEmpty {
                return s
            }
        }
        return nil
    }

    nonisolated private static func loadDataRepresentation(_ provider: NSItemProvider, typeIdentifier: String) async -> Data? {
        await withCheckedContinuation { cont in
            _ = provider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
                cont.resume(returning: data)
            }
        }
    }

    nonisolated private static func loadUIImage(_ provider: NSItemProvider) async -> UIImage? {
        await withCheckedContinuation { cont in
            _ = provider.loadObject(ofClass: UIImage.self) { obj, _ in
                cont.resume(returning: obj as? UIImage)
            }
        }
    }
}

final class NativeWriteSession: ObservableObject {
    let galleryID: String
    @Published var galleryName = ""
    @Published var title = ""
    /// 본문: 글자 칸과 사진 칸을 순서대로 (사진은 길게 눌러 끌어서 옮김)
    @Published var blocks: [WriteBlock] = [WriteBlock()]
    /// 영상이 끝나면 이어서 등록
    @Published var submitAfterMovies = false
    @Published var heads: [WriteHead] = []
    @Published var head = ""
    /// 디시 기본 안내 문구 (#placeholder0): 고른 말머리에 안내가 없을 때 씀
    @Published var defaultGuide = ""
    /// 본문 빈 칸에 지금 보일 안내 문구: 고른 말머리의 안내 → 없으면 기본 안내 → 그것도 없으면 "내용"
    var guideText: String {
        if let h = heads.first(where: { $0.no == head }), !h.guide.isEmpty { return h.guide }
        return defaultGuide.isEmpty ? "내용" : defaultGuide
    }
    @Published var isAnon = false
    @Published var nickname = AnonNickname()
    @Published var pw = ""
    @Published var hasCaptcha = false
    @Published var captchaImage: UIImage?
    @Published var captcha = ""
    /// 글쓰기 코드 입력칸 안내문에서 읽은 서버 기준 글자 수
    var captchaExpectedLength: Int?
    /// 등록을 눌렀는데 보안 문자를 요구해 OCR로 채운 뒤 자동으로 다시 등록할지 (한 번만)
    var autoSubmitAfterCaptcha = false
    var autoCaptchaTried = false
    @Published var loaded = false
    /// 디시 글쓰기 양식(유동 여부·닉네임·말머리·코드칸)을 읽기 시작했는지 — 화면은 페이지 로딩 전에 먼저 뜨고, 양식은 로딩이 끝난 뒤 읽음
    var infoRequested = false
    /// 처음 열 때 하는 일(양식 읽기·자짤·글 수정 불러오기)을 끝냈는지 — 웹 프로세스가 그 도중에 종료됐는지 가르는 데 씀
    var startDone = false
    /// 임시저장·이어쓰기로 채워서 시작했는지 (자짤 자동 첨부를 건너뜀)
    var restoredFromDraft = false
    /// 글 수정 화면이면 수정하는 글의 주소 (분할 화면에서 수정이 끝나면 그 글을 다시 보여 주기 위해)
    var modifyPostURL: URL?
    @Published var submitting = false
    /// 등록을 시작할 때마다 바뀜 — 재시도 때 앞선 등록의 늦은 타이머가 '등록 중'을 풀지 않게
    var submitToken = UUID()
    /// 디시 화면을 보여주는 중 (Cloudflare 체크, 또는 동영상·디시콘 등 디시 기능 쓰는 중)
    @Published var showingWeb = false
    /// PC 글쓰기(실험): 채운 PC 화면에서 사용자가 직접 등록하는 중 / '등록'을 눌렀는지
    @Published var manualPC = false
    var manualClicked = false
    /// PC 글쓰기: '사진 1/3 올리는 중…'
    @Published var uploadStatus: String?
    /// 등록을 눌렀는데 화면이 안 넘어가 디시 화면 전체를 다시 보인 상태 (이때만 위에 '앱 화면으로')
    @Published var manualRevealed = false
    /// 디시 화면에서 쓰는 중인 기능 이름 (nil이면 Cloudflare 체크)
    @Published var webFeature: String?

    /// 퀵 글쓰기: 글쓰기 화면을 띄우지 않고 바로 등록 중. 막히는 게 생기면 false로 바꿔 글쓰기 화면을 보여 줌
    @Published var quick = false
    /// 퀵 글쓰기가 끝나면 돌아갈 목록 주소
    var quickListURL: URL?
    /// 나가는 중: 뒤의 디시 웹뷰가 목록으로 넘어갈 때까지 가림막을 덮어 둠 (글쓰기 페이지가 잠깐 비치는 것 방지)
    @Published var closing = false
    @Published var confirmDiscardAfterSaveFailure = false

    // 글자 꾸미기
    /// 지금 커서 자리의 꾸미기 상태 (도구줄 버튼 표시용)
    @Published var format = RichFormat()
    /// 글자 칸을 편집 중인지 (키보드 내리기 버튼 표시용)
    @Published var editingRich = false
    /// 이 칸에 커서를 넣어 달라는 요청
    @Published var focusRequest: UUID?
    /// focusRequest 시 커서를 놓을 UTF-16 위치 (nil이면 칸 맨 끝)
    var focusOffset: Int?
    /// 안내 토스트 전달 (클립보드 이미지 붙여넣기 실패 등)
    var onToast: ((String) -> Void)?
    /// 클립보드 이미지를 준비하는 중일 때 표시 문구
    @Published var pasteLoadingText: String?
    var activeBlockID: UUID?
    private var textViews: [UUID: WeakTextView] = [:]
    private struct WeakTextView { weak var view: UITextView? }

    /// 디시 금지어 위치 표시 요청 (바뀔 때마다 bannedTick이 올라가 화면이 그 자리를 선택함)
    var bannedSpot: BannedWordSpot?
    @Published var bannedTick = 0

    /// 디시 금지어 위치: 제목 → 본문 글자 칸 순(디시 웹 bwFocusWord와 같은 순서)으로 처음 나오는 곳. 없으면 nil
    /// 완전 일치로 먼저 찾고, 없으면 구두점·공백이 끼어든 변형('금,지어' 등)까지 탐색
    func locateBannedWord(_ word: String) -> BannedWordSpot? {
        // 디시가 주는 단어의 역슬래시 이스케이프는 떼고 찾음 (디시 bwFocusWord와 같은 처리)
        let w = word.replacingOccurrences(of: "\\", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !w.isEmpty else { return nil }
        let fallbackRegex = Self.punctuationTolerantRegex(for: w)

        func find(in text: String) -> NSRange? {
            let ns = text as NSString
            let exact = ns.range(of: w, options: .caseInsensitive)
            if exact.location != NSNotFound { return exact }
            if let regex = fallbackRegex,
               let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
                return match.range
            }
            return nil
        }

        if let r = find(in: title) { return .title(r) }
        for b in blocks where b.image == nil {
            if let r = find(in: b.rich.string) { return .body(b.id, r) }
        }
        return nil
    }

    private static func punctuationTolerantRegex(for word: String) -> NSRegularExpression? {
        let chars = word.filter { $0.isLetter || $0.isNumber }
        guard chars.count >= 2 else { return nil }
        let pattern = chars.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "[^\\p{L}\\p{N}]*")
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    /// 금지어 자리를 찾아 선택 요청을 올림. 찾았으면 true
    func showBannedWord(_ word: String) -> Bool {
        guard let spot = locateBannedWord(word) else { return false }
        bannedSpot = spot
        bannedTick += 1
        return true
    }

    /// 화면에 붙어 있는 글자 칸 (선택·포커스용)
    func registeredTextView(of id: UUID) -> UITextView? {
        guard let tv = textViews[id]?.view, tv.window != nil else { return nil }
        return tv
    }

    func register(_ tv: UITextView, for id: UUID) { textViews[id] = WeakTextView(view: tv) }
    private var activeTextView: UITextView? {
        guard let id = activeBlockID, let tv = textViews[id]?.view, tv.window != nil else { return nil }
        return tv
    }

    func rich(of id: UUID) -> NSAttributedString { blocks.first { $0.id == id }?.rich ?? NSAttributedString() }
    func setRich(_ r: NSAttributedString, of id: UUID) {
        guard let i = blocks.firstIndex(where: { $0.id == id }) else { return }
        blocks[i].rich = r
    }

    func refreshFormat(from tv: UITextView) {
        let r = tv.selectedRange
        let a: [NSAttributedString.Key: Any]
        if r.length > 0, r.location < tv.attributedText.length {
            a = tv.attributedText.attributes(at: r.location, effectiveRange: nil)
        } else {
            a = tv.typingAttributes
        }
        let f = RichText.format(from: a)
        if f != format { format = f }
    }

    /// 꾸미기 바꾸기: 고른 글자가 있으면 그 글자에, 없으면 앞으로 칠 글자에
    func applyFormat(_ change: (inout RichFormat) -> Void) {
        var target = format
        change(&target)
        guard let tv = activeTextView else { format = target; return }
        let r = tv.selectedRange
        if r.length > 0, r.location + r.length <= tv.textStorage.length {
            let coord = tv.delegate as? RichTextView.Coordinator
            coord?.isUpdating = true
            let snapshot = NSAttributedString(attributedString: tv.textStorage)
            var updates: [(NSRange, [NSAttributedString.Key: Any])] = []
            snapshot.enumerateAttributes(in: r) { a, run, _ in
                var f = RichText.format(from: a)
                change(&f)
                updates.append((run, RichText.attributes(for: f)))
            }
            tv.textStorage.beginEditing()
            for (run, attrs) in updates {
                tv.textStorage.setAttributes(attrs, range: run)
            }
            tv.textStorage.endEditing()
            if tv.selectedRange != r { tv.selectedRange = r }
            // 글자 칸이 실제로 가진 값과 Coordinator.synced를 동일 객체로 맞춰 updateUIView 재적용/레이아웃 루프를 차단
            let synced = tv.attributedText ?? NSAttributedString()
            coord?.synced = synced
            coord?.isUpdating = false
            if let id = activeBlockID { setRich(synced, of: id) }
        }
        tv.typingAttributes = RichText.attributes(for: target)
        format = target
    }

    /// 글자 크기 창을 닫은 뒤 본문에 커서를 넣음 (숫자 칸에 커서를 넘기느라 풀렸거나, 본문에 커서를 두기 전에 크기를 고른 경우).
    /// 커서가 들어갈 때 iOS가 앞으로 칠 글자 모양을 앞 글자에 맞추므로, 고른 모양을 다시 지정
    func restoreBodyCursor(_ chosen: RichFormat) {
        let last = blocks.last { $0.image == nil }.flatMap { registeredTextView(of: $0.id) }
        guard let tv = activeTextView ?? last, !tv.isFirstResponder else { return }
        tv.becomeFirstResponder()
        tv.typingAttributes = RichText.attributes(for: chosen)
        format = chosen
    }

    /// 첫 글자 칸에 커서
    func focusFirstText() {
        if let b = blocks.first(where: { $0.image == nil }) { focusRequest = b.id }
    }
    /// 글자 칸의 키보드를 내림 (제목으로 옮길 때)
    func resignActiveText() { activeTextView?.resignFirstResponder() }
    /// 지금 편집 중인 글자 칸에 커서를 다시 확실히 넣음 (제목 포커스를 풀다가 키보드가 같이 내려간 경우 대비)
    func refocusActiveText() { activeTextView?.becomeFirstResponder() }

    init(galleryID: String) { self.galleryID = galleryID }

    /// 글자만 이어 붙인 내용 (임시저장·자동 저장용)
    var body: String {
        get { blocks.filter { $0.image == nil && !$0.text.isEmpty }.map(\.text).joined(separator: "\n") }
        set { blocks = blocks.filter { $0.image != nil } + [WriteBlock(text: newValue)]; normalize() }
    }
    var images: [WriteImage] { blocks.compactMap(\.image) }
    /// 새로 올릴 사진이 있는지 (수정할 때 원래 있던 사진은 빼고)
    var hasNewImages: Bool { images.contains { $0.rawHTML == nil } }
    /// 직접 넣은 사진이 있는지 (자짤 빼고) — 이것만 있어도 임시저장할 거리로 봄
    var hasUserImages: Bool { images.contains { $0.rawHTML == nil && !$0.isAuto } }

    /// 본문 끝에 남아 있는 꼬릿말 줄('-내용', 설정에 있는 꼬릿말 중 하나)을 지움.
    /// 꼬릿말은 등록할 때 이 계정·갤러리 규칙에 맞는 것만 새로 붙으므로, 다른 갤러리에서 쓴 글(수정·임시저장)의 옛 꼬릿말이 '-내용'으로 남지 않게.
    /// 디시가 이모지를 지우고 저장하는 경우('-🍎' → '-')도 같은 꼬릿말로 봄
    func stripKnownFooter() {
        let footers = FooterStore.shared.rules
            .map { FooterFormat.plain(FooterStore.clean($0.text)) }
            .filter { $0.count > 1 }
        guard !footers.isEmpty, let i = blocks.lastIndex(where: { $0.image == nil }) else { return }
        let m = NSMutableAttributedString(attributedString: blocks[i].rich)
        let ns = m.string as NSString
        // 끝에서부터 공백을 건너뛰고, 마지막 줄의 범위를 찾음
        var end = ns.length
        while end > 0, let u = UnicodeScalar(ns.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(u) { end -= 1 }
        guard end > 0 else { return }
        var start = end
        while start > 0, ns.character(at: start - 1) != 10 { start -= 1 }
        let line = ns.substring(with: NSRange(location: start, length: end - start)).trimmingCharacters(in: .whitespaces)
        let lineBare = FooterFormat.withoutEmoji(line)
        let isFooter = footers.contains { f in
            line == f || (FooterFormat.withoutEmoji(f) != f && lineBare == FooterFormat.withoutEmoji(f))
        }
        guard isFooter else { return }
        m.deleteCharacters(in: NSRange(location: start, length: ns.length - start))
        // 꼬릿말 앞에 띄워 둔 빈 줄·공백도 정리
        while let last = m.string.last, last.isWhitespace || last.isNewline {
            m.deleteCharacters(in: NSRange(location: m.length - 1, length: 1))
        }
        blocks[i].rich = m
    }

    /// 다른 갤러리 글을 불러올 때 사진을 새로 받아 오는 중인 개수 (다 받기 전에는 등록하지 않음)
    var convertingPhotos = 0

    /// 이미 올라가 있던 사진 칸을 앱이 가진 사진(등록할 때 이 갤러리에 새로 올림)으로 바꿈
    func replaceImage(id: UUID, with new: WriteImage) {
        guard let i = blocks.firstIndex(where: { $0.image?.id == id }) else { return }
        blocks[i].image = new
    }

    func setPreview(_ img: UIImage, for imageID: UUID) {
        guard let i = blocks.firstIndex(where: { $0.image?.id == imageID }) else { return }
        blocks[i].image?.preview = img
    }

    /// 사진 크기 바꾸기 요청 표 — 같은 사진을 연달아 바꾸면 마지막 요청 결과만 반영하려고
    var resizeTickets: [UUID: UUID] = [:]

    func image(_ id: UUID) -> WriteImage? { images.first { $0.id == id } }

    /// 다시 준비한 사진을 반영 (처음 바꿀 때 지금 사진을 원본으로 남겨 둠 → 이후 몇 번을 바꿔도 같은 원본에서 만듦)
    func applyPrepared(_ p: (data: Data, mime: String, ext: String), size: WriteImageSize, to id: UUID) {
        guard let i = blocks.firstIndex(where: { $0.image?.id == id }), var img = blocks[i].image else { return }
        if img.originalData == nil { img.originalData = img.data }
        img.data = p.data
        img.mime = p.mime
        img.ext = p.ext
        img.size = size
        img.preview = UIImage(data: p.data) ?? img.preview
        blocks[i].image = img
    }


    /// 원본 이미지 바이트를 글쓰기 사진 파이프라인(용량/리사이즈/GIF 애니메이션 보존/미리보기)으로 변환
    nonisolated static func prepareWriteImage(from raw: Data, size: WriteImageSize) -> WriteImage? {
        let maxWidth = size.maxWidth
        // 원본 크기 설정일 때 알파 채널이 있는 WebP/TIFF 등은 PNG로 먼저 변환해 투명 배경이 검게 변하지 않게 보존
        var input = raw
        let isGIF = raw.starts(with: [0x47, 0x49, 0x46])
        let isJPEG = raw.starts(with: [0xFF, 0xD8, 0xFF])
        let isPNG = raw.starts(with: [0x89, 0x50, 0x4E, 0x47])
        if !isGIF && !isJPEG && !isPNG, maxWidth == nil,
           let src = CGImageSourceCreateWithData(raw as CFData, nil),
           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil),
           [.first, .last, .premultipliedFirst, .premultipliedLast].contains(cg.alphaInfo),
           let png = UIImage(data: raw)?.pngData() ?? UIImage(cgImage: cg).pngData() {
            input = png
        }
        if let p = AutoImageStore.prepareForUpload(input, maxWidth: maxWidth) {
            let preview = WriteImage.previewImage(from: p.data, mime: p.mime)
            return WriteImage(data: p.data, mime: p.mime, ext: p.ext, preview: preview, originalData: raw, size: size)
        }
        // UIImage(data:)가 바로 열지 못하는 드문 포맷 폴백 (ImageIO 썸네일 디코딩)
        guard let src = CGImageSourceCreateWithData(raw as CFData, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary),
              let jpg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.95),
              let p = AutoImageStore.prepareForUpload(jpg, maxWidth: maxWidth) else { return nil }
        return WriteImage(data: p.data, mime: p.mime, ext: p.ext,
                          preview: WriteImage.previewImage(from: p.data, mime: p.mime),
                          originalData: jpg, size: size)
    }

    /// 본문 UITextView에서 붙여넣기(⌘V · 메뉴) 실행 시 클립보드 이미지가 있으면 현재 커서 위치에 삽입. 텍스트 전용이면 false 반환
    func pasteFromClipboard(in tv: UITextView, blockID: UUID) -> Bool {
        let pb = UIPasteboard.general
        guard PasteboardImageReader.hasImage(pb) else { return false }
        if tv.markedTextRange != nil { tv.unmarkText() }
        let live = tv.attributedText ?? NSAttributedString()
        (tv.delegate as? RichTextView.Coordinator)?.synced = live
        setRich(live, of: blockID)
        let capturedRange = tv.selectedRange
        let capturedFormat = RichText.format(from: tv.typingAttributes)

        Task { @MainActor [weak self] in
            guard let self, !self.submitting, !self.closing else { return }
            let spinnerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { self?.pasteLoadingText = "클립보드 이미지 붙여넣는 중…" }
            }
            defer {
                spinnerTask.cancel()
                self.pasteLoadingText = nil
            }

            let rawPieces = await PasteboardImageReader.extract(from: pb)
            let size = WriteImageSize.current
            enum ReadyPiece {
                case text(String)
                case image(WriteImage)
            }
            var ready: [ReadyPiece] = []
            var imageAttempts = 0
            var failedImages = 0
            for piece in rawPieces {
                switch piece {
                case .text(let s):
                    ready.append(.text(s))
                case .imageData(let raw):
                    imageAttempts += 1
                    if let img = await Task.detached(priority: .userInitiated, operation: {
                        Self.prepareWriteImage(from: raw, size: size)
                    }).value {
                        ready.append(.image(img))
                    } else {
                        failedImages += 1
                    }
                }
            }

            guard !self.submitting, !self.closing else { return }
            if ready.isEmpty {
                if imageAttempts > 0 { self.onToast?("클립보드의 이미지를 불러오지 못했어요") }
                return
            }
            if failedImages > 0 {
                self.onToast?("이미지 \(failedImages)장을 불러오지 못했어요")
            }

            // 비동기 준비 동안 같은 칸에 계속 입력했을 수 있으므로 현재 활성 입력칸 상태를 우선 반영
            var targetID = blockID
            var targetRange = capturedRange
            if let liveTV = self.registeredTextView(of: blockID) {
                if liveTV.markedTextRange != nil { liveTV.unmarkText() }
                let now = liveTV.attributedText ?? NSAttributedString()
                (liveTV.delegate as? RichTextView.Coordinator)?.synced = now
                self.setRich(now, of: blockID)
                if liveTV.isFirstResponder { targetRange = liveTV.selectedRange }
            } else if let active = self.activeBlockID, let liveTV = self.registeredTextView(of: active) {
                targetID = active
                if liveTV.markedTextRange != nil { liveTV.unmarkText() }
                let now = liveTV.attributedText ?? NSAttributedString()
                (liveTV.delegate as? RichTextView.Coordinator)?.synced = now
                self.setRich(now, of: active)
                targetRange = liveTV.selectedRange
            }

            let hasReadyImage = ready.contains { if case .image = $0 { return true } else { return false } }
            if !hasReadyImage {
                // 이미지 디코딩은 모두 실패했으나 텍스트가 함께 있던 경우 텍스트만 커서 자리에 삽입
                let combined = ready.compactMap { if case .text(let t) = $0 { return t } else { return nil } }
                    .joined(separator: "\n")
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                self.insertPlainText(combined, into: targetID, range: targetRange, format: capturedFormat)
                return
            }

            withAnimation(.easeOut(duration: 0.18)) {
                self.insertPastedPieces(ready.map {
                    switch $0 {
                    case .text(let s): return .text(s)
                    case .image(let img): return .image(img)
                    }
                }, into: targetID, range: targetRange, format: capturedFormat)
            }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        return true
    }

    private enum PreparedPastePiece {
        case text(String)
        case image(WriteImage)
    }

    private func insertPlainText(_ text: String, into blockID: UUID, range: NSRange, format: RichFormat) {
        guard !text.isEmpty,
              let idx = blocks.firstIndex(where: { $0.id == blockID && $0.image == nil }) ?? blocks.lastIndex(where: { $0.image == nil }) else { return }
        let current = blocks[idx].rich
        let ns = current.string as NSString
        let loc = min(max(0, range.location), ns.length)
        let len = min(max(0, range.length), ns.length - loc)
        let safe = ns.length > 0 ? ns.rangeOfComposedCharacterSequences(for: NSRange(location: loc, length: len)) : NSRange(location: 0, length: 0)
        let m = NSMutableAttributedString(attributedString: current)
        let inserted = NSAttributedString(string: text, attributes: RichText.attributes(for: format))
        m.replaceCharacters(in: safe, with: inserted)
        let result = NSAttributedString(attributedString: m)
        blocks[idx].rich = result
        self.format = format
        focusOffset = safe.location + inserted.length
        focusRequest = blocks[idx].id
    }

    /// 커서 위치를 기준으로 앞 글자 칸 · 붙여넣은 텍스트/사진 칸들 · 뒷 글자 칸으로 나누어 삽입하고 커서를 사진 바로 뒤로 이동
    private func insertPastedPieces(_ pieces: [PreparedPastePiece], into blockID: UUID, range: NSRange, format: RichFormat) {
        guard let idx = blocks.firstIndex(where: { $0.id == blockID && $0.image == nil }) ?? blocks.lastIndex(where: { $0.image == nil }) else {
            let imgs = pieces.compactMap { if case .image(let img) = $0 { return img } else { return nil } }
            addImages(imgs)
            return
        }
        let existingBlock = blocks[idx]
        let current = existingBlock.rich
        let ns = current.string as NSString
        let loc = min(max(0, range.location), ns.length)
        let len = min(max(0, range.length), ns.length - loc)
        let safe = ns.length > 0
            ? ns.rangeOfComposedCharacterSequences(for: NSRange(location: loc, length: len))
            : NSRange(location: 0, length: 0)

        var before = current.attributedSubstring(from: NSRange(location: 0, length: safe.location))
        var after = current.attributedSubstring(from: NSRange(location: NSMaxRange(safe), length: ns.length - NSMaxRange(safe)))
        // 줄바꿈 직후 새 줄에서 붙여넣은 경우 사진 칸 위·아래로 불필요한 빈 줄 하나가 더 생기지 않게 다듬음 (두 번 이상 띄운 빈 줄은 유지)
        if before.string.hasSuffix("\n") {
            before = before.attributedSubstring(from: NSRange(location: 0, length: before.length - 1))
        }
        if after.string.hasPrefix("\n") {
            after = after.attributedSubstring(from: NSRange(location: 1, length: after.length - 1))
        }

        let attrs = RichText.attributes(for: format)
        let pending = NSMutableAttributedString(attributedString: before)
        var keptOriginals = (after.length == 0 && safe.length == 0) ? existingBlock.originals : []
        var replacement: [WriteBlock] = []
        var lastImageBlockID: UUID?

        for piece in pieces {
            switch piece {
            case .text(let raw):
                let clean = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                guard !clean.isEmpty else { continue }
                if pending.length > 0, !pending.string.hasSuffix("\n"), !clean.hasPrefix("\n") {
                    pending.append(NSAttributedString(string: "\n", attributes: attrs))
                }
                pending.append(NSAttributedString(string: clean, attributes: attrs))
            case .image(let img):
                if pending.length > 0 {
                    var tb = WriteBlock()
                    tb.rich = NSAttributedString(attributedString: pending)
                    tb.originals = keptOriginals
                    keptOriginals = []
                    replacement.append(tb)
                    pending.setAttributedString(NSAttributedString())
                }
                let ib = WriteBlock(image: img)
                lastImageBlockID = ib.id
                replacement.append(ib)
            }
        }

        let cursorInTail = pending.length
        if after.length > 0 {
            if pending.length > 0, !pending.string.hasSuffix("\n") {
                pending.append(NSAttributedString(string: "\n", attributes: attrs))
            }
            pending.append(after)
        }
        var tailBlock = WriteBlock()
        tailBlock.rich = NSAttributedString(attributedString: pending)
        if replacement.isEmpty { tailBlock.originals = keptOriginals }
        replacement.append(tailBlock)

        blocks.replaceSubrange(idx...idx, with: replacement)
        normalize()

        self.format = format
        // 마지막으로 들어간 사진 바로 다음 글자 칸의 시작 위치(또는 뒤따라 붙은 텍스트 끝)에 커서 복원
        if let lastImgID = lastImageBlockID,
           let imgIdx = blocks.firstIndex(where: { $0.id == lastImgID }),
           let nextText = blocks[(imgIdx + 1)...].first(where: { $0.image == nil }) {
            focusOffset = min(cursorInTail, nextText.rich.length)
            focusRequest = nextText.id
        } else if let lastText = blocks.last(where: { $0.image == nil }) {
            focusOffset = lastText.rich.length
            focusRequest = lastText.id
        }
    }

    /// 사진 넣기: 맨 위(자짤) 또는 글 끝 (사진 뒤에 이어 쓸 글자 칸을 하나 둠)
    func addImages(_ imgs: [WriteImage], atTop: Bool = false) {
        let new = imgs.map { WriteBlock(image: $0) }
        if atTop {
            blocks.insert(contentsOf: new, at: 0)
        } else if let last = blocks.last, last.image == nil, last.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.insert(contentsOf: new, at: blocks.count - 1)
        } else {
            blocks.append(contentsOf: new)
        }
        normalize()
    }

    func removeBlock(_ id: UUID) {
        blocks.removeAll { $0.id == id }
        normalize()
    }

    /// 사진 칸을 다른 칸 앞으로 (target이 nil이면 맨 끝으로)
    func move(_ id: UUID, before target: UUID?) {
        guard id != target, let from = blocks.firstIndex(where: { $0.id == id }) else { return }
        let b = blocks.remove(at: from)
        if let target, let to = blocks.firstIndex(where: { $0.id == target }) {
            blocks.insert(b, at: to)
        } else {
            blocks.append(b)
        }
        normalize()
    }

    /// 빈 글자 칸 정리 + 붙어 있는 글자 칸 합치기 + 맨 끝엔 항상 글자 칸
    func normalize() {
        var out: [WriteBlock] = []
        for b in blocks {
            if b.image == nil, let last = out.last, last.image == nil {
                if !b.text.isEmpty {
                    out[out.count - 1].originals += b.originals
                    if last.text.isEmpty {
                        out[out.count - 1].rich = b.rich
                    } else {
                        let m = NSMutableAttributedString(attributedString: last.rich)
                        m.append(RichText.plain("\n"))
                        m.append(b.rich)
                        out[out.count - 1].rich = m
                    }
                }
                continue
            }
            out.append(b)
        }
        // 사진 사이에 낀 빈 글자 칸은 빼기 (맨 끝 칸은 남김)
        out = out.enumerated().filter { i, b in
            !(b.image == nil && b.text.isEmpty && i != out.count - 1)
        }.map(\.element)
        if out.last?.image != nil || out.isEmpty { out.append(WriteBlock()) }
        if out.map(\.id) != blocks.map(\.id) || zip(out, blocks).contains(where: { !$0.rich.isEqual(to: $1.rich) }) { blocks = out }
    }

    var hasText: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 임시저장용: 본문을 칸 순서대로 (사진은 파일로 저장해 두고 이름만)
    /// 올리는 중이거나 실패한 영상 카드
    var movieJobs: [MovieJob] { blocks.compactMap { $0.image?.movie } }
    /// 본문에 든 영상 수 (올리는 중 포함, 디시는 3개까지)
    var movieCount: Int { blocks.filter { $0.image?.movie != nil || $0.image?.rawHTML?.contains("board/movie/movie") == true || $0.image?.rawHTML?.contains("data-movie") == true }.count }

    func draftParts() throws -> [DraftPart] {
        try blocks.compactMap { b -> DraftPart? in
            if b.image?.movie != nil { return nil }      // 올리는 중인 영상은 임시저장에 남지 않음
            guard let img = b.image else { return b.text.isEmpty ? nil : DraftPart(text: b.text, runs: RichText.draftRuns(b.rich), originals: b.originals.isEmpty ? nil : b.originals) }
            if let raw = img.rawHTML {
                return DraftPart(rawHTML: raw, remoteURL: img.remoteURL, label: img.label)
            }
            guard let name = DraftImageStore.store(id: img.id, data: img.data, ext: img.ext) else { throw CocoaError(.fileWriteUnknown) }
            // 원본이 줄인 사진과 다를 때만 따로 남김 (이어 쓸 때도 크기를 키웠다 줄였다 해도 화질이 안 떨어지게)
            var origName: String?
            if let o = img.originalData, o != img.data {
                origName = DraftImageStore.store(id: img.id, data: o, ext: "orig")
                guard origName != nil else { throw CocoaError(.fileWriteUnknown) }
            }
            return DraftPart(file: name, mime: img.mime, ext: img.ext, isAuto: img.isAuto ? true : nil,
                             origFile: origName, size: img.size?.rawValue)
        }
    }

    /// 글자 꾸밈만 바꿔도 자동 저장이 다시 되게 비교에 넣는 값
    var formatSignature: String {
        blocks.filter { $0.image == nil }.map { "\(RichText.draftRuns($0.rich) ?? [])" }.joined(separator: "|")
    }

    /// 임시저장 글 불러오기 (사진이 든 글은 사진·순서까지, 앱에서 저장한 글은 글자 꾸밈까지.
    /// HTML로 저장된 글(디시 화면에서 저장)·예전 글은 글자만)
    func apply(_ d: Draft) {
        title = d.title
        if let h = d.head, !h.isEmpty { head = h }      // 말머리 복원 (양식을 읽을 때 목록에 있는 번호면 그대로 유지)
        if let parts = d.parts, parts.contains(where: { $0.text == nil || $0.runs != nil }) {
            // 글자만 있는 글은 예전처럼 지금 넣어 둔 사진은 남기고 글자 칸만 바꿈
            let keep = parts.allSatisfy { $0.text != nil } ? blocks.filter { $0.image != nil } : []
            blocks = keep + parts.compactMap { p -> WriteBlock? in
                if let t = p.text {
                    var block = WriteBlock()
                    block.rich = RichText.restore(t, runs: p.runs)
                    block.originals = p.originals ?? []
                    return block
                }
                if let raw = p.rawHTML {
                    return WriteBlock(image: WriteImage(data: Data(), mime: "", ext: "", preview: nil, rawHTML: raw,
                                                        remoteURL: p.remoteURL, label: p.label))
                }
                guard let file = p.file, let data = DraftImageStore.load(file) else { return nil }
                // 파일 이름 = 사진 id → 다시 저장할 때 같은 파일을 그대로 씀
                let id = UUID(uuidString: String(file.prefix(36))) ?? UUID()
                let mime = p.mime ?? "image/jpeg"
                return WriteBlock(image: WriteImage(id: id, data: data, mime: mime, ext: p.ext ?? "jpg",
                                                    preview: WriteImage.previewImage(from: data, mime: mime), isAuto: p.isAuto ?? false,
                                                    originalData: p.origFile.flatMap(DraftImageStore.load),
                                                    size: p.size.flatMap(WriteImageSize.init(rawValue:))))
            }
            normalize()
        } else {
            body = d.isHTML ? Self.plainText(fromHTML: d.body) : d.body
        }
        stripKnownFooter()
    }

    static func plainText(fromHTML html: String) -> String {
        var t = html
        for (pattern, rep) in [("(?i)<br\\s*/?>", "\n"), ("(?i)</p>", "\n"), ("(?i)</div>", "\n"), ("<[^>]+>", "")] {
            t = t.replacingOccurrences(of: pattern, with: rep, options: .regularExpression)
        }
        for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#039;", "'"), ("&amp;", "&")] {
            t = t.replacingOccurrences(of: a, with: b)
        }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// RootView에서 메인 브라우저 위에 덮는 자리
struct NativeWriteHost: View {
    @ObservedObject var model: WebViewModel

    var body: some View {
        if let s = model.nativeWrite {
            NativeWriteContainer(session: s, model: model)
                .id(ObjectIdentifier(s))
                // 열 때는 페이드인, 닫을 때는 즉시 사라짐 (페이드아웃 동안 뒤의 디시 화면이 비치는 틈을 없앰)
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
    }
}

private struct NativeWriteContainer: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject var session: NativeWriteSession
    let model: WebViewModel

    var body: some View {
        if session.closing {
            QuickWriteBusyView(message: "목록으로 돌아가는 중…")   // ← 로 나갈 때: 목록이 열릴 때까지 가림막
        } else if session.showingWeb, session.manualPC, session.webFeature == nil {
            // PC 글쓰기(실험): 확인 칸·'등록' 카드는 페이지가 그림. 디시 화면이 다시 드러난 때만 나가는 버튼
            if session.manualRevealed {
                VStack {
                    Spacer()
                    Button("앱 화면으로") { model.cancelWebSubmit() }
                        .font(fonts.styleFont(.subheadline, weight: .bold))
                        .buttonStyle(.borderedProminent)
                        .tint(DCTheme.navy)
                        .padding(.bottom, 24)
                }
            }
        } else if session.showingWeb {
            // 디시 화면 위에 안내만 (Cloudflare 체크 / 디시 기능 쓰는 중)
            // 체크 안내는 위쪽에 (확인 칸이 화면 가운데라 아래에 두면 낮은 화면·키보드에서 가림). 디시 기능 안내는 아래쪽
            VStack {
                if session.webFeature != nil { Spacer() }
                HStack(spacing: 10) {
                    Image(systemName: session.webFeature == nil ? "checkmark.shield" : "square.and.arrow.down")
                    Text(session.webFeature.map { "\(Josa.eul($0)) 넣은 뒤 눌러 주세요" } ?? "체크박스를 누르면 이어서 등록돼요")
                        .font(fonts.styleFont(.subheadline))
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button(session.webFeature == nil ? "앱 화면으로" : "다 넣었어요") {
                        if session.webFeature != nil { model.finishWebFeature() } else { model.cancelWebSubmit() }
                    }
                    .font(fonts.styleFont(.subheadline, weight: .bold))
                    .buttonStyle(.borderedProminent)
                    .tint(DCTheme.navy)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.regularMaterial, in: Capsule())
                .padding(.horizontal, 16).padding(.bottom, 24).padding(.top, 8)
                if session.webFeature == nil { Spacer() }
            }
        } else if session.quick {
            QuickWriteBusyView()     // 퀵 글쓰기: 글쓰기 화면 없이 등록 중 (막히면 quick이 꺼지고 아래 화면이 나옴)
        } else {
            NativeWriteView(session: session, model: model)
        }
    }
}

struct NativeWriteView: View {
    @ObservedObject var fonts = FontStore.shared
    @ObservedObject var session: NativeWriteSession
    let model: WebViewModel

    private enum Field: Hashable { case nick, pw, title, captcha }
    @FocusState private var focus: Field?
    @State private var showPCNotice = false
    /// 글자 크기 창 (도구 줄의 글자 크기 버튼)
    @State private var showSizeSlider = false
    /// 글자 크기 창을 열 때 본문에 커서가 있었는지 (숫자 칸에 입력하고 닫으면 본문 커서를 되돌림)
    @State private var sizeFromBody = false
    /// 글자 크기 창을 열 때의 크기
    @State private var sizeAtOpen = RichText.baseSize
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showMoviePicker = false
    @State private var movieItem: PhotosPickerItem?
    @State private var showPhotoPicker = false
    /// 앱 전용 사진 고르기 (한 장씩 눌러서만 선택)
    @State private var showGridPicker = false
    @State private var showVideoGrid = false
    /// 고른 사진·영상을 가져오는 중 (iCloud 원본은 받는 데 시간이 걸림)
    @State private var loadingMedia: String?
    @State private var showDraftPicker = false
    /// 사진 크기 고르기 팝오버가 떠 있는 사진 칸 (한 번에 하나)
    @State private var sizePickBlockID: UUID?
    /// 기본 사진 크기 (설정과 같은 값 — 도구열 일괄 메뉴와 사진 배지가 바로 따라가게)
    @AppStorage(WriteImageSize.key, store: Profile.defaults) private var defaultImageSizeRaw = WriteImageSize.original.rawValue
    @ObservedObject private var draftStore = DraftStore.shared     // 헤더의 '저장 N' 개수
    @ObservedObject private var display = DisplayState.shared
    @State private var didFocus = false
    @State private var dropTarget: UUID?
    @State private var showDcconPicker = false
    /// 투표 만들기 화면 (앱 화면)
    @State private var showVoteCompose = false
    /// 시리즈 만들기 화면 (앱 화면)
    @State private var showSeriesCompose = false
    @State private var endDropID = UUID()
    /// 등록이 10초 넘게 걸리면 나오는 '글쓰기 취소' 버튼
    @State private var showSubmitCancel = false
    /// 등록이 오래 걸릴 때 누른 버튼의 확인 창 (같은 화면에 confirmationDialog를 둘 겹치면 하나만 떠서 하나로 합침)
    private enum SubmitChoice { case retry, cancel }
    @State private var submitChoice: SubmitChoice?
    /// 화면 크기(접기·펴기) 바뀔 때 올려서 상단바 배치를 다시 읽게 함
    @State private var sizeTick = 0
    /// 위에 상태바가 있는 듀오: 시스템 상단바에 쓸 수 있는 폭 (그 밖의 화면은 nil)
    @State private var systemBarWidth: CGFloat? = NativeWriteView.currentSystemBarWidth()
    /// 듀오 가로·회전: 유동 닉네임·비밀번호를 버튼 줄에 함께 넣음 (값 = 버튼 줄이기, nil = 아래 줄에 따로)
    @State private var inlineFields: Bool? = NativeWriteView.currentInlineFields()
    @Environment(\.verticalSizeClass) private var vSizeClass
    @Environment(\.colorScheme) private var colorScheme

    /// 접은 듀오의 가로 상태바: 시스템 상단바는 시계를 빼면 자리가 거의 없어 '등록'까지 '⋯'로 접힘 → 목록 화면처럼 상태바 줄 왼쪽에 한 줄로.
    /// 이때는 RootView가 이 화면 전체를 상태바까지 넓혀 둠 (화면 틀 밖으로 삐져나오게 그리면 실기기에서 터치가 오지 않았음)
    private var drawsStatusRow: Bool {
        systemBarWidth != nil && DuoStatusBar.isHorizontal && display.outerDisplay
    }

    // MARK: 옆 세로 줄에 '뒤로'·'계정'·'등록' (접은 듀오 — 세로·가로 상태바 공통)

    /// 이 화면의 자리 (창 좌표, 키보드가 올라오면 그 위까지)
    @State private var screenFrame = CGRect.zero
    @State private var toolbarHeight: CGFloat = 0
    /// 옆 줄 위쪽은 시계·배터리·신호 자리. 다이나믹 아일랜드(음악 등)가 펼쳐지면 더 내려오므로 넉넉히 비움
    private static let columnStatusRoom: CGFloat = 244
    /// 가로 상태바에는 시스템 옆 줄이 없어 앱이 오른쪽에 직접 비우는 폭
    private static let statusColumnWidth: CGFloat = 68

    /// close = '뒤로'도 옆 줄에, tight = 높이가 빠듯해 간격을 줄임, drafts = 임시저장·불러오기 버튼도 옆 줄에 (가로 상태바. 이때 '뒤로'는 줄 맨 위에 따로)
    private struct SideColumn { let left: Bool; let width: CGFloat; let close: Bool; let tight: Bool; var drafts = false }

    /// 옆 줄에 버튼을 둘 자리. 둘 수 없으면 nil (위쪽 상단바에 그대로)
    private var sideColumn: SideColumn? {
        // 가로 상태바: 시계·다이나믹 아일랜드가 윗줄을 넓게 차지하므로 누르는 버튼은 모두 아래 오른쪽에
        if drawsStatusRow { return SideColumn(left: false, width: Self.statusColumnWidth, close: true, tight: false, drafts: true) }
        guard systemBarWidth == nil, BrowserView.hasSideColumnOnly,
              !DuoStatusBar.isHorizontal,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow) else { return nil }
        let left = BrowserView.windowLeftColumn
        let width = left ? window.safeAreaInsets.left : window.safeAreaInsets.right
        // 분할 화면에서 줄에 닿지 않는 칸이면 제외
        let touches = left ? screenFrame.minX <= window.bounds.minX + width + 2 : screenFrame.maxX >= window.bounds.maxX - width - 2
        let room = screenFrame.maxY - Self.columnStatusRoom - 8      // 키보드 위에 남은 높이
        // 셋(140) → 좁게 셋(118) → 계정·등록만(92, '뒤로'는 상단바) → 모두 상단바
        guard width >= 56, touches, room >= 92 else { return nil }
        return SideColumn(left: left, width: width, close: room >= 118, tight: room < 140)
    }

    @ViewBuilder
    private var sideColumnButtons: some View {
        if let column = sideColumn {
            let small = column.tight || column.drafts      // 버튼이 넷이면 낮게: 키보드가 올라와도 맨 위 '뒤로'와 벌어지게
            Color.clear
                .overlay(alignment: column.left ? .bottomLeading : .bottomTrailing) {
                    VStack(spacing: column.drafts ? 10 : (small ? 2 : 6)) {
                        if column.close && !column.drafts { columnCloseButton(height: small ? 36 : 42) }
                        accountMenu
                            .foregroundStyle(DCTheme.accent)
                            .frame(width: 52, height: column.drafts ? 34 : (small ? 38 : 42))
                        if column.drafts {
                            // 위쪽에 자리가 넉넉해 하나로 묶지 않고 따로
                            columnButton("square.and.arrow.down", "임시") { model.saveNativeDraft() }
                                .accessibilityLabel("임시저장")
                            columnButton("tray.full", "저장 \(draftStore.drafts.count)") { showDraftPicker = true }
                                .accessibilityLabel("불러오기")
                        }
                        Button { dismissKeyboard(); model.submitNative() } label: {
                            Text("등록").font(fonts.styleFont(.callout, weight: .bold)).lineLimit(1).fixedSize()
                                .foregroundStyle(.white)
                                .frame(width: 56, height: column.drafts ? 38 : (small ? 40 : 44))
                                .background(DCTheme.navy, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(session.submitting)
                        // PC 글쓰기(실험): 1탭 판도 '등록'을 따라 옮김 (판의 자리를 창 좌표로 읽어 디시 버튼을 맞춤)
                        .overlay { if PCWrite.enabled && !session.submitting { PCSubmitTapThrough(model: model) } }
                    }
                    .frame(width: column.width)
                    .padding(.bottom, 8)
                }
                .ignoresSafeArea(.container, edges: .horizontal)
        }
    }

    private func columnCloseButton(height: CGFloat) -> some View {
        Button { model.closeNativeWrite() } label: {
            Image(systemName: "chevron.backward").font(.system(size: 22, weight: .semibold))
                .foregroundStyle(DCTheme.accent)
                .frame(width: 52, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("뒤로")
    }

    private func columnButton(_ icon: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: icon).font(.system(size: 20, weight: .medium))
                Text(title).font(.system(size: 10, weight: .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(DCTheme.accent)
            .frame(width: 52, height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var statusRowScreen: some View {
        let top = max(BrowserView.windowTopInset, 60)
        return VStack(spacing: 0) {
            Color.clear.frame(height: top)
            if session.isAnon {
                anonFields
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(DCTheme.navy, ignoresSafeAreaEdges: [])
            }
            content
                .padding(.trailing, Self.statusColumnWidth)      // 옆 줄 버튼 자리
                // '뒤로'는 옆 줄 맨 위: 아래 버튼 묶음과 떨어뜨려 잘못 누르지 않게
                .overlay(alignment: .topTrailing) {
                    columnCloseButton(height: 40).frame(width: Self.statusColumnWidth).padding(.top, 6)
                }
        }
        // 버튼 줄은 목록 화면처럼 맨 위에 덮어 그림. 위에 쌓기만 하면(VStack) 아래의 스크롤 뷰가 안전 영역(상태바 줄)까지 늘어나
        // 버튼을 투명하게 덮어 터치를 가져감 (닉네임 칸이 없는 로그인 상태에서 아무 버튼도 안 눌렸던 원인)
        .overlay(alignment: .top) {
            headerButtons(compact: true)
                .padding(.horizontal, 10)
                .frame(width: floor(UIScreen.main.bounds.width * 0.56), height: BrowserView.compactTouchSize)      // 목록 화면의 상태바 줄과 같은 폭·높이
                .offset(y: top * 0.08)                                                                              // 시스템 시계의 가운데 높이에 맞춤
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: top)
                .background(DCTheme.navy, ignoresSafeAreaEdges: [])
        }
    }

    var body: some View {
        Group {
            if drawsStatusRow {
                statusRowScreen
            } else if let usable = systemBarWidth {
                systemBarScreen(usable)
            } else if vSizeClass == .compact {
                // 가로로 눕힌 폰: 키보드가 화면 대부분을 가려서 위쪽(닉네임·말머리)이 잘리므로 상단바 아래 전체를 한 번에 스크롤
                scrollWithTurnstileAnchor {
                    ScrollView {
                        VStack(spacing: 0) {
                            header
                            contentBody
                        }
                    }
                }
                .scrollDismissesKeyboard(.interactively)
            } else {
                // 일반 폰·아이패드: 상단바를 웹 화면 상단바와 같은 방식으로 안전 영역(상태바) 아래에 얹음
                // → 상단바 두께 = 상태바 높이 + 줄 높이 (웹 화면 상단바와 같음), 위쪽 안전 영역을 상단바 안에서 또 띄우지 않음
                content
                    .safeAreaInset(edge: .top, spacing: 0) { header }
            }
        }
        // 일반 아이폰은 가로여도 안전 영역 없이 화면 끝까지 (듀오 옆 세로 줄은 피함)
        .ignoresSafeArea(.container, edges: outerIgnoredEdges)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in refreshHeaderLayout() }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in refreshHeaderLayout() }
        .background(Color(uiColor: Self.pageBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let sitekey = model.writeTurnstileSitekey, model.writeTurnstileShowRaw, !model.writeTurnstileReady, !session.submitting, session.webFeature == nil {
                    WriteTurnstileView(sitekey: sitekey, dark: colorScheme == .dark, pageURL: model.webView.url) { token in
                        model.applyWriteTurnstileToken(token)
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 66)
                    .padding(.vertical, 4)
                    .background(Color(uiColor: Self.pageBackground))
                    Divider()
                }
                toolbar.padding(.trailing, drawsStatusRow ? Self.statusColumnWidth : 0)
                    .background {
                        // 툴바의 높이·자리: 스크롤 여백과 커서 따라가기에 씀
                        GeometryReader { g in
                            let f = g.frame(in: .global)
                            Color.clear
                                .onAppear { toolbarHeight = f.height; RichTextView.Coordinator.toolbarTop = f.minY }
                                .onChangeCompat(of: f) { _, f in toolbarHeight = f.height; RichTextView.Coordinator.toolbarTop = f.minY }
                                .onDisappear { RichTextView.Coordinator.toolbarTop = 0 }
                        }
                    }
            }
        }
        .background {
            GeometryReader { g in
                let f = g.frame(in: .global)
                Color.clear
                    .onAppear { screenFrame = f }
                    .onChangeCompat(of: f) { _, f in screenFrame = f }
            }
        }
        .overlay { sideColumnButtons }
        .overlay { if session.submitting { submittingCover } }
        .overlay(alignment: .top) {
            if let status = session.uploadStatus {
                HStack(spacing: 8) { ProgressView(); Text(status).font(fonts.styleFont(.subheadline)) }
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 52)
                    .allowsHitTesting(false)
            }
        }
        .alert("임시저장하지 못했어요", isPresented: $session.confirmDiscardAfterSaveFailure) {
            Button("계속 작성", role: .cancel) {}
            Button("저장하지 않고 닫기", role: .destructive) {
                if model.nativeWrite === session { model.closeNativeWrite(silent: true) }
            }
        } message: {
            Text("저장 공간을 확인해 주세요. 지금 닫으면 마지막 저장 이후의 글과 사진은 사라져요.")
        }
        .confirmationDialog(submitChoice == .retry ? "글쓰기 페이지를 다시 불러와 재시도할까요?" : "글쓰기를 취소하고 나갈까요?",
                            isPresented: Binding(get: { submitChoice != nil }, set: { if !$0 { submitChoice = nil } }),
                            titleVisibility: .visible) {
            if submitChoice == .retry {
                Button("재시도") { submitChoice = nil; model.retrySubmitNative() }
                Button("계속 기다리기", role: .cancel) {}
            } else {
                Button("취소하고 나가기", role: .destructive) { submitChoice = nil; model.forceCloseNativeWrite() }
                Button("계속 기다리기", role: .cancel) {}
            }
        } message: {
            if submitChoice == .retry {
                Text("이미 등록됐을 수도 있어서 글이 두 번 올라갈 수 있어요. 쓰던 내용은 그대로 유지돼요.")
            } else {
                Text("이미 등록됐을 수도 있어요. 나가도 쓰던 내용은 임시저장에 남아 있어요.")
            }
        }
        // 안내 문구 (브라우저 화면의 안내는 이 화면에 가려서 여기서도 띄움)
        .overlay(alignment: .bottom) { NativeWriteToast(model: model).padding(.bottom, 70) }
        // 디시 금지어로 등록이 막히면 그 단어 자리를 선택해 둠 (안내창을 닫은 뒤에 옴)
        .onChangeCompat(of: session.bannedTick) { _, _ in applyBannedSpot() }
        // .current: 사진 앱에 있는 원본 파일 그대로 받음 (HEIC 등은 올리기 전에 JPEG로 바꿈)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 20,
                      matching: .images, preferredItemEncoding: .current, photoLibrary: .shared())
        .onChangeCompat(of: photoItems) { _, items in loadPhotos(items) }
        .sheet(isPresented: $showGridPicker) {
            PhotoGridPicker(maxCount: 20, onPick: loadAssets, onCapture: loadCaptured) {
                // 사진 접근이 막혀 있으면 iOS 기본 선택기로 (시트가 다 닫힌 뒤에)
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    showPhotoPicker = true
                }
            }
        }
        .sheet(isPresented: $showVideoGrid) {
            PhotoGridPicker(maxCount: 1, videos: true, onPick: loadVideo) {
                Task {
                    try? await Task.sleep(for: .milliseconds(500))
                    showMoviePicker = true
                }
            }
        }
        .overlay {
            if let text = loadingMedia ?? session.pasteLoadingText {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(text).font(fonts.styleFont(.subheadline))
                }
                .padding(16)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .allowsHitTesting(false)
            }
        }
        .task(id: ObjectIdentifier(session)) { [model] in
            session.onToast = { [weak model] msg in model?.showToast(msg) }
        }
        .sheet(isPresented: $showDcconPicker) {
            DcconPickerSheet(model: model)
        }
        .sheet(isPresented: $showVoteCompose) {
            VoteComposeSheet(model: model)
        }
        .sheet(isPresented: $showSeriesCompose) {
            SeriesComposeSheet(model: model, existing: session.blocks.filter { $0.image?.label == "시리즈" }.count)
        }
        .sheet(isPresented: $showDraftPicker) {
            DraftPickerSheet(galleryID: session.galleryID) { d in
                session.apply(d)
                model.loadRemotePreviews(session)   // 디시 서버 사진은 미리보기를 따로 받아야 보임 (불러온 임시저장)
                if d.galleryID != session.galleryID { model.convertRemotePhotos(session) }   // 다른 갤러리 글의 사진은 이 갤러리에 새로 올리도록
            }
        }
        .onAppear {
            guard !didFocus else { return }
            didFocus = true
            // PC 글쓰기(실험)를 켜고 처음 쓸 때 안내. 안내가 닫힌 뒤에 커서를 넣음 (먼저 넣으면 키보드와 안내창이 겹침)
            if PCWrite.enabled, !session.quick, !PCWrite.noticeShown {
                showPCNotice = true
            } else {
                focusAtStart()
            }
        }
        // 다른 안내창과 섞이지 않게 따로 붙임
        .background {
            Color.clear.alert("PC 글쓰기 (실험)", isPresented: $showPCNotice) {
                Button("확인") {
                    PCWrite.noticeShown = true
                    focusAtStart()
                }
            } message: {
                Text("디시 PC 화면으로 글을 쓰는 실험 기능이에요.\n\n오류나 거절이 뜨면 설정 → 실험적 기능에서 'PC 글쓰기 (실험)'을 꺼 주세요. 디시가 거절하면 자동으로 꺼지고, 쓰던 글은 임시저장에 남아요.")
            }
        }
        // 제목 칸에 커서가 있을 때 본문 칸을 눌러 편집이 시작되면 제목 포커스를 풀어 커서를 본문으로 옮김
        .onChangeCompat(of: session.editingRich) { _, on in
            if on, focus == .title {
                focus = nil
                // 제목 포커스를 풀 때 SwiftUI가 방금 커서가 들어간 본문까지 내려 버릴 수 있어서, 잠깐 뒤 본문에 커서를 다시 확실히 넣음
                Task {
                    try? await Task.sleep(for: .milliseconds(80))
                    session.refocusActiveText()
                }
            }
        }
    }

    /// 글쓰기 화면이 뜬 직후 커서 넣기 (제목이 비었으면 제목, 아니면 본문)
    private func focusAtStart() {
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            if focus == nil {
                if session.title.isEmpty { focus = .title } else { session.focusFirstText() }
            }
        }
    }

    // MARK: 상단 (테마색): ← … 임시 등록 / 유동 닉네임·비밀번호

    /// 듀오를 가로(화면 모양 기준)나 돌린 상태(옆 세로 줄 없이 위에 상태바)로 쓸 때만 버튼 줄에 닉네임·비밀번호를 넣음.
    /// 값은 임시저장·불러오기를 ⋯ 로 묶어야 하는지 (nil = 넣지 않음). 일반 아이폰·아이패드·접은 세로 화면은 nil
    private static func currentInlineFields() -> Bool? {
        guard BrowserView.isDuoSizedScreen,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow) else { return nil }
        let rotated = !BrowserView.hasSideColumnOnly && window.safeAreaInsets.top > 20
        guard window.bounds.width > window.bounds.height || rotated else { return nil }
        let width = window.bounds.width - window.safeAreaInsets.left - window.safeAreaInsets.right - 28      // 28 = 상단바 좌우 여백
        return width >= 506 ? false : (width >= 375 ? true : nil)      // 칸 하나가 90pt 이상 되게
    }

    /// 화면 크기·방향이 바뀌면 상단바 배치를 다시 읽음. 안전 영역 값은 조금 늦게 바뀌므로 두 번 더
    private func refreshHeaderLayout() {
        sizeTick &+= 1
        inlineFields = Self.currentInlineFields()
        systemBarWidth = Self.currentSystemBarWidth()
        Task { @MainActor in
            for wait in [400, 1100] {
                try? await Task.sleep(for: .milliseconds(wait))
                sizeTick &+= 1
                inlineFields = Self.currentInlineFields()
                systemBarWidth = Self.currentSystemBarWidth()
            }
        }
    }

    /// 지금 버튼 줄에 닉네임·비밀번호 칸을 넣는지
    private var fieldsInRow: Bool { session.isAnon && inlineFields != nil }

    private func headerButtons(compact: Bool, fields: Bool = false) -> some View {
        let column = sideColumn
        return HStack(spacing: compact ? 7 : 12) {
            if column?.close != true { closeButton(compact: compact) }
            // 옆 줄을 쓸 때 윗줄에는 임시저장·불러오기만 왼쪽에 (오른쪽은 시계·다이나믹 아일랜드 자리)
            if let column { if !column.drafts { draftButtons(compact: false) } } else { accountMenu }
            if fields {
                anonFields
                    .frame(maxWidth: 420)      // 펼친 화면에서 칸이 너무 길어지지 않게
                    .layoutPriority(1)
            }
            Spacer(minLength: compact ? 0 : 4)   // 버튼은 오른쪽(시계·카메라 바로 왼쪽)에 붙임
            if column == nil {
                draftButtons(compact: compact)
                submitButton
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.trailing, compact ? 2 : -3)
        .overlay {
            // 상단바 가운데 제목 (아이패드만 — 폰은 버튼이 가운데까지 와서 겹침)
            if !compact, UIDevice.current.userInterfaceIdiom == .pad { Text("글쓰기").font(fonts.styleFont(.headline)).foregroundStyle(.white).allowsHitTesting(false) }
        }
    }

    private func closeButton(compact: Bool) -> some View {
        Button { model.closeNativeWrite() } label: {
            Image(systemName: "chevron.backward").font(.system(size: compact ? 20 : 25, weight: .medium))
                .frame(width: compact ? 24 : 40, height: compact ? 36 : Self.headerRowHeight, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func draftButtons(compact: Bool) -> some View {
        if compact {
            // 자리가 좁으면 임시저장·불러오기는 ⋯ 하나로
            Menu {
                Button { model.saveNativeDraft() } label: { Label("임시저장", systemImage: "square.and.arrow.down") }
                Button { showDraftPicker = true } label: { Label("불러오기 (\(draftStore.drafts.count))", systemImage: "tray.full") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 20, weight: .semibold))
                    .frame(width: 34, height: 36)
                    .contentShape(Rectangle())
            }
        } else {
            // [임시] = 지금 쓰던 글 임시저장, '저장 N' = 저장된 글 불러오기 (N은 저장된 개수)
            Button { model.saveNativeDraft() } label: {
                Text("임시").font(fonts.styleFont(.callout)).lineLimit(1).fixedSize()
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.55), lineWidth: 1.2))
                    .contentShape(RoundedRectangle(cornerRadius: 6))
            }
            Button { showDraftPicker = true } label: {
                Text("저장 \(draftStore.drafts.count)").font(fonts.styleFont(.callout)).lineLimit(1).fixedSize()
                    .contentShape(Rectangle())
            }
        }
    }

    /// 로딩 중 상단바(BrowserView)의 등록 버튼과 같은 모양: 둥근 네모 테두리만
    private var submitButton: some View {
        Button { dismissKeyboard(); model.submitNative() } label: {
            Text("등록").font(fonts.styleFont(.callout, weight: .bold)).lineLimit(1).fixedSize()
                .padding(.horizontal, 12).padding(.vertical, 5)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.85), lineWidth: 1.2))
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .disabled(session.submitting)
        // PC 글쓰기(실험): 준비가 되면 이 자리의 터치가 뒤의 디시 '등록' 버튼으로 감
        .overlay { if PCWrite.enabled && !session.submitting { PCSubmitTapThrough(model: model) } }
    }

    // MARK: 듀오: 시스템 상단바에 버튼 두기

    /// 옆 세로 줄 없이 위에 상태바가 있는 듀오: 직접 만든 상단바는 상태바 아래에 한 줄 더 생기고, 상태바 줄에 그리면 터치가 안 됨.
    /// → 웹 화면의 필터 버튼처럼 시스템 상단바에 넣어 시계·카메라와 같은 줄을 시스템이 배치하게 함.
    /// 값은 시계·카메라 자리를 빼고 버튼에 쓸 수 있는 폭 (해당 화면이 아니면 nil)
    private static func currentSystemBarWidth() -> CGFloat? {
        guard BrowserView.isDuoSizedScreen, !BrowserView.hasSideColumnOnly,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .flatMap(\.windows).first(where: \.isKeyWindow), window.safeAreaInsets.top > 20 else { return nil }
        return window.bounds.width - window.safeAreaInsets.left - window.safeAreaInsets.right - 200     // 200 = 오른쪽 위 시계·배터리 자리 여유
    }

    private func systemBarScreen(_ usable: CGFloat) -> some View {
        // 닉네임·비밀번호는 넉넉할 때만 상단바에 (자리가 모자라면 iOS가 버튼을 전부 '···'로 접어 버림). 평소엔 아래 줄(fieldsRow)
        let inline = session.isAnon && usable >= 520
        // 임시저장·불러오기·등록(~180pt) + 왼쪽 닫기·계정(~85pt) + 여유 공간이 되면 ⋯로 접지 않음
        let compact = usable < (inline ? 580 : 300)
        let fieldWidth = min(max((usable - (compact ? 180 : 280)) / 2, 80), 150)
        return NavigationStack {
            Group {
                if vSizeClass == .compact {
                    ScrollView {
                        VStack(spacing: 0) {
                            if session.isAnon && !inline { fieldsRow }
                            contentBody
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                } else {
                    content
                        .safeAreaInset(edge: .top, spacing: 0) { if session.isAnon && !inline { fieldsRow } }
                }
            }
            // 바깥에 붙인 툴바의 여백은 NavigationStack 안의 스크롤까지 오지 않아, 글 마지막 줄이 툴바 밑에 들어갔음
            .safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: toolbarHeight).allowsHitTesting(false) }
            .background(Color(uiColor: Self.pageBackground))
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // 한 칸에 묶어서 넣어야 자리가 모자라도 '…'로 접히지 않음, 테두리(글래스)는 뺌
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        closeButton(compact: true)
                        accountMenu
                        if inline {
                            HStack(spacing: 6) {
                                nickField.frame(width: fieldWidth)
                                passwordField.frame(width: fieldWidth)
                            }
                            .environment(\.colorScheme, colorScheme)      // 어두운 상단바 안에서도 칸 색은 화면 모드대로
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .fixedSize()
                }
                .noGlassBackground()
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: compact ? 7 : 12) {
                        draftButtons(compact: compact)
                        submitButton
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .fixedSize()
                }
                .noGlassBackground()
            }
            .toolbarBackground(DCTheme.navy, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
        }
    }

    private var fieldsRow: some View {
        anonFields
            .padding(.horizontal, 14).padding(.vertical, 6)
            .background(DCTheme.navy)
    }

    /// 바깥 안전 영역 중 무시할 면: 일반 아이폰은 좌우만 무시 (위쪽 안전 영역은 시스템이 자동 확보하고, .background가 상태바 뒤까지 남색을 채움)
    private var outerIgnoredEdges: Edge.Set {
        (UIDevice.current.userInterfaceIdiom == .phone && !BrowserView.hasSideColumnOnly && systemBarWidth == nil) ? [.leading, .trailing] : []
    }

    /// 상단바 안에서 위를 띄우는 높이: NativeWriteView는 이미 안전영역(상태바 아래)에 배치되므로 추가 여백 0 (BrowserView.compactTopBarView와 1:1 동일)
    private var headerTopInset: CGFloat { 0 }

    /// 상단바 줄 높이: 휴대폰은 앱의 얇은 상단바 높이(34pt), 듀오·아이패드는 44pt (BrowserView의 띠 높이와 같음)
    private static var headerRowHeight: CGFloat {
        BrowserView.isPhone && !BrowserView.isDuoLayout ? BrowserView.compactTopBarHeight : BrowserView.duoTopBarHeight
    }

    private static var listBarContentHeight: CGFloat {
        let bottom = ListBarMetrics.bottom
        let safeTop = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow)?.safeAreaInsets.top ?? 0
        return (bottom > 20 && BrowserView.hasSideColumnOnly) ? max(bottom - safeTop, 0) : 0
    }

    private var header: some View {
        _ = sizeTick   // 접기·펴기로 화면 크기가 바뀌면 다시 계산
        return VStack(spacing: 10) {
            headerButtons(compact: fieldsInRow && inlineFields == true, fields: fieldsInRow)
                .frame(height: Self.headerRowHeight)
            if session.isAnon && !fieldsInRow { anonFields }
        }
        .padding(.horizontal, 14)
        // 상태바 높이만큼 위를 띄움 (웹 화면 상단바 = 상태바 + 줄 높이와 같은 두께)
        .padding(.top, headerTopInset)
        // 위아래 여백 없이 줄 높이만큼 (닉네임·비밀번호 칸이 있을 때만 아래에 조금 띄움)
        .padding(.bottom, session.isAnon ? (fieldsInRow ? 4 : 8) : 0)
        // 상단바가 예기치 않게 세로로 늘어나지 않도록 내용 높이에 엄격히 고정
        .fixedSize(horizontal: false, vertical: true)
        .background(DCTheme.navy.ignoresSafeArea(edges: [.top, .trailing]))
    }

    /// 유동 닉네임·비밀번호 칸
    private var anonFields: some View {
        HStack(spacing: 10) {
            nickField
            passwordField
        }
    }

    private var nickField: some View {
        AnonNicknameField(nickname: $session.nickname) { focus = .nick }
            .focused($focus, equals: .nick)
            .headerBox()
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private var passwordField: some View {
        SecureField("비밀번호", text: $session.pw)
            .focused($focus, equals: .pw)
            .headerBox()
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    /// 로그인 / 계정 (상단바 왼쪽 — 원래 글쓰기 화면과 같은 메뉴)
    private var accountMenu: some View {
        let current = CredentialStore.currentAccountID
        let others = CredentialStore.all().filter { $0.id != current }
        return Menu {
            if let cur = current {
                Section("현재 계정: \(cur)") {
                    Button(role: .destructive) { model.logoutHere() } label: {
                        Label("로그아웃 (유동으로 쓰기)", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            if !others.isEmpty {
                Section(current == nil ? "저장된 계정으로 로그인" : "다른 계정으로 전환") {
                    ForEach(others) { acc in
                        Button { model.loginHere(acc) } label: { Label { Text(acc.id) } icon: { AccountStyleStore.shared.menuImage(for: acc.id) } }
                    }
                }
            }
            Button { model.loginHere(nil) } label: { Label("로그인 페이지 열기", systemImage: "person.badge.key") }
        } label: {
            AccountIcon(id: current, symbol: current == nil ? "person.crop.circle.badge.plus" : "person.crop.circle.fill",
                        size: fieldsInRow && inlineFields == true ? 21 : 24)
                .frame(width: 36, height: 36)
        }
    }

    // MARK: 본문: 말머리 / 제목 / 코드 / 사진 / 내용

    private func scrollWithTurnstileAnchor<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            content()
                .onChangeCompat(of: model.writeScrollToTurnstileTick) { _, _ in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        withAnimation { proxy.scrollTo("write-turnstile-anchor", anchor: .bottom) }
                    }
                }
        }
    }

    private var content: some View {
        scrollWithTurnstileAnchor { ScrollView { contentBody } }
            .scrollDismissesKeyboard(.interactively)
            .photosPicker(isPresented: $showMoviePicker, selection: $movieItem, matching: .videos, preferredItemEncoding: .compatible)
            .onChangeCompat(of: movieItem) { _, item in
                guard let item else { return }
                movieItem = nil
                model.addMovie(item)
            }
    }

    private var contentBody: some View {
            VStack(alignment: .leading, spacing: 0) {
                if !session.heads.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(session.heads) { h in
                                let on = session.head == h.no
                                Button { session.head = h.no } label: {
                                    Text(h.name).font(fonts.styleFont(.subheadline, weight: on ? .semibold : .regular))
                                        .padding(.horizontal, 12).padding(.vertical, 6)
                                        .foregroundStyle(on ? .white : .primary)
                                        .background(on ? DCTheme.navy : Color(uiColor: .secondarySystemBackground), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14).padding(.vertical, 10)
                    }
                    Divider()
                }

                TextField("제목", text: $session.title)
                    .font(fonts.uiFont(size: 18))
                    .tint(DCTheme.accent)
                    .focused($focus, equals: .title)
                    .submitLabel(.next)
                    .onChangeCompat(of: focus) { _, f in
                        if f == .title {
                            DispatchQueue.main.async {
                                NativeTextSelect.focusedTextField()?.smartQuotesType = .no
                            }
                        }
                    }
                    .onChangeCompat(of: session.title) { _, v in
                        let tf = NativeTextSelect.focusedTextField()
                        if tf?.smartQuotesType != .no { tf?.smartQuotesType = .no }
                        let clean = v
                            .replacingOccurrences(of: "\u{2018}", with: "'")
                            .replacingOccurrences(of: "\u{2019}", with: "'")
                            .replacingOccurrences(of: "\u{201C}", with: "\"")
                            .replacingOccurrences(of: "\u{201D}", with: "\"")
                        if clean != v {
                            var savedOffsets: (Int, Int)?
                            if let tf, let r = tf.selectedTextRange {
                                savedOffsets = (
                                    tf.offset(from: tf.beginningOfDocument, to: r.start),
                                    tf.offset(from: tf.beginningOfDocument, to: r.end)
                                )
                            }
                            session.title = clean
                            if let (sOff, eOff) = savedOffsets {
                                DispatchQueue.main.async {
                                    guard let tf = NativeTextSelect.focusedTextField(),
                                          let sp = tf.position(from: tf.beginningOfDocument, offset: sOff),
                                          let ep = tf.position(from: tf.beginningOfDocument, offset: eOff) else { return }
                                    tf.selectedTextRange = tf.textRange(from: sp, to: ep)
                                }
                            }
                        }
                    }
                    .onSubmit { focus = nil; session.focusFirstText() }
                    // 하드웨어 키보드 Tab: 제목 → 본문
                    .onTabKeyCompat { focus = nil; session.focusFirstText() }
                    .padding(.horizontal, 14).padding(.vertical, 16)      // 글자 왼쪽을 위쪽 닉네임 칸(14pt)과 맞춤
                Rectangle().fill(DCTheme.navy.opacity(0.7)).frame(height: 1)

                if session.hasCaptcha { captchaRow }

                ForEach(session.blocks) { block in
                    VStack(alignment: .leading, spacing: 0) {
                        dropLine(active: dropTarget == block.id)
                        if let job = block.image?.movie {
                            MovieCard(job: job, order: "[\((session.movieJobs.firstIndex { $0 === job } ?? 0) + 1)/\(session.movieJobs.count)]") { model.removeMovie(job) }
                                .padding(.horizontal, 14).padding(.vertical, 6)
                        } else if let img = block.image {
                            imageBlock(img, blockID: block.id)
                        } else {
                            // 안내 문구는 첫 글자 칸에만 (빈 칸일 때만 보이고, 커서가 들어가면 사라짐 — RichText.swift)
                            RichTextView(blockID: block.id, session: session,
                                         minLines: block.id == session.blocks.last?.id ? (dropTarget != nil ? 2 : 8) : 1,   // 맨 끝 칸은 넉넉하게 (사진을 끄는 중엔 맨 끝에 놓기 쉽게 줄임)
                                         guide: block.id == session.blocks.first(where: { $0.image == nil })?.id ? session.guideText : nil)
                                .padding(.horizontal, 9)      // 본문 글자 왼쪽도 닉네임 칸·제목과 맞춤
                        }
                    }
                    // 사진을 끌어다 이 칸 위에 놓으면 이 칸 앞으로
                    .dropDestination(for: WriteBlockDrag.self) { items, _ in
                        drop(items, before: block.id)
                    } isTargeted: { on in
                        if on { dropTarget = block.id } else if dropTarget == block.id { dropTarget = nil }
                    }
                }

                // 맨 끝에 놓기
                Color.clear.frame(height: dropTarget != nil ? 56 : 80)
                    .overlay(alignment: .top) { dropLine(active: dropTarget == endDropID) }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // 제목 등에 커서가 있었으면 본문 맨 끝으로 커서를 옮김 (키보드는 내려가지 않고 이어짐)
                        guard let last = session.blocks.last else { return }
                        let fromField = focus != nil
                        focus = nil
                        session.focusRequest = last.id
                        if fromField {
                            Task {
                                try? await Task.sleep(for: .milliseconds(80))
                                session.refocusActiveText()
                            }
                        }
                    }
                    .dropDestination(for: WriteBlockDrag.self) { items, _ in
                        drop(items, before: nil)
                    } isTargeted: { on in
                        if on { dropTarget = endDropID } else if dropTarget == endDropID { dropTarget = nil }
                    }

            }
    }

    private var captchaRow: some View {
        HStack(spacing: 10) {
            if let img = session.captchaImage {
                Image(uiImage: img).resizable().interpolation(.none).scaledToFit().frame(height: 32)
            }
            Button { model.refreshNativeCaptcha() } label: { Image(systemName: "arrow.clockwise") }
            TextField("코드 입력", text: $session.captcha)
                .focused($focus, equals: .captcha)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(8)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
            if !session.captcha.isEmpty {
                Button { session.captcha = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("코드 지우기")
            }
        }
        .padding(.horizontal, 14).padding(.top, 12)
    }

    /// 사진을 끌 때 놓을 자리: 색칠된 큰 칸 (놓으면 여기 들어감)
    private func dropLine(active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(DCTheme.accent.opacity(0.16))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(DCTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            )
            .frame(height: active ? 44 : 0)
            .opacity(active ? 1 : 0)
            .padding(.horizontal, 16)
            .padding(.vertical, active ? 4 : 0)
            .animation(.easeOut(duration: 0.15), value: active)
    }

    private func drop(_ items: [WriteBlockDrag], before target: UUID?) -> Bool {
        dropTarget = nil
        guard let id = items.first?.id,
              session.blocks.contains(where: { $0.id == id && $0.image != nil }) else { return false }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        withAnimation(.easeOut(duration: 0.2)) { session.move(id, before: target) }
        return true
    }

    /// 키보드 내리기 (제목·닉네임 칸과 글자 칸 모두)
    /// 제목 → 내용: 제목에서 '>' / 내용 → 제목: 내용에서 '<' (글자 칸은 글 끝에 커서)
    private func moveWriteFocus(forward: Bool) {
        if forward {
            guard focus == .title else { return }
            focus = nil
            session.focusFirstText()
        } else {
            guard focus == nil, session.editingRich else { return }
            session.resignActiveText()
            focus = .title
        }
    }

    private func dismissKeyboard() {
        focus = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var keyboardUp: Bool { focus != nil || session.editingRich }

    @ViewBuilder
    private func imagePicture(_ img: WriteImage) -> some View {
        if let (first, second) = img.pairedStickers {
            HStack(spacing: 0) {
                DcconThumb(url: first, animated: true).aspectRatio(1, contentMode: .fit)
                DcconThumb(url: second, animated: true).aspectRatio(1, contentMode: .fit)
            }
            .aspectRatio(2, contentMode: .fit)
            .frame(maxWidth: img.rawHTML?.contains("bigdccon") == true ? 300 : 220)
        } else if let p = img.preview {
            if p.images != nil {
                // 움직이는 디시콘·움짤
                AnimatedImageView(image: p)
                    .aspectRatio(p.size.width / max(p.size.height, 1), contentMode: .fit)
            } else {
                Image(uiImage: p).resizable().scaledToFit()
            }
        } else {
            // 글 수정: 원래 있던 디시콘·동영상 등, 또는 사진을 불러오는 중
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .secondarySystemBackground))
                if img.remoteURL != nil { ProgressView() }
                else {
                    Label(img.label ?? "첨부", systemImage: "paperclip").font(fonts.styleFont(.subheadline)).foregroundStyle(.secondary)
                }
            }
            .frame(width: img.label == "디시콘" ? 110 : 220, height: img.remoteURL == nil ? 70 : (img.label == "디시콘" ? 110 : 160))
        }
    }

    /// 사진 하나의 업로드 크기 고르기 (원본에서 다시 만들어서 줄였다 키워도 화질은 그대로)
    private func sizePicker(_ img: WriteImage) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("사진 크기").font(fonts.styleFont(.headline))
            Text(sizeInfo(img)).font(fonts.styleFont(.caption)).foregroundStyle(.secondary)
            Divider().padding(.vertical, 4)
            ForEach(WriteImageSize.allCases) { opt in
                Button {
                    model.setImageSize(opt, for: img.id)
                    sizePickBlockID = nil
                } label: {
                    HStack {
                        Text(opt.label)
                        Spacer(minLength: 16)
                        if img.size == opt { Image(systemName: "checkmark").foregroundStyle(DCTheme.accent) }
                    }
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if img.originalData == nil {
                Text("원본이 없는 사진이라 지금보다 크게는 못 키워요").font(fonts.styleFont(.caption2)).foregroundStyle(.secondary).padding(.top, 4)
            }
        }
        .padding(16)
        .frame(width: 250)
        .popoverAdaptationCompat()
    }

    private func sizeInfo(_ img: WriteImage) -> String {
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(img.data.count), countStyle: .file)
        guard let p = img.preview else { return bytes }
        return "지금 \(Int(p.size.width))×\(Int(p.size.height)) · \(bytes)"
    }

    private func imageBlock(_ img: WriteImage, blockID: UUID) -> some View {
        let isDccon = img.label == "디시콘" && img.pairedStickers == nil
        return imagePicture(img)
            // 디시콘은 실제 크기(작게), 사진은 넓게
            .frame(maxWidth: isDccon ? 110 : 300, maxHeight: isDccon ? 110 : 420, alignment: .leading)
            // 사진을 누르면 이 사진의 업로드 크기를 고름 (아래 X·배지 등은 위에 얹혀 있어 먼저 눌림. 끌기·밀어 삭제와는 길게 누르기·18pt 이동으로 구분됨)
            .contentShape(Rectangle())
            .onTapGesture { if img.isResizable { sizePickBlockID = blockID } }
            .popover(isPresented: Binding(get: { sizePickBlockID == blockID },
                                          set: { if !$0 && sizePickBlockID == blockID { sizePickBlockID = nil } })) {
                sizePicker(img)
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    withAnimation { session.removeBlock(blockID) }
                } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.45), in: Circle())
                }
                .padding(8)
            }
            .overlay {
                // 유튜브·동영상 미리보기엔 재생 표시
                if img.preview != nil, img.label == "유튜브" || img.label == "동영상" {
                    Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                        .background(.black.opacity(0.5), in: Circle())
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topLeading) {
                if img.isAuto {
                    Text("자짤").font(fonts.styleFont(.caption, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.black.opacity(0.45), in: Capsule())
                        .padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                // 지금 적용된 크기 (기본 크기와 다르게 따로 정한 사진은 강조색)
                if img.isResizable, let size = img.size {
                    Text(size.short).font(fonts.styleFont(.caption2, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(size.rawValue == defaultImageSizeRaw ? Color.black.opacity(0.45) : DCTheme.accent.opacity(0.9), in: Capsule())
                        .padding(8)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 8)
            // 왼쪽으로 밀면 삭제
            .modifier(SwipeToDelete { withAnimation { session.removeBlock(blockID) } })
            // 길게 눌러 끌면 위치 이동
            .draggable(WriteBlockDrag(id: blockID)) {
                imagePicture(img)
                    .frame(width: 120, height: 120)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            .contextMenu {
                Button { withAnimation { session.move(blockID, before: session.blocks.first?.id) } } label: {
                    Label("맨 위로", systemImage: "arrow.up.to.line")
                }
                Button { withAnimation { session.move(blockID, before: nil) } } label: {
                    Label("맨 아래로", systemImage: "arrow.down.to.line")
                }
                Button(role: .destructive) { withAnimation { session.removeBlock(blockID) } } label: {
                    Label("빼기", systemImage: "trash")
                }
            }
    }

    // MARK: 도구줄 (키보드가 있으면 키보드 위, 없으면 맨 아래)

    private var toolbar: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    tool("photo", "사진") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)   // 키보드를 먼저 내려 시트 전환과 겹치지 않게
                        showGridPicker = true
                    }
                    tool("photo.badge.plus", "자짤") {
                        let before = session.images.count
                        model.addAutoImage()
                        if session.images.count > before { model.showToast("자짤을 넣었어요 (길게 눌러 옮길 수 있어요)") }
                    }
                    // 사진 크기: 기본 크기와 지금 넣은 사진 모두를 한 번에 (사진 하나만 바꾸려면 사진을 누름)
                    Menu {
                        Section("기본 크기 · 넣은 사진 모두에 적용") {
                            ForEach(WriteImageSize.allCases) { opt in
                                Button { model.setAllImageSizes(opt) } label: {
                                    if opt.rawValue == defaultImageSizeRaw { Label(opt.label, systemImage: "checkmark") } else { Text(opt.label) }
                                }
                            }
                        }
                    } label: {
                        VStack(spacing: 0) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 14, weight: .regular))
                            Text((WriteImageSize(rawValue: defaultImageSizeRaw) ?? .original).short)
                                .font(fonts.uiFont(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 46)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("사진 크기")
                    tool("face.smiling", "디시콘") { dismissKeyboard(); showDcconPicker = true }
                    tool("video", "동영상") { dismissKeyboard(); showVideoGrid = true }
                    tool("chart.bar", "투표") { dismissKeyboard(); showVoteCompose = true }   // 앱 투표 화면 (디시 투표 창 대신)
                    tool("rectangle.stack", "시리즈") { dismissKeyboard(); showSeriesCompose = true }   // 앱 시리즈 화면

                    Divider().frame(height: 24).padding(.horizontal, 4)

                    // 글자 꾸미기: 굵게 / 기울임 / 크기 / 색 (고른 글자, 없으면 앞으로 칠 글자)
                    tool("bold", "굵게", on: session.format.bold) { session.applyFormat { $0.bold.toggle() } }
                    tool("italic", "기울임", on: session.format.italic) { session.applyFormat { $0.italic.toggle() } }
                    tool("strikethrough", "취소선", on: session.format.strike) { session.applyFormat { $0.strike.toggle() } }
                    Button { sizeFromBody = session.editingRich; sizeAtOpen = session.format.size; showSizeSlider = true } label: {
                        toolIcon("textformat.size", on: session.format.size != RichText.baseSize)
                    }
                    .accessibilityLabel("글자 크기")
                    .popover(isPresented: $showSizeSlider) {
                        FontSizePanel(size: session.format.size,
                                      apply: { v in session.applyFormat { $0.size = v } },
                                      close: { showSizeSlider = false })
                            .popoverAdaptationCompat()
                    }
                    .onChangeCompat(of: showSizeSlider) { _, open in
                        let chosen = session.format
                        // 본문에서 열었거나 크기를 바꿨을 때만 본문으로 (열었다 그냥 닫으면 키보드를 띄우지 않음)
                        guard !open, sizeFromBody || chosen.size != sizeAtOpen else { return }
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))      // 창과 숫자 키보드가 닫힌 뒤
                            session.restoreBodyCursor(chosen)
                        }
                    }
                    Menu {
                        ForEach(RichText.colors.indices, id: \.self) { i in
                            let opt = RichText.colors[i]
                            Button { session.applyFormat { $0.colorHex = opt.hex } } label: {
                                Label {
                                    Text(opt.name)
                                } icon: {
                                    Image(uiImage: colorSwatchImage(hex: opt.hex, selected: session.format.colorHex == opt.hex))
                                }
                            }
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(session.format.colorHex.flatMap(RichText.color(hex:)).map(Color.init(uiColor:)) ?? Color.primary)
                                .frame(width: 20, height: 20)
                            Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1).frame(width: 24, height: 24)
                        }
                        .frame(width: 44, height: 46)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("글자 색")
                    // 글자 색 옆: 잘못 눌리지 않게 앞에 빈 공간을 두고 디시 원래 화면 버튼
                    Button { dismissKeyboard(); model.switchToWebWrite() } label: {
                        toolIcon("safari", on: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("디시 원래 화면으로 쓰기")
                    .padding(.leading, 44)
                }
                .padding(.horizontal, 6)
                .padding(.trailing, 34)
            }
            // 오른쪽 끝에서 잘린 아이콘 조각이 커서처럼 보이지 않게 흐리게 사라지게
            .mask {
                HStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 40)
                }
            }
            Divider().frame(height: 24)
            if keyboardUp {
                // 제목 ⇄ 내용 이동 (웹 글쓰기의 < > 와 같음)
                Button { moveWriteFocus(forward: false) } label: {
                    toolIcon("chevron.left", on: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("제목으로")
                Button { moveWriteFocus(forward: true) } label: {
                    toolIcon("chevron.right", on: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("내용으로")
                Button { dismissKeyboard() } label: {
                    toolIcon("keyboard.chevron.compact.down", on: false)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 50)
        .background(Color(uiColor: Self.toolbarBackground).ignoresSafeArea(edges: (UIDevice.current.userInterfaceIdiom == .phone && !BrowserView.hasSideColumnOnly) ? [.bottom, .leading, .trailing] : .bottom))
    }

    /// 다크모드 배경: 디시 화면(다크모드)과 같은 회색 (기본 검정이 너무 어두워서)
    private static let pageBackground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x27/255, green: 0x27/255, blue: 0x29/255, alpha: 1) : .systemBackground }
    private static let toolbarBackground = UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0x33/255, green: 0x33/255, blue: 0x36/255, alpha: 1) : .systemGray5 }

    /// 도구줄 아이콘: 모양이 달라도(배지 달린 아이콘 등) 같은 크기·같은 높이로
    /// 그림 크기에 맞춰 늘리지 않고 같은 글자 크기로 그려서, 아이콘마다 선 굵기·크기가 같게
    /// 자짤(photo.badge.plus)은 사진 아이콘을 그대로 두고 '+' 배지만 얹어서 사진 버튼과 줄이 딱 맞게
    private func toolIcon(_ icon: String, on: Bool) -> some View {
        Group {
            if icon == "photo.badge.plus" {
                Image(systemName: "photo")
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .background(Circle().fill(Color(uiColor: .systemGray5)).padding(-1.5))
                            .offset(x: 5, y: 4)
                    }
            } else {
                Image(systemName: icon)
            }
        }
            .font(fonts.uiFont(size: 20, weight: .regular))
            .frame(width: 44, height: 46)
            .foregroundStyle(on ? AnyShapeStyle(DCTheme.accent) : AnyShapeStyle(.secondary))
            .background(on ? DCTheme.accent.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }

    private func tool(_ icon: String, _ label: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { toolIcon(icon, on: on) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    /// SwiftUI Menu는 SF Symbol의 foregroundStyle을 무시하고 템플릿 색으로 덮어쓰므로, 실제 색상을 담은 original UIImage로 생성
    private func colorSwatchImage(hex: String?, selected: Bool) -> UIImage {
        let size = CGSize(width: 20, height: 20)
        let fill: UIColor = hex.flatMap(RichText.color(hex:)) ?? (colorScheme == .dark ? .white : .black)
        let stroke: UIColor = (colorScheme == .dark ? UIColor.white : UIColor.black).withAlphaComponent(0.22)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            let path = UIBezierPath(ovalIn: rect)
            fill.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = 1
            path.stroke()
            if selected {
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                fill.getRed(&r, green: &g, blue: &b, alpha: &a)
                let luminance = 0.299 * r + 0.587 * g + 0.114 * b
                let checkColor: UIColor = luminance > 0.65 ? .black : .white
                let cfg = UIImage.SymbolConfiguration(pointSize: 10, weight: .bold)
                if let check = UIImage(systemName: "checkmark", withConfiguration: cfg)?
                    .withTintColor(checkColor, renderingMode: .alwaysOriginal) {
                    let cs = check.size
                    check.draw(in: CGRect(x: (size.width - cs.width) / 2,
                                          y: (size.height - cs.height) / 2,
                                          width: cs.width, height: cs.height))
                }
            }
        }
        return img.withRenderingMode(.alwaysOriginal)
    }

    /// 금지어 자리로 가서 그 글자만 선택: 제목이면 제목 칸, 본문이면 그 글자 칸. 키보드가 올라오는 시간을 조금 기다린 뒤 선택
    private func applyBannedSpot() {
        guard let spot = session.bannedSpot else { return }
        switch spot {
        case .title(let r):
            focus = .title
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard let tf = NativeTextSelect.focusedTextField() else { return }
                NativeTextSelect.select(r, in: tf)
                NativeTextSelect.revealSelection(in: tf)
            }
        case .body(let id, let r):
            focus = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard let tv = session.registeredTextView(of: id) else { return }
                tv.becomeFirstResponder()
                NativeTextSelect.select(r, in: tv)
                NativeTextSelect.revealSelection(in: tv)
            }
        }
    }

    private var submittingCover: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                Text(session.hasNewImages ? "사진을 올리고 등록하는 중…" : "등록하는 중…").font(fonts.styleFont(.subheadline))
                if showSubmitCancel {
                    // 등록이 오래 걸릴 때 강제로 나가기
                    Text("오래 걸리고 있어요").font(fonts.styleFont(.footnote)).foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        Button { submitChoice = .retry } label: {
                            Text("재시도")
                                .font(fonts.styleFont(.subheadline, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .background(DCTheme.navy, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        Button { submitChoice = .cancel } label: {
                            Text("글쓰기 취소")
                                .font(fonts.styleFont(.subheadline, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18).padding(.vertical, 8)
                                .background(Color.red, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .transition(.opacity)
                }
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .animation(.easeOut(duration: 0.2), value: showSubmitCancel)
            .task {
                showSubmitCancel = false
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { showSubmitCancel = true }
            }
            .onDisappear { showSubmitCancel = false }
        }
    }

    // MARK: 사진 고르기

    /// 앱 전용 사진 고르기에서 고른 사진 (고른 순서대로 글 끝에)
    private func loadAssets(_ assets: [PHAsset]) {
        guard !assets.isEmpty else { return }
        let size = WriteImageSize.current
        Task {
            var added: [WriteImage] = []
            defer { loadingMedia = nil }
            for (i, asset) in assets.enumerated() {
                loadingMedia = "사진 불러오는 중 \(i + 1)/\(assets.count)"
                guard let raw = await PhotoGridPicker.loadData(asset) else { continue }
                guard let img = await Task.detached(operation: { NativeWriteSession.prepareWriteImage(from: raw, size: size) }).value else { continue }
                added.append(img)
            }
            if added.count < assets.count { model.showToast("사진 \(assets.count - added.count)장을 불러오지 못했어요") }
            withAnimation { session.addImages(added) }
        }
    }

    /// 앱 전용 고르기에서 고른 동영상
    private func loadVideo(_ assets: [PHAsset]) {
        guard let asset = assets.first else { return }
        guard session.movieCount < 3 else { model.showToast("동영상은 최대 3개까지 넣을 수 있어요"); return }
        loadingMedia = "동영상 준비 중…"
        Task {
            let file = await PhotoGridPicker.loadMovie(asset)
            loadingMedia = nil
            guard let file else { model.showToast("영상을 가져오지 못했어요"); return }
            guard model.nativeWrite === session, session.movieCount < 3 else { try? FileManager.default.removeItem(at: file); return }
            model.startMovie(file, in: session)
        }
    }

    /// 카메라로 찍은 사진 (글 끝에 붙임)
    private func loadCaptured(_ image: UIImage) {
        let size = WriteImageSize.current
        Task {
            guard let raw = image.jpegData(compressionQuality: 0.95),
                  let w = await Task.detached(operation: { NativeWriteSession.prepareWriteImage(from: raw, size: size) }).value else {
                model.showToast("찍은 사진을 불러오지 못했어요")
                return
            }
            withAnimation { session.addImages([w]) }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        photoItems = []
        let size = WriteImageSize.current
        Task {
            var added: [WriteImage] = []
            for item in items {
                guard let raw = try? await item.loadTransferable(type: Data.self) else { continue }
                guard let img = await Task.detached(operation: { NativeWriteSession.prepareWriteImage(from: raw, size: size) }).value else { continue }
                added.append(img)
            }
            // 글 끝에 붙임 → 길게 눌러 끌어서 글 위로 옮길 수 있음
            withAnimation { session.addImages(added) }
        }
    }
}

private extension View {
    /// 상단 테마색 위의 입력 상자 (공식 앱처럼 흰색, 다크모드에서는 어두운 회색)
    func headerBox() -> some View { modifier(HeaderBoxStyle()) }
}

private struct HeaderBoxStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        content
            .font(FontStore.shared.uiFont(size: 16))
            .foregroundStyle(dark ? Color.white : Color.black)
            .tint(dark ? Color.white : DCTheme.navy)
            .padding(.horizontal, 10)
            .frame(height: 38)
            .background(dark ? Color(white: 0.17) : Color.white, in: RoundedRectangle(cornerRadius: 3))
    }
}


// MARK: - 디시콘 고르기 (앱 화면)

struct DcconTab: Identifiable, Hashable {
    let idx: String
    let folder: String
    let name: String
    let thumb: URL?
    var id: String { idx + "|" + folder }
}

/// 디시콘 목록 순서·숨김 설정 (댓글·글쓰기 디시콘 창 공통, 프로필별 저장)
enum DcconOrderStore {
    static let orderKey = "dcconTabOrder"
    static let hiddenKey = "dcconTabHidden"
    static let changed = Notification.Name("DCApp.DcconOrderChanged")
    /// 디시의 사용 설정이 바뀜 → 디시콘 창이 목록을 새로 받음
    static let serverChanged = Notification.Name("DCApp.DcconServerChanged")

    static var order: [String] {
        get { (Profile.defaults.array(forKey: orderKey) as? [String]) ?? [] }
        set { Profile.defaults.set(newValue, forKey: orderKey) }
    }

    static var hidden: Set<String> {
        get { Set((Profile.defaults.array(forKey: hiddenKey) as? [String]) ?? []) }
        set { Profile.defaults.set(Array(newValue), forKey: hiddenKey) }
    }

    static func sorted(_ tabs: [DcconTab], includeHidden: Bool = false) -> [DcconTab] {
        let saved = order
        let hiddenSet = hidden
        var rank: [String: Int] = [:]
        for (i, id) in saved.enumerated() where rank[id] == nil { rank[id] = i }
        var ordered = tabs.filter { rank[$0.id] != nil }.sorted { rank[$0.id]! < rank[$1.id]! }
        // 순서를 저장한 뒤 새로 생긴 디시콘(구매한 것 등)은 디시가 준 순서 그대로 맨 앞('최근' 다음)에. 맨 끝에 붙이면 없는 것처럼 보임
        let fresh = tabs.filter { rank[$0.id] == nil }
        if ordered.isEmpty { ordered = fresh }
        else { ordered.insert(contentsOf: fresh, at: ordered.first?.idx == "0" ? 1 : 0) }
        // '최근 사용'은 저장한 순서와 상관없이 항상 맨 앞
        if let at = ordered.firstIndex(where: { $0.idx == "0" }), at > 0 { ordered.insert(ordered.remove(at: at), at: 0) }
        return includeHidden ? ordered : ordered.filter { !hiddenSet.contains($0.id) }
    }

    /// 디시콘 창의 탭: 최근 사용 → 표시하는 즐겨찾기 폴더 → 디시콘 팩
    static func pickerTabs(_ raw: [DcconTab]) -> [DcconTab] {
        var list = sorted(raw)
        list.insert(contentsOf: DcconFavorites.tabs, at: list.first?.idx == "0" ? 1 : 0)
        return list
    }

    static func save(order newOrder: [String], hidden newHidden: Set<String>) {
        order = newOrder
        hidden = newHidden
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func reset() {
        Profile.defaults.removeObject(forKey: orderKey)
        Profile.defaults.removeObject(forKey: hiddenKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

/// 구입한 디시콘의 사용 설정 (디시 계정에 저장됨)
struct DcconSetting {
    let account: String?
    let editToken: String
    let use: [DcconTab]
    let notUse: [DcconTab]
    let max: Int
    /// 사용 중 목록을 빠짐없이 읽었는지 (아니면 저장하지 않음)
    let complete: Bool
    /// 구조 요약 (문제를 알릴 때 복사)
    let shape: String
}

/// 디시콘 설정 시트 (공식 앱처럼 구입 목록 전체를 체크·순서 변경). 디시에서 목록을 못 읽으면 이 기기에서의 순서·숨김만 바꿈
struct DcconOrderSheet: View {
    let rawTabs: [DcconTab]
    let model: WebViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var list: [DcconTab] = []
    @State private var hiddenSet: Set<String> = []
    @State private var showInitialCopy = false
    @State private var server: DcconSetting?
    @State private var loading = true
    @State private var saving = false
    @State private var message: String?
    @State private var copied = false
    @State private var editingFolder: DcconFavoriteFolder?
    @State private var favoriteMessage: String?

    /// 상한(0 = 화면에 없음)보다 많이 쓰는 계정은 해제·순서 변경은 되고 추가만 안 됨
    private func countText(_ max: Int) -> String {
        if max <= 0 { return "사용 중 \(checked)개" }
        if checked > max { return "사용 중 \(checked) / \(max) · 해제·순서 변경은 가능, 추가는 \(max)개 미만일 때" }
        return "사용 중 \(checked) / \(max)"
    }

    private static let recentID = "0|"
    /// 체크된 디시콘 수 ('최근' 칸은 앱에만 있는 것이라 세지 않음)
    private var checked: Int { list.filter { $0.idx != "0" && !hiddenSet.contains($0.id) }.count }

    var body: some View {
        NavigationStack {
            List {
                DcconFavoriteSection(editing: $editingFolder, message: $favoriteMessage)
                Section {
                    if loading {
                        HStack { Text("구입 목록을 불러오는 중…"); Spacer(); ProgressView() }
                    }
                    ForEach(list) { t in
                        let isHidden = hiddenSet.contains(t.id)
                        HStack(spacing: 12) {
                            Button { toggle(t) } label: {
                                Image(systemName: isHidden ? "square" : "checkmark.square.fill")
                                    .font(.system(size: 20))
                                    .foregroundStyle(isHidden ? Color.secondary : DCTheme.accent)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("\(t.idx == "0" ? "최근 사용" : t.name) \(isHidden ? "사용 안 함" : "사용")")
                            if t.idx == "0" {
                                Image(systemName: "clock")
                                    .font(.system(size: 18))
                                    .frame(width: 32, height: 32)
                            } else {
                                DcconThumb(url: t.thumb)
                                    .frame(width: 32, height: 32)
                            }
                            Text(t.idx == "0" ? "최근 사용" : t.name)
                                .foregroundStyle(isHidden ? .secondary : .primary)
                                .lineLimit(1)
                            Spacer()
                        }
                        .opacity(isHidden ? 0.6 : 1)
                        .moveDisabled(t.idx == "0")      // '최근 사용'은 맨 위에 고정
                    }
                    .onMove { from, to in
                        // 다른 팩을 '최근 사용' 위로 끌어도 그 아래에 놓임
                        list.move(fromOffsets: from, toOffset: list.first?.idx == "0" ? max(to, 1) : to)
                    }
                } footer: {
                    if let server {
                        Text(countText(server.max) + "\n체크한 디시콘만 디시콘 창에 나와요. 저장하면 디시 계정 설정이 바뀌어 디시 웹·공식 앱에도 적용돼요. 오른쪽 손잡이(≡)로 순서를 바꿀 수 있어요."
                             + (server.complete ? "" : "\n목록을 정확히 읽지 못해 저장을 막았어요. 아래 '진단 복사'를 눌러 알려 주세요."))
                    } else if !loading {
                        Text("구입 목록을 불러오지 못해 지금 쓰는 디시콘만 보여요. 체크 해제하면 이 기기의 디시콘 창에서만 숨겨져요.")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if let server, !server.complete, !server.shape.isEmpty {
                    let shape = server.shape
                    Button(copied ? "진단을 복사했어요" : "진단 복사") {
                        UIPasteboard.general.string = shape
                        copied = true
                    }
                    .font(.footnote)
                    .padding(.vertical, 6)
                }
            }
            .environment(\.editMode, .constant(.active))
            .modifier(DcconFavoriteSheets(model: model, editing: $editingFolder, message: $favoriteMessage))
            .navigationTitle("디시콘 설정")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("취소") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button("초기화") { fill() }
                        if saving {
                            ProgressView()
                        } else {
                            Button("저장") { save() }
                                .fontWeight(.bold)
                                .disabled(loading || server?.complete == false)
                        }
                    }
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .alert("디시콘 설정", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil; showInitialCopy = false } })) {
                if showInitialCopy, let server {
                    Button("변경 전 목록 복사") {
                        UIPasteboard.general.string = server.use.enumerated().map { "\($0.offset + 1). \($0.element.name) (\($0.element.idx))" }.joined(separator: "\n")
                    }
                }
                Button("확인", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
        .sheetUnderBlueBar(medium: false)
        .presentationBackgroundCompat(Color(uiColor: .systemGroupedBackground))      // 뒤의 글·사진이 비치지 않게
        .task {
            fill()
            server = await model.dcconSetting()
            fill()
            loading = false
        }
    }

    /// 화면 목록 채우기: 디시에서 읽었으면 사용 중(디시 순서) + 미사용, 아니면 지금 탭
    private func fill() {
        let hidden = DcconOrderStore.hidden
        guard let server else {
            list = DcconOrderStore.sorted(rawTabs, includeHidden: true)
            hiddenSet = hidden
            return
        }
        var items = server.use + server.notUse.filter { n in !server.use.contains { $0.idx == n.idx } }
        // '최근' 칸은 앱에만 있음: 항상 맨 위
        if let recent = rawTabs.first(where: { $0.idx == "0" }) { items.insert(recent, at: 0) }
        list = items
        hiddenSet = Set(server.notUse.map(\.id)).union(hidden.intersection(items.map(\.id)))
    }

    private func toggle(_ t: DcconTab) {
        if hiddenSet.contains(t.id) {
            if let server, server.max > 0, t.idx != "0", checked >= server.max { message = "\(server.max)개까지 쓸 수 있어요. 다른 디시콘을 먼저 해제해 주세요."; return }
            hiddenSet.remove(t.id)
        } else if t.idx == "0" || checked > 1 {
            hiddenSet.insert(t.id)
        } else {
            message = "1개 이상은 골라야 해요."
        }
    }

    private func save() {
        let order = list.map(\.id)
        guard let server else {
            DcconOrderStore.save(order: order, hidden: hiddenSet)
            dismiss()
            return
        }
        let packages = list.filter { $0.idx != "0" && !hiddenSet.contains($0.id) }.map(\.idx)
        saving = true
        Task {
            let error = await model.dcconSaveSetting(packages, initial: server)
            saving = false
            if let error { showInitialCopy = true; message = error; return }
            // 사용 여부는 이제 디시에 있음 → 기기에는 순서와 '최근' 칸 숨김만
            DcconOrderStore.save(order: order, hidden: hiddenSet.intersection([Self.recentID]))
            NotificationCenter.default.post(name: DcconOrderStore.serverChanged, object: nil)
            dismiss()
        }
    }
}

struct DcconItem: Identifiable, Hashable {
    let pkg: String
    let detail: String
    let alt: String
    let src: URL?
    var id: String { pkg + "-" + detail }
}

/// 디시콘 그림 불러오기 (디시 이미지 서버는 Referer가 있어야 보여줌) — 한 번 받은 건 기억
@MainActor
final class DcconImageCache {
    static let shared = DcconImageCache()
    private let datas = NSCache<NSURL, NSData>()
    private let stills = NSCache<NSURL, UIImage>()
    private let moving = NSCache<NSURL, UIImage>()      // 목록용 작은 움직이는 그림

    func still(_ url: URL) -> UIImage? { stills.object(forKey: url as NSURL) }

    func load(_ url: URL) async -> UIImage? {
        if let img = stills.object(forKey: url as NSURL) { return img }
        guard let data = await data(url), let img = UIImage(data: data) else { return nil }   // 목록은 첫 장만 (가볍게)
        stills.setObject(img, forKey: url as NSURL)
        return img
    }

    func movingCached(_ url: URL) -> UIImage? { moving.object(forKey: url as NSURL) }

    /// 목록 썸네일: 움직이는 디시콘은 작게 줄인 프레임으로 움직이게 (움직이지 않는 그림이면 nil)
    func thumbAnimated(_ url: URL) async -> UIImage? {
        if let m = moving.object(forKey: url as NSURL) { return m }
        guard let data = await data(url) else { return nil }
        let img = await Task.detached { Self.decodeSmall(data) }.value
        if let img { moving.setObject(img, forKey: url as NSURL) }
        return img
    }

    nonisolated private static func decodeSmall(_ data: Data) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let n = CGImageSourceGetCount(src)
        if n <= 1 { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                     kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: 200]
        var frames: [UIImage] = []
        var total = 0.0
        for i in 0..<min(n, 80) {
            guard let cg = CGImageSourceCreateThumbnailAtIndex(src, i, opts as CFDictionary) else { continue }
            frames.append(UIImage(cgImage: cg))
            let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let d = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            total += d < 0.02 ? 0.1 : d
        }
        return frames.count > 1 ? UIImage.animatedImage(with: frames, duration: total) : nil
    }

    /// 글에 넣을 때 미리보기: 움직이는 디시콘은 움직이게
    func animated(_ url: URL) async -> UIImage? {
        guard let data = await data(url) else { return nil }
        return await Task.detached { ImageViewer.decode(data) }.value
    }

    private func data(_ url: URL) async -> Data? {
        if let d = datas.object(forKey: url as NSURL) { return d as Data }
        var req = URLRequest(url: url)
        req.setValue("https://m.dcinside.com/", forHTTPHeaderField: "Referer")
        guard let (d, _) = try? await URLSession.shared.data(for: req) else { return nil }
        datas.setObject(d as NSData, forKey: url as NSURL)
        return d
    }
}

struct DcconThumb: View {
    let url: URL?
    var animated = false      // 디시콘 목록 칸에서만 움직이게 (탭 아이콘은 정지)
    @State private var img: UIImage?
    @State private var moving: UIImage?

    var body: some View {
        Group {
            if let moving { AnimatedImageView(image: moving).allowsHitTesting(false) }   // 움짤 그림이 버튼 터치를 가로채지 않게
            else if let img { Image(uiImage: img).resizable().scaledToFit() }
            else { Color(uiColor: .secondarySystemBackground).overlay { ProgressView().controlSize(.small) } }
        }
        .contentShape(Rectangle())
        .task(id: url) {
            guard let url else { return }
            moving = animated ? DcconImageCache.shared.movingCached(url) : nil
            img = DcconImageCache.shared.still(url)
            if img == nil { img = await DcconImageCache.shared.load(url) }
            if animated, moving == nil { moving = await DcconImageCache.shared.thumbAnimated(url) }
        }
    }
}

struct DcconPickerSheet: View {
    @ObservedObject var fonts = FontStore.shared
    let model: WebViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var rawTabs: [DcconTab] = []
    @State private var tabs: [DcconTab] = []
    @State private var showOrder = false
    @State private var current = ""
    @State private var items: [DcconItem] = []
    @State private var loading = true
    @State private var failed = false
    @State private var inserting: String?
    @State private var insertion: Task<Void, Never>?
    @State private var doubleOn = false
    @State private var firstPick: DcconItem?      // 더블콘: 먼저 고른 것 (꾹 누름 즐겨찾기 막대 겸용)
    @State private var autoDouble = false      // 꾹 눌러서 더블콘이 켜짐 → 닫으면 다시 끔
    @State private var bigOn = false
    @State private var bigStatus: DcconBigStatus?
    @State private var bigNotice = false
    @State private var bigChecking = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !tabs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(tabs) { t in
                                Button { select(t) } label: {
                                    DcconTabIcon(tab: t)
                                    .frame(width: 36, height: 36)
                                    .padding(5)
                                    .background(current == t.idx ? DCTheme.accent.opacity(0.18) : .clear,
                                                in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(t.idx == "0" ? "최근 사용" : t.name)
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 8)
                    }
                    Divider()
                }
                optionRow
                    .padding(.horizontal, 12).padding(.top, 8)
                if let first = firstPick {
                    DcconPickBar(item: first, hint: "두 번째를 고르면 글에 들어가요") { closeFirst() }
                        .padding(.horizontal, 12).padding(.top, 6)
                }
                ScrollView {
                    if loading {
                        ProgressView().padding(40)
                    } else if items.isEmpty {
                        Text(failed ? "디시콘 목록을 불러오지 못했어요" : (CredentialStore.currentAccountID == nil ? "로그인하면 보유한 디시콘을 쓸 수 있어요" : "디시콘이 없어요"))
                            .foregroundStyle(.secondary).padding(40)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                            ForEach(items) { it in
                                DcconStickerCell(item: it, size: 72, busy: inserting == it.id,
                                                 tap: { if inserting == nil { pick(it) } }, hold: { hold(it) })
                            }
                        }
                        .padding(12)
                    }
                }
            }
            .disabled(inserting != nil)
            .overlay(alignment: .bottom) { NativeWriteToast(model: model).padding(.bottom, 16) }
            .navigationTitle(tabs.first(where: { $0.idx == current }).map { $0.idx == "0" ? "최근 사용" : $0.name } ?? "디시콘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { insertion?.cancel(); dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    if !rawTabs.isEmpty {
                        Button { showOrder = true } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .disabled(inserting != nil)
                        .accessibilityLabel("디시콘 순서 설정")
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
        .onDisappear { insertion?.cancel() }
        .sheetUnderBlueBar(medium: true)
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

    /// 더블콘(두 개를 나란히)·대왕콘(크게) 고르기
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

    /// 꾹 누름: 더블콘을 켜고 첫 번째 칸에 넣음 (글에 넣지 않음, 즐겨찾기 막대 겸용)
    private func hold(_ it: DcconItem) {
        guard inserting == nil else { return }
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
        inserting = it.id
        let first = doubleOn ? firstPick : nil
        let big = bigOn
        insertion = Task {
            // 성공·실패·시간 초과·취소 어느 쪽이든 고르기 잠금을 풂
            defer { inserting = nil; insertion = nil }
            // 미리보기 다운로드가 사용 확인을 막지 않게 한다. 캐시 미스는 appendBlocks가 채운다.
            let ok = await model.insertDccon(it, first: first, big: big)
            if ok {
                firstPick = nil
                dismiss()
            }
        }
    }
}

/// 앱 글쓰기 화면 위 안내 문구 — 안내만 지켜보게 따로 떼어 둠 (글 쓰는 화면이 쓸데없이 다시 그려지지 않게)
private struct NativeWriteToast: View {
    @ObservedObject var model: WebViewModel

    var body: some View {
        Group {
            if let toast = model.toast {
                ToastBubble(text: toast)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: model.toast)
        .allowsHitTesting(false)
    }
}


/// 사진 칸을 왼쪽으로 밀면 삭제 (끝까지 밀거나 충분히 밀고 놓으면 지워짐, 덜 밀면 제자리로)
private struct SwipeToDelete: ViewModifier {
    let onDelete: () -> Void
    @State private var dx: CGFloat = 0
    @State private var active = false
    private let threshold: CGFloat = 90

    func body(content: Content) -> some View {
        content
            .offset(x: dx)
            .background(alignment: .trailing) {
                if dx < -4 {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxHeight: .infinity)
                        .frame(width: max(-dx, 0))
                        .background(Color.red.opacity(min(1, -dx / threshold) * 0.9), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.vertical, 8)
                        .padding(.trailing, 8)
                        .clipped()
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { v in
                        let h = v.translation.width, vt = v.translation.height
                        if !active { guard h < 0, abs(h) > abs(vt) * 1.6 else { return }; active = true }
                        dx = min(0, h)
                    }
                    .onEnded { v in
                        defer { active = false }
                        guard active else { return }
                        if v.translation.width < -threshold || v.predictedEndTranslation.width < -220 {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            withAnimation(.easeOut(duration: 0.15)) { dx = -400 }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { onDelete() }
                        } else {
                            withAnimation(.spring(duration: 0.25)) { dx = 0 }
                        }
                    }
            )
    }
}
