import Foundation
import UIKit
import Vision
import CoreGraphics

/// 기기 안에서 캡차 그림 글자를 읽음 (OCR)
/// 디시 코드 그림은 진한 글자 + 연한 물결 잡음선이라 임계값으로 글자만 뽑고,
/// 글자 사이 빈 칸을 좁히거나 글자를 다시 이어 붙여 Vision이 한 줄로 읽게 함.
/// 여러 전처리 결과 중 글자 수가 맞는 것을 우선 고름.
nonisolated enum CaptchaOCR {
    /// 캡차에 나오는 글자만 남김: 영문 소문자(a-z), 숫자(0-9), 한글(음절·자모). 한자·키릴·기타 문자는 제거
    static func sanitize(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ch == "×" || ch == "✕" || ch == "╳" { out.append("x"); continue }
            guard ch.unicodeScalars.count == 1, let sc = ch.unicodeScalars.first else { continue }
            let v = sc.value
            if (48...57).contains(v) || (97...122).contains(v) {
                out.append(ch)
            } else if (65...90).contains(v) {
                if let lower = UnicodeScalar(v + 32) { out.append(Character(lower)) }
            } else if (0xAC00...0xD7A3).contains(v) || (0x1100...0x11FF).contains(v)
                        || (0x3130...0x318F).contains(v) || (0xA960...0xA97F).contains(v) || (0xD7B0...0xD7FF).contains(v) {
                out.append(ch)
            }
        }
        return out
    }

    private static func maskPixels(_ cg: CGImage, lumTh: Double) -> ([Bool], Int, Int)? {
        let w = cg.width, h = cg.height
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var ink = [Bool](repeating: false, count: w * h)
        for i in 0..<(w * h) {
            let r = Double(buf[i * 4]), g = Double(buf[i * 4 + 1]), b = Double(buf[i * 4 + 2])
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            if lum < lumTh { ink[i] = true }
        }
        return (ink, w, h)
    }

    private static func makeCG(_ px: [UInt8], _ w: Int, _ h: Int) -> CGImage? {
        guard let prov = CGDataProvider(data: Data(px) as CFData),
              let cs = CGColorSpace(name: CGColorSpace.linearGray) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: prov,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func upscale(_ small: CGImage, _ scale: Int) -> CGImage? {
        let sw = small.width * scale, sh = small.height * scale
        guard sw > 0, sh > 0 else { return nil }
        var up = [UInt8](repeating: 255, count: sw * sh)
        let cs = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(data: &up, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(small, in: CGRect(x: 0, y: 0, width: sw, height: sh))
        return makeCG(up, sw, sh)
    }

    /// 이진화로 얇은 획·틈이 사라지지 않게 회색조를 확대하고 약하게 선명화(Unsharp Mask)
    private static func sharpenedGray(_ cg: CGImage, scale: Int = 4, amount: Double = 0.9) -> CGImage? {
        let w = cg.width * scale, h = cg.height * scale
        guard w > 0, h > 0 else { return nil }
        var src = [UInt8](repeating: 255, count: w * h)
        guard let ctx = CGContext(data: &src, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var out = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let i = y * w + x
                let c = Double(src[i])
                var sum = 0.0, n = 0
                for dy in -1...1 {
                    let yy = y + dy
                    if yy < 0 || yy >= h { continue }
                    for dx in -1...1 {
                        let xx = x + dx
                        if xx < 0 || xx >= w { continue }
                        sum += Double(src[yy * w + xx]); n += 1
                    }
                }
                let v = c + amount * (c - sum / Double(max(1, n)))
                out[i] = UInt8(max(0, min(255, v.rounded())))
            }
        }
        return makeCG(out, w, h)
    }

    /// 글자 덩어리 위치와 개수 (가로 빈 칸이 5px 이하인 조각은 같은 글자로 합침)
    private static func groups(_ ink: [Bool], _ w: Int, _ h: Int) -> ([(Int, Int, Int, Int)], Int) {
        var cols = [Bool](repeating: false, count: w)
        for x in 0..<w { for y in 0..<h where ink[y * w + x] { cols[x] = true; break } }
        var runs: [(Int, Int)] = []
        var x = 0
        while x < w {
            if cols[x] {
                var j = x
                while j < w && cols[j] { j += 1 }
                runs.append((x, j)); x = j
            } else { x += 1 }
        }
        var merged: [(Int, Int)] = []
        for r in runs {
            if let last = merged.last, r.0 - last.1 <= 5 { merged[merged.count - 1] = (last.0, r.1) }
            else { merged.append(r) }
        }
        var boxes: [(Int, Int, Int, Int)] = []
        for (x0, x1) in merged {
            var y0 = h, y1 = 0
            for y in 0..<h { for xx in x0..<x1 where ink[y * w + xx] { y0 = min(y0, y); y1 = max(y1, y) } }
            boxes.append((x0, y0, x1, y1 + 1))
        }
        return (boxes, merged.count)
    }

    private static func buildCompressed(_ cg: CGImage, th: Double, maxGap: Int, keepGap: Int, scale: Int) -> CGImage? {
        guard let (ink, w, h) = maskPixels(cg, lumTh: th) else { return nil }
        var rowInk = [Bool](repeating: false, count: h)
        var cols = [Bool](repeating: false, count: w)
        for y in 0..<h { for x in 0..<w where ink[y * w + x] { rowInk[y] = true; cols[x] = true } }
        guard let y0 = rowInk.firstIndex(of: true), let yLast = rowInk.lastIndex(of: true) else { return nil }
        let top = max(0, y0 - 2), bot = min(h - 1, yLast + 2), hh = bot - top + 1
        var map: [Int?] = []
        var x = 0
        while x < w {
            if cols[x] { map.append(x); x += 1 }
            else {
                var j = x
                while j < w && !cols[j] { j += 1 }
                if j - x > maxGap { map.append(contentsOf: [Int?](repeating: nil, count: keepGap)) }
                else { for k in x..<j { map.append(k) } }
                x = j
            }
        }
        let ow0 = map.count
        guard ow0 > 0 else { return nil }
        let pad = max(4, hh / 3), ow = ow0 + pad * 2, oh = hh + pad * 2
        var out = [UInt8](repeating: 255, count: ow * oh)
        for (nx, ox) in map.enumerated() {
            guard let ox else { continue }
            for y in 0..<hh where ink[(top + y) * w + ox] { out[(pad + y) * ow + pad + nx] = 0 }
        }
        guard let small = makeCG(out, ow, oh) else { return nil }
        return upscale(small, scale)
    }

    private static func buildRuns(_ cg: CGImage, th: Double, gap: Int, scale: Int) -> CGImage? {
        guard let (ink, w, h) = maskPixels(cg, lumTh: th) else { return nil }
        let (boxes, _) = groups(ink, w, h)
        guard !boxes.isEmpty else { return nil }
        let totalW = boxes.reduce(gap) { $0 + ($1.2 - $1.0) + gap }
        let totalH = h + 20
        guard totalW > 0, totalH > 0 else { return nil }
        var out = [UInt8](repeating: 255, count: totalW * totalH)
        var ox = gap
        for (x0, y0, x1, y1) in boxes {
            for y in y0..<y1 {
                for x in x0..<x1 where ink[y * w + x] { out[(y + 10) * totalW + ox + (x - x0)] = 0 }
            }
            ox += (x1 - x0) + gap
        }
        guard let small = makeCG(out, totalW, totalH) else { return nil }
        return upscale(small, scale)
    }

    private static func ocr(_ cg: CGImage) -> (text: String, confidence: Double)? {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate
        req.usesLanguageCorrection = false
        req.recognitionLanguages = ["ko-KR", "en-US"]
        if #available(iOS 16.0, *) { req.automaticallyDetectsLanguage = true }
        req.minimumTextHeight = 0
        guard (try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])) != nil else { return nil }
        let obs = (req.results ?? []).sorted { $0.boundingBox.minX < $1.boundingBox.minX }
        let raw = obs.compactMap { $0.topCandidates(1).first?.string }.joined()
        let clean = sanitize(raw)
        guard !clean.isEmpty else { return nil }
        let confs = obs.compactMap { o -> Double? in o.topCandidates(1).first.map { Double($0.confidence) } }
        return (clean, confs.reduce(0, +) / Double(max(1, confs.count)))
    }

    static let modelKey = "machuplugin001OCRModel"
    static let minLenKey = "machuplugin001OCRMinLen"
    static let maxLenKey = "machuplugin001OCRMaxLen"
    static let retrySecondsKey = "machuplugin001OCRRetrySeconds"
    static var selectedModel: String { Profile.defaults.string(forKey: modelKey) ?? "auto" }
    /// 두 모델이 다르면 같은 그림으로 다시 검증할 최대 시간(초). 기본 3초, 1~20초.
    static var retryTimeLimit: TimeInterval {
        let v = Profile.defaults.object(forKey: retrySecondsKey) as? Int ?? 3
        return TimeInterval(max(1, min(20, v)))
    }
    static var autoLengthRange: ClosedRange<Int> {
        let lo = max(1, min(8, Profile.defaults.object(forKey: minLenKey) as? Int ?? 1))
        let hi = max(lo, min(8, Profile.defaults.object(forKey: maxLenKey) as? Int ?? 8))
        return lo...hi
    }
    static func autoLengthCheck(_ image: UIImage) -> (ok: Bool, count: Int) {
        guard let cg = image.cgImage else { return (true, 0) }
        let n = expectedGlyphCount(cg)
        if n <= 0 { return (true, 0) }
        return (autoLengthRange.contains(n), n)
    }

    /// 서버가 코드 입력칸 안내문에 알려 준 글자 수 (예: "코드 4자리 입력") → 4
    static func expectedLength(from placeholder: String) -> Int? {
        let t = placeholder.replacingOccurrences(of: " ", with: "")
        guard let re = try? NSRegularExpression(pattern: "([0-9]{1,2})(?:자리|글자|자)"),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let r = Range(m.range(at: 1), in: t) else { return nil }
        let n = Int(t[r]) ?? 0
        return n > 0 ? n : nil
    }

    /// expectedLength: 서버가 알려 준 글자 수. OCR 결과가 다르면 다른 모델·전처리로 재시도한다.
    static func recognize(_ image: UIImage, expectedLength: Int? = nil) -> String? {
        guard let cg = image.cgImage else { return nil }
        let localExpected = expectedGlyphCount(cg)
        let expected = expectedLength ?? ((localExpected > 0 && localExpected <= 8) ? localExpected : 0)
        let maxLen = max(8, min(12, expectedLength ?? 8))
        func valid(_ s: String?) -> String? {
            guard let s else { return nil }
            let cleaned = sanitize(s)
            guard !cleaned.isEmpty, cleaned.count <= maxLen else { return nil }
            if expected > 0 {
                guard cleaned.count == expected else { return nil }
                return refineCurvedGlyphs(refineNineVsG(refineLatinOrientations(cleaned, cg: cg), cg: cg), cg: cg)
            }
            return refineCurvedGlyphs(refineNineVsG(refineLatinOrientations(cleaned, cg: cg), cg: cg), cg: cg)
        }
        switch selectedModel {
        case "paddle":
            if let r = valid(PaddleOCR.recognize(image, expected: expected)) { return r }
            return valid(recognizeVision(image, expected: expected))
        case "vision":
            if let r = valid(recognizeVision(image, expected: expected)) { return r }
            return valid(PaddleOCR.recognize(image, expected: expected))
        default:
            let v = recognizeVision(image, expected: expected)
            if let r = valid(PaddleOCR.recognize(image, vision: v, expected: expected) ?? v) { return r }
            if let r = valid(v) { return r }
            return valid(PaddleOCR.recognize(image, expected: expected))
        }
    }

    // MARK: - 두 모델 동시 검증 (Vision + PaddleOCR)

    private struct OCRCGImageBox: @unchecked Sendable { let cg: CGImage }

    /// Vision 단일 이미지 인식 (전처리된 그림 그대로)
    static func visionCG(_ cg: CGImage) -> String? { ocr(cg)?.text }

    /// 9/g, 0/O, 1/l/I, 5/s, 2/z, 6/b, 8/B, p/q/d/b, u/니 처럼 헷갈리기 쉬운 글자
    private static let confusableChars = Set("9gqQ6bB8sS5zZ2oO0lI1pPdDu니")

    private static func hasConfusable(_ s: String) -> Bool {
        s.contains { confusableChars.contains($0) }
    }

    /// 재검증용 전처리 그림 목록 (원본 회색조·잘라낸 그림·여러 임계값/간격/배율)
    private static func consensusVariants(_ cg: CGImage) -> [CGImage] {
        var out: [CGImage] = []
        // 헷갈리는 글자의 획·틈(니의 1px 틈, g의 고리 등)을 살리기 위해 선명화한 회색조를 먼저
        if let crop = croppedInk(cg, pad: 6), let sh = sharpenedGray(crop, scale: 4) { out.append(sh) }
        if let sh = sharpenedGray(cg, scale: 4) { out.append(sh) }
        if let crop = croppedInk(cg, pad: 6), let up = upscale(crop, 4) { out.append(up) }
        if let up = upscale(cg, 4) { out.append(up) }
        if let crop = croppedInk(cg) { out.append(crop) }
        out.append(cg)
        let compressed: [(Double, Int, Int, Int)] = [
            (130, 8, 3, 4), (150, 8, 3, 4), (110, 8, 3, 4), (100, 8, 3, 4),
            (120, 8, 3, 4), (140, 8, 3, 4), (160, 8, 3, 4), (130, 12, 4, 4),
        ]
        for (th, maxGap, keepGap, scale) in compressed {
            if let img = buildCompressed(cg, th: th, maxGap: maxGap, keepGap: keepGap, scale: scale) { out.append(img) }
        }
        let runs: [(Double, Int)] = [(130, 8), (130, 12), (110, 8), (150, 20)]
        for (th, gap) in runs {
            if let img = buildRuns(cg, th: th, gap: gap, scale: 4) { out.append(img) }
        }
        return out
    }

    private static func runBothModels(_ cg: CGImage) async -> (vision: String?, paddle: String?) {
        let box = OCRCGImageBox(cg: cg)
        async let vision = Task.detached(priority: .userInitiated) { CaptchaOCR.visionCG(box.cg) }.value
        async let paddle = Task.detached(priority: .userInitiated) { PaddleOCR.recognizeCG(box.cg) }.value
        return await (vision, paddle)
    }

    private static func runFullModels(_ image: UIImage, expected: Int) async -> (vision: String?, paddle: String?) {
        let box = OCRImageBox(image: image)
        async let vision = Task.detached(priority: .userInitiated) { CaptchaOCR.recognizeVision(box.image, expected: expected) }.value
        async let paddle = Task.detached(priority: .userInitiated) { PaddleOCR.recognize(box.image, expected: expected) }.value
        return await (vision, paddle)
    }

    /// Vision과 PaddleOCR을 동시에 돌리고, 두 결과가 같을 때만 채택한다.
    /// 글자 수가 서버 기준과 다르거나 두 모델이 다르면 같은 전처리 그림으로 다시 돌려 합의를 재검증하고,
    /// 끝까지 합의가 없으면 두 모델·변형에서 가장 많이 나온 결과를 최후 후보로 쓴다(매번 실패 방지).
    static func recognizeVerified(_ image: UIImage, expectedLength: Int? = nil) async -> String? {
        guard let cg = image.cgImage else { return nil }
        let local = expectedGlyphCount(cg)
        let server = expectedLength.flatMap { $0 > 0 ? $0 : nil }
        // 서버 안내문에 글자 수가 없으면 그림의 글자 덩어리 수를 쓰되, 설정한 최대 글자 수로 제한(9개로 잘못 세도 8자 기준)
        let localTarget = local > 0 ? min(local, autoLengthRange.upperBound) : 0
        let target = server ?? localTarget
        let maxLen = max(8, min(12, server ?? (target > 0 ? target : 8)))
        func valid(_ s: String?) -> String? {
            guard let s else { return nil }
            let cleaned = sanitize(s)
            guard !cleaned.isEmpty, cleaned.count <= maxLen else { return nil }
            if target > 0 && cleaned.count != target { return nil }
            return refineCurvedGlyphs(refineNineVsG(refineLatinOrientations(cleaned, cg: cg), cg: cg), cg: cg)
        }
        // Paddle 모델이 없으면 Vision만으로 기존처럼 읽음
        guard PaddleOCR.isAvailable else {
            return expectedLength == nil ? recognize(image) : valid(recognizeVision(image, expected: target))
        }
        var candidates: [(text: String, weight: Double)] = []
        var confusableConsensus: [String: Int] = [:]
        func addVote(_ s: String?, _ w: Double) {
            guard let s, let v = valid(s) else { return }
            let bonus = (server == nil && local > 0 && v.count == local) ? 0.15 : 0
            candidates.append((v, w + bonus))
        }
        /// 두 모델이 완전히 같은 결과를 냈을 때. 헷갈리는 글자가 있으면 한 번 더 합의를 확인한다.
        func acceptedConsensus(_ a: String?, _ b: String?) -> String? {
            guard let v = valid(a), let p = valid(b), v == p else { return nil }
            if !hasConfusable(v) { return v }
            confusableConsensus[v, default: 0] += 1
            return confusableConsensus[v, default: 0] >= 2 ? v : nil
        }
        // 1차: 각 모델의 전체 전처리 파이프라인을 동시에
        let first = await runFullModels(image, expected: target)
        let fv = valid(first.vision), fp = valid(first.paddle)
        if let c = acceptedConsensus(fv, fp) { return c }
        addVote(fv, 1.0); addVote(fp, 1.15)
        // 2차: 같은 전처리 그림을 양쪽 모델에 동시에 넣어 합의될 때까지 설정 시간 동안 재검증
        let deadline = Date().addingTimeInterval(retryTimeLimit)
        for variant in consensusVariants(cg) {
            if Date() >= deadline { break }
            let both = await runBothModels(variant)
            let v = valid(both.vision), p = valid(both.paddle)
            if let c = acceptedConsensus(v, p) { return c }
            addVote(v, 0.55); addVote(p, 0.65)
        }
        // 끝까지 정확히 같지 않으면 글자별 가중 투표로 가장 지지받은 글자를 고름 (길이는 이미 검증됨)
        return characterVote(candidates, target: target, maxLen: maxLen)
    }

    /// 같은 길이 후보들의 글자별 가중 투표 (한 글자 차이·헷갈리는 글자에서 다수 의견 채택)
    private static func characterVote(_ candidates: [(text: String, weight: Double)], target: Int, maxLen: Int) -> String? {
        let valid = candidates.filter { !$0.text.isEmpty && $0.text.count <= maxLen }
        guard !valid.isEmpty else { return nil }
        let length: Int
        if target > 0 { length = target }
        else {
            var byLen: [Int: Double] = [:]
            for c in valid { byLen[c.text.count, default: 0] += c.weight }
            length = byLen.max { $0.value < $1.value }?.key ?? valid[0].text.count
        }
        let same = valid.filter { $0.text.count == length }
        guard !same.isEmpty else { return nil }
        let arrays = same.map { (Array($0.text), $0.weight) }
        var out = ""
        for i in 0..<length {
            var votes: [Character: Double] = [:]
            var order: [Character] = []
            for (chars, w) in arrays {
                let ch = chars[i]
                if votes[ch] == nil { order.append(ch) }
                votes[ch, default: 0] += w
            }
            guard let best = order.max(by: { (votes[$0] ?? 0) < (votes[$1] ?? 0) }) else { return nil }
            out.append(best)
        }
        return out.isEmpty ? nil : out
    }

    /// OCR 결과의 글자 수에 맞춰 글자 상자를 만듦 (니처럼 두 조각인 글자는 가장 가까운 조각부터 합침)
    private static func boxesForGlyphCount(_ ink: [Bool], _ w: Int, _ h: Int, _ count: Int) -> [(Int, Int, Int, Int)]? {
        guard count > 0 else { return nil }
        var runs: [(Int, Int)] = []
        var x = 0
        while x < w {
            var any = false
            for y in 0..<h where ink[y * w + x] { any = true; break }
            if !any { x += 1; continue }
            var j = x + 1
            while j < w {
                var col = false
                for y in 0..<h where ink[y * w + j] { col = true; break }
                if !col { break }
                j += 1
            }
            runs.append((x, j)); x = j
        }
        guard runs.count >= count else { return nil }
        while runs.count > count {
            var best = 0, bestGap = Int.max
            for i in 0..<(runs.count - 1) {
                let gap = runs[i + 1].0 - runs[i].1
                if gap < bestGap { bestGap = gap; best = i }
            }
            runs[best] = (runs[best].0, runs[best + 1].1)
            runs.remove(at: best + 1)
        }
        var boxes: [(Int, Int, Int, Int)] = []
        for (x0, x1) in runs {
            var y0 = h, y1 = 0
            for y in 0..<h { for xx in x0..<x1 where ink[y * w + xx] { y0 = min(y0, y); y1 = max(y1, y) } }
            boxes.append((x0, y0, x1, y1 + 1))
        }
        return boxes
    }

    /// 글자 상자 안의 떨어진 잉크 조각 수 (니는 ㄴ과 ㅣ가 떨어진 2조각, u는 연결된 1조각)
    private static func componentCount(_ ink: [Bool], _ w: Int, _ h: Int, _ box: (Int, Int, Int, Int)) -> Int {
        let (x0, y0, x1, y1) = box
        let bw = x1 - x0, bh = y1 - y0
        guard bw > 0, bh > 0 else { return 0 }
        var seen = [Bool](repeating: false, count: bw * bh)
        var count = 0
        let minSize = max(3, bw * bh / 120)
        for yy in 0..<bh {
            for xx in 0..<bw {
                let idx = yy * bw + xx
                if seen[idx] || !ink[(y0 + yy) * w + x0 + xx] { continue }
                seen[idx] = true
                var stack = [(xx, yy)]
                var size = 0
                while let (cx, cy) = stack.popLast() {
                    size += 1
                    for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                        let nx = cx + dx, ny = cy + dy
                        if nx < 0 || nx >= bw || ny < 0 || ny >= bh { continue }
                        let ni = ny * bw + nx
                        if seen[ni] || !ink[(y0 + ny) * w + x0 + nx] { continue }
                        seen[ni] = true
                        stack.append((nx, ny))
                    }
                }
                if size >= minSize { count += 1 }
            }
        }
        return count
    }

    /// u(둥근 바닥 · 짧은 높이 · 한 조각)와 니(각진 바닥 · 큰 높이 · 두 조각)를 여러 특징으로 다시 판정
    private static func refineCurvedGlyphs(_ text: String, cg: CGImage) -> String {
        guard text.contains("u") || text.contains("니") else { return text }
        guard let (ink, w, h) = maskPixels(cg, lumTh: 130) else { return text }
        let chars = Array(text)
        guard let boxes = boxesForGlyphCount(ink, w, h, chars.count) else { return text }
        let heights = boxes.map { $0.3 - $0.1 }.sorted()
        let refHeight = max(1, heights[min(heights.count - 1, Int(Double(heights.count) * 0.8))])
        var out = chars
        for (i, ch) in chars.enumerated() where ch == "u" || ch == "니" {
            let box = boxes[i]
            let (x0, y0, x1, y1) = box
            let bw = x1 - x0, bh = y1 - y0
            guard bw >= 4, bh >= 6 else { continue }
            // 왼쪽 아래 모서리에서 대각선으로 안쪽으로 들어가며 처음 만나는 잉크까지의 거리
            let maxD = min(bw, bh) / 2
            var gap = maxD
            for d in 0..<maxD {
                var hit = false
                for dx in -1...1 {
                    for dy in -1...1 {
                        let xx = x0 + d + dx, yy = y1 - 1 - d + dy
                        if xx >= x0 && xx < x1 && yy >= y0 && yy < y1 && ink[yy * w + xx] { hit = true }
                    }
                }
                if hit { gap = d; break }
            }
            let rel = Double(gap) / Double(max(1, min(bw, bh)))
            let k = max(2, min(bw, bh) / 4)
            var cornerInk = 0
            for y in max(y0, y1 - k)..<y1 {
                for x in x0..<min(x1, x0 + k) where ink[y * w + x] { cornerInk += 1 }
            }
            let density = Double(cornerInk) / Double(k)
            let angular = rel <= 0.12 || (rel <= 0.2 && density >= 1.6)
            let rounded = rel >= 0.2 && density < 1.6
            let components = componentCount(ink, w, h, box)
            let split = components >= 2
            let tall = Double(bh) >= Double(refHeight) * 0.82
            // 니 쪽 특징: 떨어진 두 조각(+2), 큰 높이(+1), 각진 모서리(+1), 둥근 바닥은 u 쪽(-1)
            let niScore = (split ? 2 : 0) + (tall ? 1 : 0) + (angular ? 1 : 0) - (rounded ? 1 : 0)
            if ch == "u" && niScore >= 2 { out[i] = "니" }
            else if ch == "니" && niScore <= 0 { out[i] = "u" }
        }
        return String(out)
    }

    /// 9와 g 구분: g는 동그란 부분의 오른쪽 위로 튀어나온 귀(ear)가 있고 아래 꼬리가 왼쪽으로 휘는 경우가 많음
    private static func refineNineVsG(_ text: String, cg: CGImage) -> String {
        guard text.contains("9") || text.contains("g") else { return text }
        guard let (ink, w, h) = maskPixels(cg, lumTh: 130) else { return text }
        let chars = Array(text)
        guard let boxes = boxesForGlyphCount(ink, w, h, chars.count) else { return text }
        // 줄의 기준선: 글자 밑변들의 중앙값. g는 기준선 아래(descender)로 내려가고 9는 대개 기준선에 앉음
        let bottoms = boxes.map { $0.3 }.sorted()
        let baseline = bottoms[bottoms.count / 2]
        let heights = boxes.map { $0.3 - $0.1 }.sorted()
        let medianHeight = heights[heights.count / 2]
        var out = chars
        for (i, ch) in chars.enumerated() where ch == "9" || ch == "g" {
            let (x0, y0, x1, y1) = boxes[i]
            let bw = x1 - x0, bh = y1 - y0
            guard bw >= 5, bh >= 8 else { continue }
            var right = [Int](repeating: -1, count: bh)
            var left = [Int](repeating: -1, count: bh)
            for yy in 0..<bh {
                for xx in 0..<bw where ink[(y0 + yy) * w + x0 + xx] {
                    if left[yy] < 0 || xx < left[yy] { left[yy] = xx }
                    if xx > right[yy] { right[yy] = xx }
                }
            }
            func maxRight(_ a: Int, _ b: Int) -> Int {
                var m = -1
                if a < b { for y in a..<b where right[y] > m { m = right[y] } }
                return m
            }
            let topEnd = max(1, Int(Double(bh) * 0.36))
            let midStart = topEnd
            let midEnd = max(midStart + 1, Int(Double(bh) * 0.68))
            let topRight = maxRight(0, topEnd)
            let midRight = maxRight(midStart, min(midEnd, bh))
            // g 특징 1: 동그라미 오른쪽 위로 튀어나온 귀(ear)
            let earOut = topRight >= 0 && midRight >= 0 && topRight > midRight + 1
            // g 특징 2: 아래 꼬리가 왼쪽으로 휨
            let bStart = max(0, Int(Double(bh) * 0.78))
            var bMin = bw, bMax = -1
            for y in bStart..<bh where right[y] >= 0 {
                if left[y] >= 0 { bMin = min(bMin, left[y]) }
                bMax = max(bMax, right[y])
            }
            let hasBottom = bMax >= 0
            let bottomCenter = hasBottom ? Double(bMin + bMax) / 2.0 / Double(bw) : 1.0
            let tailLeft = hasBottom && bMin < Int(Double(bw) * 0.45) && bottomCenter < 0.62
            // g 특징 3(가장 강함): 기준선 아래로 내려가는 descender
            let descender = Double(y1 - baseline) > max(2.0, Double(medianHeight) * 0.12)
            let gLike = descender || (earOut && tailLeft)
            if ch == "9" && gLike { out[i] = "g" }
            else if ch == "g" && !gLike && (earOut == false && tailLeft == false) { out[i] = "9" }
        }
        return String(out)
    }

    /// p/d/b/q는 속 빈 부분과 기둥 위치로 구분 (p=아래 왼쪽 기둥, q=아래 오른쪽, b=위 왼쪽, d=위 오른쪽)
    private static func refineLatinOrientations(_ text: String, cg: CGImage) -> String {
        guard let (ink, w, h) = maskPixels(cg, lumTh: 130) else { return text }
        let (boxes, _) = groups(ink, w, h)
        guard boxes.count == text.count else { return text }
        var chars = Array(text)
        for (i, ch) in chars.enumerated() where "pdbq".contains(ch) {
            let (x0, y0, x1, y1) = boxes[i]
            let bw = x1 - x0, bh = y1 - y0
            guard bw >= 4, bh >= 8 else { continue }
            let band = max(1, Int(Double(bh) * 0.18))
            var tMin = x1, tMax = -1, bMin = x1, bMax = -1
            for y in y0..<min(y1, y0 + band) {
                for x in x0..<x1 where ink[y * w + x] { if x < tMin { tMin = x }; if x > tMax { tMax = x } }
            }
            for y in max(y0, y1 - band)..<y1 {
                for x in x0..<x1 where ink[y * w + x] { if x < bMin { bMin = x }; if x > bMax { bMax = x } }
            }
            guard tMax >= tMin, bMax >= bMin else { continue }
            let tSpan = Double(tMax - tMin + 1) / Double(bw)
            let bSpan = Double(bMax - bMin + 1) / Double(bw)
            let tNarrow = tSpan < 0.5, bNarrow = bSpan < 0.5
            guard tNarrow != bNarrow else { continue }
            if tNarrow {
                let center = Double((tMin + tMax) / 2 - x0) / Double(max(1, bw - 1))
                chars[i] = center < 0.5 ? "b" : "d"
            } else {
                let center = Double((bMin + bMax) / 2 - x0) / Double(max(1, bw - 1))
                chars[i] = center < 0.5 ? "p" : "q"
            }
        }
        return String(chars)
    }

    static func expectedGlyphCount(_ cg: CGImage) -> Int {
        guard let (ink, w, h) = maskPixels(cg, lumTh: 130) else { return 0 }
        return groups(ink, w, h).1
    }

    static func croppedInk(_ cg: CGImage, th: Double = 130, pad: Int = 2) -> CGImage? {
        guard let (ink, w, h) = maskPixels(cg, lumTh: th) else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where ink[y * w + x] {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        let x0 = max(0, minX - pad), y0 = max(0, minY - pad)
        let x1 = min(w, maxX + pad + 1), y1 = min(h, maxY + pad + 1)
        return cg.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0))
    }

    static func paddleVariants(_ cg: CGImage) -> [CGImage] {
        var out: [CGImage] = []
        if let crop = croppedInk(cg) { out.append(crop) }
        out.append(cg)
        let params: [(Double, Int, Int)] = [
            (130, 8, 3), (110, 8, 3), (150, 8, 3), (130, 12, 4),
            (150, 12, 4), (110, 4, 2), (130, 4, 2),
            (100, 8, 3), (120, 8, 3), (140, 8, 3), (160, 8, 3), (170, 8, 3),
            (130, 16, 4), (130, 20, 5), (150, 4, 2), (110, 12, 4)
        ]
        for (th, maxGap, keepGap) in params {
            if let img = buildCompressed(cg, th: th, maxGap: maxGap, keepGap: keepGap, scale: 1) { out.append(img) }
        }
        return out
    }

    static func recognizeVision(_ image: UIImage, expected: Int = 0) -> String? {
        guard let cg = image.cgImage else { return nil }
        let target = expected > 0 ? expected : 0
        // 우선순위 순 (앞쪽 결과가 글자 수와 맞으면 그것을 씀)
        let variants: [() -> CGImage?] = [
            { buildCompressed(cg, th: 130, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 150, maxGap: 8, keepGap: 3, scale: 4) },
            { buildRuns(cg, th: 130, gap: 8, scale: 4) },
            { buildRuns(cg, th: 130, gap: 12, scale: 4) },
            { buildRuns(cg, th: 150, gap: 20, scale: 4) },
            { buildRuns(cg, th: 110, gap: 8, scale: 4) },
            { buildRuns(cg, th: 150, gap: 8, scale: 4) },
            { buildCompressed(cg, th: 110, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 130, maxGap: 12, keepGap: 4, scale: 4) },
            { buildCompressed(cg, th: 100, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 120, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 140, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 160, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 170, maxGap: 8, keepGap: 3, scale: 4) },
            { buildCompressed(cg, th: 130, maxGap: 16, keepGap: 4, scale: 4) },
            { buildCompressed(cg, th: 130, maxGap: 20, keepGap: 5, scale: 4) },
            { buildCompressed(cg, th: 130, maxGap: 8, keepGap: 3, scale: 3) },
            { buildCompressed(cg, th: 130, maxGap: 8, keepGap: 3, scale: 5) },
            { buildRuns(cg, th: 130, gap: 4, scale: 4) },
            { buildRuns(cg, th: 130, gap: 16, scale: 4) },
            { buildRuns(cg, th: 110, gap: 4, scale: 4) },
            { buildRuns(cg, th: 120, gap: 8, scale: 4) },
            { buildRuns(cg, th: 160, gap: 8, scale: 4) },
            { buildRuns(cg, th: 140, gap: 16, scale: 4) },
        ]
        var best: (text: String, score: Double)?
        for (idx, build) in variants.enumerated() {
            guard let img = build(), let r = ocr(img) else { continue }
            let same = target > 0 && r.text.count == target
            let dist = target > 0 ? abs(r.text.count - target) : 0
            let score = (same ? 1000 : 0) - Double(dist) * 20 - Double(idx) * 0.1 + r.confidence * 0.01
            if best == nil || score > best!.score { best = (r.text, score) }
        }
        return best?.text
    }
}

private struct OCRImageBox: @unchecked Sendable { let image: UIImage }

/// 기존 파일과 연결되는 이름
@MainActor
enum machuplugin001 {
    static let enabledKey = "machuplugin001OCR"
    static var isEnabled: Bool { Profile.defaults.object(forKey: enabledKey) as? Bool ?? true }

    private static var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
    private static var solvedImages: [ObjectIdentifier: UIImage] = [:]
    private static var solvingImages: [ObjectIdentifier: UIImage] = [:]

    private static func solve(image: UIImage, owner: AnyObject, expected: Int? = nil, apply: @escaping (String) -> Void, fail: @escaping () -> Void) {
        guard isEnabled else { return }
        let sid = ObjectIdentifier(owner)
        if solvedImages[sid] === image || solvingImages[sid] === image { return }
        solvingImages[sid] = image
        tasks[sid]?.cancel()
        tasks[sid] = Task {
            let box = OCRImageBox(image: image)
            let exp = expected
            let code = await Task.detached(priority: .userInitiated) { await CaptchaOCR.recognizeVerified(box.image, expectedLength: exp) }.value
            if solvingImages[sid] === image { solvingImages[sid] = nil }
            tasks[sid] = nil
            guard !Task.isCancelled, isEnabled else { return }
            guard let code, !code.isEmpty else { fail(); return }
            solvedImages[sid] = image
            apply(code)
        }
    }

    /// 댓글 입력창의 코드 그림
    static func autoSolveCode(on model: WebViewModel) {
        guard isEnabled, let s = model.commentCompose, s.hasCode, s.code.trimmingCharacters(in: .whitespaces).isEmpty,
              let img = s.codeImage else { return }
        let sid = ObjectIdentifier(s)
        if solvedImages[sid] === img || solvingImages[sid] === img { return }
        let expected = s.codeExpectedLength
        model.showToast("보안 코드를 OCR로 읽는 중이에요…", seconds: 2)
        solve(image: img, owner: s, expected: expected, apply: { code in
            guard model.commentCompose === s, s.codeImage === img else { return }
            if s.code.trimmingCharacters(in: .whitespaces).isEmpty {
                s.code = code
                model.showToast("보안 코드를 자동으로 입력했어요")
            }
            if s.autoSubmitAfterCode, !s.sending, model.commentCompose === s {
                s.autoSubmitAfterCode = false
                s.autoCodeTried = true
                model.submitComment(autoRetry: true)
            }
        }, fail: {
            guard model.commentCompose === s, s.codeImage === img else { return }
            model.showToast("보안 코드를 자동으로 읽지 못했어요. 직접 입력해 주세요", seconds: 3)
        })
    }

    /// 글쓰기 화면의 코드 그림
    static func autoSolveWriteCaptcha(on model: WebViewModel) {
        guard isEnabled, let s = model.nativeWrite, s.hasCaptcha, s.captcha.trimmingCharacters(in: .whitespaces).isEmpty,
              let img = s.captchaImage else { return }
        let sid = ObjectIdentifier(s)
        if solvedImages[sid] === img || solvingImages[sid] === img { return }
        let expected = s.captchaExpectedLength
        model.showToast("보안 코드를 OCR로 읽는 중이에요…", seconds: 2)
        solve(image: img, owner: s, expected: expected, apply: { code in
            guard model.nativeWrite === s, s.captchaImage === img else { return }
            if s.captcha.trimmingCharacters(in: .whitespaces).isEmpty {
                s.captcha = code
                model.showToast("보안 코드를 자동으로 입력했어요")
            }
            if s.autoSubmitAfterCaptcha, !s.submitting, model.nativeWrite === s {
                s.autoSubmitAfterCaptcha = false
                s.autoCaptchaTried = true
                model.submitNative()
            }
        }, fail: {
            guard model.nativeWrite === s, s.captchaImage === img else { return }
            model.showToast("보안 코드를 자동으로 읽지 못했어요. 직접 입력해 주세요", seconds: 3)
        })
    }
}
