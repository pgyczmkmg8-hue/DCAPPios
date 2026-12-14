import SwiftUI
import UIKit

// MARK: - 앱 글쓰기 글자 꾸미기 (크기·색·굵게·기울임)
// 글자 칸은 UITextView(NSAttributedString)로 쓰고, 등록할 때 디시 편집기용 HTML로 바꿈

/// 지금 커서(또는 고른 글자)의 꾸미기 상태
struct RichFormat: Equatable {
    var bold = false
    var italic = false
    var strike = false
    var size: CGFloat = RichText.baseSize
    var colorHex: String? = nil
}

enum RichText {
    /// 기본 글자 크기. 고른 숫자를 그대로 디시에 px로 보내고, 기본 크기면 크기 선언을 넣지 않음
    static let baseSize: CGFloat = 15
    /// 직접 고를 수 있는 글자 크기 범위 (슬라이더·숫자 입력·프리셋 공통)
    static let minSize: CGFloat = 10
    static let maxSize: CGFloat = 96
    /// 글자 크기 창의 바로 지정 버튼
    static let sizePresets: [CGFloat] = [12, 15, 24, 36, 48, 72, 96]
    static func clampSize(_ s: CGFloat) -> CGFloat { min(max(s.rounded(), minSize), maxSize) }
    /// 글자 색 고르기 (nil = 기본색)
    static let colors: [(name: String, hex: String?)] = [
        ("기본", nil), ("빨강", "#e53935"), ("주황", "#fb8c00"), ("노랑", "#f9a825"), ("초록", "#43a047"),
        ("파랑", "#1e88e5"), ("남색", "#3949ab"), ("보라", "#8e24aa"), ("회색", "#9e9e9e"),
    ]

    // 앱이 따로 기억하는 값 (HTML로 바꿀 때 씀)
    static let sizeKey = NSAttributedString.Key("dcappSize")
    static let colorKey = NSAttributedString.Key("dcappColor")

    static var baseAttributes: [NSAttributedString.Key: Any] { attributes(for: RichFormat()) }

    static func attributes(for f: RichFormat) -> [NSAttributedString.Key: Any] {
        var font = UIFont.systemFont(ofSize: f.size, weight: f.bold ? .bold : .regular)
        if f.italic, let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            font = UIFont(descriptor: d, size: f.size)
        }
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: f.colorHex.flatMap(color(hex:)) ?? UIColor.label]
        if f.size != baseSize { a[sizeKey] = NSNumber(value: Double(f.size)) }
        if f.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let hex = f.colorHex { a[colorKey] = hex }
        return a
    }

    static func format(from a: [NSAttributedString.Key: Any]) -> RichFormat {
        var f = RichFormat()
        if let font = a[.font] as? UIFont {
            let t = font.fontDescriptor.symbolicTraits
            f.bold = t.contains(.traitBold)
            f.italic = t.contains(.traitItalic)
            f.size = font.pointSize
        }
        if let n = a[sizeKey] as? NSNumber { f.size = CGFloat(n.doubleValue) }
        if let n = a[.strikethroughStyle] as? Int { f.strike = n != 0 }
        f.colorHex = a[colorKey] as? String
        return f
    }

    nonisolated static func color(hex: String) -> UIColor? {
        let s = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return UIColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                       blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    static func plain(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: baseAttributes) }

    /// 임시저장용: 기본 모양과 다른 구간만 뽑음 (꾸밈이 없으면 nil)
    static func draftRuns(_ text: NSAttributedString) -> [DraftRun]? {
        var runs: [DraftRun] = []
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { a, r, _ in
            let f = format(from: a)
            guard f != RichFormat() else { return }
            let run = DraftRun(start: r.location, length: r.length, bold: f.bold ? true : nil, italic: f.italic ? true : nil, strike: f.strike ? true : nil,
                               size: f.size != baseSize ? Double(f.size) : nil, color: f.colorHex)
            // 모양이 같은 이웃 구간은 하나로 (글꼴 대체 등으로 잘게 나뉜 경우)
            if var last = runs.last, last.start + last.length == run.start,
               last.bold == run.bold, last.italic == run.italic, last.strike == run.strike, last.size == run.size, last.color == run.color {
                last.length += run.length
                runs[runs.count - 1] = last
            } else {
                runs.append(run)
            }
        }
        return runs.isEmpty ? nil : runs
    }

    /// 임시저장한 글자와 꾸밈 → 글자 칸 내용. 글자 범위를 벗어난 구간은 건너뜀
    static func restore(_ text: String, runs: [DraftRun]?) -> NSAttributedString {
        let m = NSMutableAttributedString(attributedString: plain(text))
        for r in runs ?? [] {
            guard r.start >= 0, r.length > 0, r.length <= m.length, r.start <= m.length - r.length else { continue }
            var f = RichFormat()
            f.bold = r.bold ?? false
            f.italic = r.italic ?? false
            f.strike = r.strike ?? false
            if let s = r.size { f.size = clampSize(CGFloat(s)) }
            f.colorHex = r.color
            m.setAttributes(attributes(for: f), range: NSRange(location: r.start, length: r.length))
        }
        return m
    }

    /// 글자 칸 → 디시 편집기 HTML (줄마다 <p>, 꾸민 부분은 <b>·<i>·<span style>)
    static func html(_ text: NSAttributedString) -> String {
        let ns = text.string as NSString
        var out = ""
        var start = 0
        while start <= ns.length {
            var end = start
            while end < ns.length, ns.character(at: end) != 10 { end += 1 }      // \n
            let line = NSRange(location: start, length: end - start)
            if line.length == 0 {
                out += "<p><br></p>"
            } else {
                var p = ""
                text.enumerateAttributes(in: line) { a, r, _ in
                    var t = esc(ns.substring(with: r))
                    let f = format(from: a)
                    if f.italic { t = "<i>" + t + "</i>" }
                    if f.strike { t = "<strike>" + t + "</strike>" }
                    if f.bold { t = "<b>" + t + "</b>" }
                    var style: [String] = []
                    if f.size != baseSize { style.append("font-size:\(Int(f.size))px") }
                    if let hex = f.colorHex { style.append("color:\(hex)") }
                    if !style.isEmpty { t = "<span style=\"\(style.joined(separator: ";"))\">" + t + "</span>" }
                    p += t
                }
                out += "<p>" + p + "</p>"
            }
            if end >= ns.length { break }
            start = end + 1
        }
        return out
    }

    private static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "  ", with: " &nbsp;")
    }
}

/// 글자 크기 창 (도구 줄의 글자 크기 버튼): 슬라이더 · 숫자 직접 입력 · 자주 쓰는 크기
struct FontSizePanel: View {
    /// 지금 크기
    let size: CGFloat
    /// 크기 바꾸기 (범위 안으로 맞춘 값)
    let apply: (CGFloat) -> Void
    /// 숫자를 입력해 적용한 뒤 창 닫기
    let close: () -> Void

    @ObservedObject private var fonts = FontStore.shared
    @State private var input = ""
    @FocusState private var typing: Bool

    private var typed: Int? { Int(input) }

    var body: some View {
        // 가로로 눕혀 숫자 키보드까지 올라오면 다 안 들어갈 수 있어 그때만 스크롤
        ViewThatFits(in: .vertical) {
            panel
            ScrollView { panel }
        }
        .frame(width: 300)
    }

    private var panel: some View {
        VStack(spacing: 14) {
            Text("글자 크기 \(Int(size))pt")
                .font(fonts.styleFont(.headline))
            Slider(value: Binding(get: { Double(size) }, set: { apply(RichText.clampSize(CGFloat($0))) }),
                   in: Double(RichText.minSize)...Double(RichText.maxSize), step: 1)
                .accessibilityLabel("글자 크기")
            HStack(spacing: 8) {
                TextField("\(Int(RichText.minSize))~\(Int(RichText.maxSize)) 직접 입력", text: $input)
                    .keyboardType(.numberPad)
                    .focused($typing)
                    .multilineTextAlignment(.center)
                    .font(fonts.styleFont(.body))
                    .frame(height: 36)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                    .onSubmit(applyInput)      // 연결한 키보드의 엔터
                    .onChangeCompat(of: input) { _, v in
                        let digits = String(v.filter { $0.isASCII && $0.isNumber }.prefix(3))
                        if digits != v { input = digits }
                    }
                Text("pt")
                    .font(fonts.styleFont(.subheadline))
                    .foregroundStyle(.secondary)
                Button("적용", action: applyInput)
                    .font(fonts.styleFont(.subheadline, weight: .bold))
                    .buttonStyle(.borderedProminent)
                    .tint(DCTheme.accent)
                    .disabled(typed == nil)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(RichText.sizePresets, id: \.self) { preset in
                    let on = size == preset
                    Button {
                        typing = false
                        input = ""
                        apply(preset)
                    } label: {
                        Text("\(Int(preset))")
                            .font(fonts.styleFont(.subheadline, weight: on ? .bold : .regular))
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .frame(maxWidth: .infinity, minHeight: 34)
                            .background(on ? DCTheme.accent : Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(Int(preset))포인트")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Button("기본 크기로") {
                typing = false
                input = ""
                apply(RichText.baseSize)
            }
            .font(fonts.styleFont(.subheadline))
        }
        .padding(20)
    }

    private func applyInput() {
        guard let v = typed else { return }
        apply(RichText.clampSize(CGFloat(v)))      // 범위를 벗어나면 가장 가까운 값
        typing = false
        close()
    }
}

/// 글자 칸 + 안내 문구: 칸이 비어 있고 커서가 없을 때만 안내를 입력 글자와 같은 자리(줄바꿈 포함)에 그림
/// 안내는 글자가 아니라 라벨이라 저장·제출되지 않음. 커서가 들어가는 순간 바로 숨김
final class GuideTextView: UITextView {
    private let guideLabel = UILabel()
    /// 빈 칸에 보일 안내 (nil이면 안내 없음)
    var guide: String?
    /// 커서가 들어가 편집 중이면 true (안내 숨김)
    var editingNow = false { didSet { refreshGuide() } }

    init() {
        super.init(frame: .zero, textContainer: nil)
        setupGuide()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupGuide()
    }

    private func setupGuide() {
        guideLabel.numberOfLines = 0
        guideLabel.font = UIFont.systemFont(ofSize: RichText.baseSize)
        guideLabel.textColor = .placeholderText
        guideLabel.isUserInteractionEnabled = false
        addSubview(guideLabel)
    }

    /// 안내를 보여야 하는지: 안내가 있고, 글자가 하나도 없고, 편집 중이 아닐 때
    var showsGuide: Bool { guide != nil && attributedText.length == 0 && !editingNow }

    func refreshGuide() {
        let hide = !showsGuide
        if guideLabel.text != guide || guideLabel.isHidden != hide {
            guideLabel.text = guide
            guideLabel.isHidden = hide
            setNeedsLayout()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 글자가 놓이는 자리(안쪽 여백 + 줄 여백)와 같은 곳에 안내를 둠 — 여러 줄이면 줄 수만큼 높이를 잡음
        let x = textContainerInset.left + textContainer.lineFragmentPadding
        let w = max(0, bounds.width - x - textContainerInset.right - textContainer.lineFragmentPadding)
        let h = guideLabel.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        guideLabel.frame = CGRect(x: x, y: textContainerInset.top, width: w, height: h)
    }
}

/// 꾸밀 수 있는 글자 칸 (내용이 늘어나면 칸도 커짐)
struct RichTextView: UIViewRepresentable {
    let blockID: UUID
    @ObservedObject var session: NativeWriteSession
    var minLines: Int = 1
    /// 빈 칸에 보일 안내 문구 (첫 글자 칸에만 넘김, nil이면 없음)
    var guide: String? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let tv = GuideTextView()
        tv.guide = guide
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.font = UIFont.systemFont(ofSize: RichText.baseSize)
        tv.textContainerInset = UIEdgeInsets(top: 12, left: 3, bottom: 12, right: 3)
        tv.textContainer.lineFragmentPadding = 0      // 글자·커서가 제목·'내용' 자리표시와 같은 줄(왼쪽 16)에서 시작
        tv.tintColor = UIColor(DCTheme.accent)        // 커서·선택 색을 테마에 맞춤
        tv.smartQuotesType = .no
        tv.smartDashesType = .no
        tv.typingAttributes = RichText.baseAttributes
        tv.delegate = context.coordinator
        let initial = session.rich(of: blockID)
        tv.attributedText = initial
        context.coordinator.synced = initial
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // 사진 칸을 끌어다 놓을 때 글자 칸이 가로채지 않게 (놓기는 바깥 칸이 받음)
        tv.interactions.filter { $0 is UIDropInteraction }.forEach { tv.removeInteraction($0) }
        session.register(tv, for: blockID)
        tv.refreshGuide()
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        context.coordinator.parent = self
        // 세션 값이 이 칸과 마지막으로 맞춘 값 그대로면 건드리지 않음 (같은 객체인지로 판단).
        // UITextView는 넣은 값에 글꼴 대체 등 속성을 덧붙여 돌려주므로 isEqual만으로 비교하면 영영 같아지지 않아
        // 갱신 때마다 다시 넣고 → 높이 재계산 → 또 갱신되는 반복으로 앱이 멈췄음 (범위 선택 후 굵게·글자 크기)
        let want = session.rich(of: blockID)
        if want !== context.coordinator.synced {
            context.coordinator.isUpdating = true
            if !tv.attributedText.isEqual(to: want) {
                let sel = tv.selectedRange
                tv.attributedText = want
                if sel.location + sel.length <= want.length { tv.selectedRange = sel }
            }
            context.coordinator.synced = want
            context.coordinator.isUpdating = false
        }
        session.register(tv, for: blockID)
        if let g = tv as? GuideTextView {
            g.guide = guide
            g.refreshGuide()
        }
        if session.focusRequest == blockID {
            DispatchQueue.main.async {
                tv.becomeFirstResponder()
                tv.selectedRange = NSRange(location: tv.attributedText.length, length: 0)
                session.focusRequest = nil
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView tv: UITextView, context: Context) -> CGSize? {
        let w = proposal.width ?? UIScreen.main.bounds.width
        var h = tv.sizeThatFits(CGSize(width: w, height: .greatestFiniteMagnitude)).height
        // 안내 문구가 긴 경우 그 줄 수만큼 칸을 키움 (커서가 들어가 안내가 숨겨져도 칸 높이가 튀지 않게 빈 칸이면 늘 계산)
        if let g = guide, tv.attributedText.length == 0 {
            let inset = tv.textContainerInset
            let inner = w - inset.left - inset.right - 2 * tv.textContainer.lineFragmentPadding
            let gh = (g as NSString).boundingRect(with: CGSize(width: max(0, inner), height: .greatestFiniteMagnitude),
                                                  options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                  attributes: [.font: UIFont.systemFont(ofSize: RichText.baseSize)],
                                                  context: nil).height
            h = max(h, ceil(gh) + inset.top + inset.bottom)
        }
        let minH = CGFloat(minLines) * 22 + 24
        return CGSize(width: w, height: max(h, minH))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: RichTextView
        /// 이 칸과 세션이 마지막으로 맞춘 내용 (세션 쪽이 다른 객체로 바뀌었을 때만 칸에 다시 넣음)
        var synced: NSAttributedString?
        /// updateUIView / applyFormat 중 발생하는 선택 변경 콜백이 SwiftUI 상태를 재갱신하지 않도록 차단
        var isUpdating = false
        init(_ p: RichTextView) { parent = p }

        func textViewDidChange(_ tv: UITextView) {
            let now = tv.attributedText ?? NSAttributedString()
            synced = now
            parent.session.setRich(now, of: parent.blockID)
            (tv as? GuideTextView)?.refreshGuide()
        }
        func textViewDidBeginEditing(_ tv: UITextView) {
            // 커서가 들어가는 순간 안내를 숨김 (SwiftUI 갱신을 기다리지 않음)
            (tv as? GuideTextView)?.editingNow = true
            parent.session.activeBlockID = parent.blockID
            parent.session.editingRich = true
            parent.session.refreshFormat(from: tv)
        }
        func textViewDidEndEditing(_ tv: UITextView) {
            // 글자가 비어 있으면 안내를 다시 보임
            (tv as? GuideTextView)?.editingNow = false
            parent.session.editingRich = false
        }
        func textViewDidChangeSelection(_ tv: UITextView) {
            guard !isUpdating else { return }
            let s = parent.session
            DispatchQueue.main.async { [weak tv, weak s] in
                guard let tv, let s else { return }
                s.refreshFormat(from: tv)
            }
        }
    }
}
