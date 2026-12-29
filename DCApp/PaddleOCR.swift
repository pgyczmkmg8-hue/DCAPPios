import Foundation
import UIKit
import CoreML
import CoreGraphics

/// PaddleOCR 한국어 인식 모델 (PP-OCRv5 mobile rec, Core ML)
nonisolated enum PaddleOCR {
    private static let lock = NSLock()
    private static var model: MLModel?
    private static var chars: [String]?
    private static var failed = false

    private static func load() -> (MLModel, [String])? {
        lock.lock()
        defer { lock.unlock() }
        if let model, let chars { return (model, chars) }
        if failed { return nil }
        let bundle = Bundle.main
        let compiled: URL
        if let u = bundle.url(forResource: "PaddleOCRRec", withExtension: "mlmodelc") {
            compiled = u
        } else if let u = bundle.url(forResource: "PaddleOCRRec", withExtension: "mlpackage") {
            guard let c = try? MLModel.compileModel(at: u) else { failed = true; return nil }
            compiled = c
        } else {
            failed = true
            return nil
        }
        guard let dictURL = bundle.url(forResource: "paddle_dict", withExtension: "txt"),
              var text = try? String(contentsOf: dictURL, encoding: .utf8) else { failed = true; return nil }
        if text.hasSuffix("\n") { text.removeLast() }
        let lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        guard let m = try? MLModel(contentsOf: compiled, configuration: config) else { failed = true; return nil }
        let c = [""] + lines + [" "]
        model = m
        chars = c
        return (m, c)
    }

    private static func makeInput(_ cg: CGImage) -> CGImage? {
        let w = 208, h = 48
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let prov = CGDataProvider(data: Data(buf) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: prov, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func decode<T: BinaryFloatingPoint>(_ ptr: UnsafePointer<T>, steps: Int, classes: Int,
                                                       rowStride: Int, colStride: Int, chars: [String]) -> (String, Double) {
        var text = ""
        var confSum = 0.0
        var count = 0
        var last = -1
        for t in 0..<steps {
            let base = t * rowStride
            var best = -Float.greatestFiniteMagnitude
            var idx = 0
            for c in 0..<classes {
                let v = Float(ptr[base + c * colStride])
                if v > best { best = v; idx = c }
            }
            if idx != 0 && idx != last && idx < chars.count {
                let s = chars[idx]
                if !s.isEmpty {
                    text += s
                    confSum += Double(best)
                    count += 1
                }
            }
            last = idx
        }
        return (text, count > 0 ? confSum / Double(count) : 0)
    }

    private static func predict(_ input: CGImage, model: MLModel, chars: [String]) -> (String, Double)? {
        guard let constraint = model.modelDescription.inputDescriptionsByName["x"]?.imageConstraint else { return nil }
        guard let value = try? MLFeatureValue(cgImage: input, constraint: constraint, options: nil) else { return nil }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["x": value]),
              let out = try? model.prediction(from: provider),
              let ma = out.featureValue(for: "out")?.multiArrayValue else { return nil }
        let shape = ma.shape.map { $0.intValue }
        guard shape.count >= 2 else { return nil }
        let steps = shape[shape.count - 2]
        let classes = shape[shape.count - 1]
        let strides = ma.strides.map { $0.intValue }
        let rowStride = strides[shape.count - 2]
        let colStride = strides[shape.count - 1]
        switch ma.dataType {
        case .float16:
            let p = UnsafePointer<Float16>(OpaquePointer(ma.dataPointer))
            return decode(p, steps: steps, classes: classes, rowStride: rowStride, colStride: colStride, chars: chars)
        case .float32:
            let p = UnsafePointer<Float>(OpaquePointer(ma.dataPointer))
            return decode(p, steps: steps, classes: classes, rowStride: rowStride, colStride: colStride, chars: chars)
        case .double:
            let p = UnsafePointer<Double>(OpaquePointer(ma.dataPointer))
            return decode(p, steps: steps, classes: classes, rowStride: rowStride, colStride: colStride, chars: chars)
        default:
            return nil
        }
    }

    private static func normalize(_ s: String) -> String {
        var out = ""
        for ch in s {
            if ch.isWhitespace { continue }
            if ch == "×" || ch == "✕" || ch == "╳" { out.append("x"); continue }
            if ch.isLetter {
                out += ch.lowercased()
            } else if ch.isNumber {
                out.append(ch)
            }
        }
        return out
    }

    /// vision을 넘기면 Vision 결과도 함께 문자별 투표에 넣음 (자동 모드)
    static func recognize(_ image: UIImage, vision: String? = nil) -> String? {
        guard let cg = image.cgImage, let (model, chars) = load() else { return vision }
        let expected = CaptchaOCR.expectedGlyphCount(cg)
        var cands: [(text: String, weight: Double, conf: Double)] = []
        if let vision {
            let v = normalize(vision)
            if !v.isEmpty { cands.append((v, 12, 1.0)) }
        }
        for (idx, variant) in CaptchaOCR.paddleVariants(cg).enumerated() {
            guard let input = makeInput(variant), let r = predict(input, model: model, chars: chars) else { continue }
            let t = normalize(r.0)
            guard !t.isEmpty else { continue }
            let weight = Double(max(1, 8 - idx))
            cands.append((t, weight, r.1))
        }
        guard !cands.isEmpty else { return nil }
        if expected > 0 {
            let exact = cands.filter { $0.text.count == expected }
            if !exact.isEmpty {
                return vote(exact)
            }
            let minDist = cands.map { abs($0.text.count - expected) }.min() ?? 0
            let near = cands.filter { abs($0.text.count - expected) == minDist }
            if near.count == 1 { return near[0].text }
            if Set(near.map { $0.text.count }).count == 1 { return vote(near) }
        }
        return cands.max { ($0.weight * 10 + $0.conf) < ($1.weight * 10 + $1.conf) }?.text
    }

    private static func vote(_ list: [(text: String, weight: Double, conf: Double)]) -> String? {
        let sorted = list.sorted { ($0.weight * 10 + $0.conf) > ($1.weight * 10 + $1.conf) }
        let len = sorted.map { $0.text.count }.max() ?? 0
        guard len > 0 else { return nil }
        let arrays = sorted.map { Array($0.text) }
        var out = ""
        for i in 0..<len {
            var votes: [Character: Double] = [:]
            var order: [Character] = []
            for (j, c) in sorted.enumerated() where arrays[j].count > i {
                let ch = arrays[j][i]
                if votes[ch] == nil { order.append(ch) }
                votes[ch, default: 0] += c.weight + c.conf * 2
            }
            if let best = order.max(by: { (votes[$0] ?? 0) < (votes[$1] ?? 0) }) { out.append(best) }
        }
        return out.isEmpty ? nil : out
    }
}
