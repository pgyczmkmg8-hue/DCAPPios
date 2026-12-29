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
    static var selectedModel: String { Profile.defaults.string(forKey: modelKey) ?? "auto" }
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

    static func recognize(_ image: UIImage) -> String? {
        guard let cg = image.cgImage else { return nil }
        let rawExpected = expectedGlyphCount(cg)
        let expected = rawExpected > 0 ? min(rawExpected, 8) : 0
        func valid(_ s: String?) -> String? {
            guard let s else { return nil }
            let cleaned = sanitize(s)
            guard !cleaned.isEmpty, cleaned.count <= 8 else { return nil }
            if expected > 0 && cleaned.count != expected { return nil }
            return refineLatinOrientations(cleaned, cg: cg)
        }
        switch selectedModel {
        case "paddle":
            if let r = valid(PaddleOCR.recognize(image)) { return r }
            return valid(recognizeVision(image))
        case "vision":
            if let r = valid(recognizeVision(image)) { return r }
            return valid(PaddleOCR.recognize(image))
        default:
            let v = recognizeVision(image)
            if let r = valid(PaddleOCR.recognize(image, vision: v) ?? v) { return r }
            if let r = valid(v) { return r }
            return valid(PaddleOCR.recognize(image))
        }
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
            (150, 12, 4), (110, 4, 2), (130, 4, 2)
        ]
        for (th, maxGap, keepGap) in params {
            if let img = buildCompressed(cg, th: th, maxGap: maxGap, keepGap: keepGap, scale: 1) { out.append(img) }
        }
        return out
    }

    static func recognizeVision(_ image: UIImage) -> String? {
        guard let cg = image.cgImage else { return nil }
        let expected = expectedGlyphCount(cg)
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
        ]
        var best: (text: String, score: Double)?
        for (idx, build) in variants.enumerated() {
            guard let img = build(), let r = ocr(img) else { continue }
            let same = expected > 0 && r.text.count == expected
            let dist = expected > 0 ? abs(r.text.count - expected) : 0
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

    private static func solve(image: UIImage, owner: AnyObject, apply: @escaping (String) -> Void, fail: @escaping () -> Void) {
        guard isEnabled else { return }
        let sid = ObjectIdentifier(owner)
        if solvedImages[sid] === image || solvingImages[sid] === image { return }
        solvingImages[sid] = image
        tasks[sid]?.cancel()
        tasks[sid] = Task {
            let box = OCRImageBox(image: image)
            let code = await Task.detached(priority: .userInitiated) { CaptchaOCR.recognize(box.image) }.value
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
        let allow = CaptchaOCR.autoLengthCheck(img)
        if !allow.ok {
            solvedImages[sid] = img
            model.showToast("코드가 \(allow.count)자라서 직접 입력해 주세요", seconds: 3)
            return
        }
        model.showToast("보안 코드를 OCR로 읽는 중이에요…", seconds: 2)
        solve(image: img, owner: s, apply: { code in
            guard model.commentCompose === s, s.codeImage === img else { return }
            if s.code.trimmingCharacters(in: .whitespaces).isEmpty {
                s.code = code
                model.showToast("보안 코드를 자동으로 입력했어요")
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
        let allow = CaptchaOCR.autoLengthCheck(img)
        if !allow.ok {
            solvedImages[sid] = img
            model.showToast("코드가 \(allow.count)자라서 직접 입력해 주세요", seconds: 3)
            return
        }
        model.showToast("보안 코드를 OCR로 읽는 중이에요…", seconds: 2)
        solve(image: img, owner: s, apply: { code in
            guard model.nativeWrite === s, s.captchaImage === img else { return }
            if s.captcha.trimmingCharacters(in: .whitespaces).isEmpty {
                s.captcha = code
                model.showToast("보안 코드를 자동으로 입력했어요")
            }
        }, fail: {
            guard model.nativeWrite === s, s.captchaImage === img else { return }
            model.showToast("보안 코드를 자동으로 읽지 못했어요. 직접 입력해 주세요", seconds: 3)
        })
    }
}
