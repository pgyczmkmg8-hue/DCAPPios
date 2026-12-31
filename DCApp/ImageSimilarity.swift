import Foundation
import Vision
import ImageIO
import CoreGraphics

// MARK: - 유사 이미지 차단 (실험적 기능): 기기 안에서 사진 생김새 비교
// 기준은 '구도가 비슷한 사진'이 아니라 '차단한 사진과 거의 같은 사진'(점 찍기·재압축·리사이즈·옷만 바꾼 편집 등).
// 1) dHash(64비트 밝기 차이 지문)의 해밍 거리로 거의 같은 사진을 바로 잡음
// 2) 전체 FeaturePrint는 엄격한 기준으로만 사용 (구도만 비슷한 다른 사진을 가리지 않게)
// 3) 얼굴이 같고 옷·일부만 바뀐 편집은 얼굴 FeaturePrint + (전체 dHash 또는 전체 FeaturePrint)가 함께 맞을 때만 잡음
// 사람을 알아보는 얼굴 인식이 아니라 '생김새가 비슷한 사진' 비교라서 틀릴 수 있음. 사진·특징점은 기기 밖으로 보내지 않음
// (UIKit·앱 설정에 기대지 않음 — 맥에서도 같은 코드로 거리 기준을 잴 수 있게)

/// 민감도: 엄격할수록 덜 가림
nonisolated enum SimilarImageLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case strict, normal, loose
    var id: String { rawValue }
    var label: String {
        switch self {
        case .strict: "엄격"
        case .normal: "기본"
        case .loose: "느슨"
        }
    }
}

/// 사진 한 장의 특징점. revision이 다르면 서로 비교할 수 없음 (iOS 버전에 따라 다름)
nonisolated struct ImageSignature: Codable, Equatable, Sendable {
    var revision: Int
    var whole: Data           // Float32 벡터
    var face: Data?           // 가장 큰 얼굴 부분의 벡터 (얼굴이 없거나 너무 작으면 nil)
    var hash: UInt64? = nil   // 전체 사진 dHash (예전에 저장된 것은 nil → 다시 계산해 채움)
}

nonisolated enum ImageSimilarity {
    /// 지금 기기에서 쓰는 특징점 종류
    static var currentRevision: Int {
        if #available(iOS 17.0, macOS 14.0, *) { return VNGenerateImageFeaturePrintRequestRevision2 }
        return VNGenerateImageFeaturePrintRequestRevision1
    }

    /// 분석 전에 줄이는 크기 (긴 쪽 픽셀)
    private static let maxPixel = 1024
    /// 이보다 작은 얼굴(줄인 사진 기준 짧은 변)은 비교에 쓰지 않음
    private static let minFacePixel: CGFloat = 48

    static func signatures(data: Data, sample: Bool) -> [ImageSignature] {
        ImageBlockHash.frames(data: data, sample: sample) { src, i in
            signature(source: src, index: i)
        }
    }

    private static func signature(source src: CGImageSource, index: Int) -> ImageSignature? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,        // 사진의 방향 정보 반영
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, index, options as CFDictionary),
              let whole = featurePrint(image) else { return nil }
        return ImageSignature(revision: currentRevision, whole: whole,
                              face: largestFace(in: image).flatMap(featurePrint),
                              hash: dHash(image))
    }

    /// dHash: 9×8 회색으로 줄여 가로 이웃끼리 밝기를 비교한 64비트. 재압축·리사이즈·점 몇 개에는 거의 변하지 않음
    static func dHash(_ image: CGImage) -> UInt64? {
        let w = 9, h = 8
        var px = [UInt8](repeating: 0, count: w * h)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var bits: UInt64 = 0
        for y in 0..<h {
            for x in 0..<(w - 1) {
                bits <<= 1
                if px[y * w + x] > px[y * w + x + 1] { bits |= 1 }
            }
        }
        return bits
    }

    /// 두 dHash의 해밍 거리 (0~64)
    static func hamming(_ a: UInt64, _ b: UInt64) -> Int { (a ^ b).nonzeroBitCount }

    /// 가장 큰 얼굴 부분 (이마·턱이 잘리지 않게 둘레를 조금 넓혀 자름)
    private static func largestFace(in image: CGImage) -> CGImage? {
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil,
              let box = request.results?.map(\.boundingBox).max(by: { $0.width * $0.height < $1.width * $1.height })
        else { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        // Vision 좌표는 왼쪽 아래가 원점 → CGImage(왼쪽 위 원점)로 뒤집음
        let face = CGRect(x: box.minX * w, y: (1 - box.maxY) * h, width: box.width * w, height: box.height * h)
        guard min(face.width, face.height) >= minFacePixel else { return nil }
        let crop = face.insetBy(dx: -face.width * 0.15, dy: -face.height * 0.15)
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
            .integral
        return image.cropping(to: crop)
    }

    private static func featurePrint(_ image: CGImage) -> Data? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = currentRevision
        request.imageCropAndScaleOption = .scaleFill      // 가장자리까지 전체를 비교
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil,
              let print = request.results?.first as? VNFeaturePrintObservation else { return nil }
        switch print.elementType {
        case .float:
            return print.data
        case .double:
            let floats = print.data.withUnsafeBytes { $0.bindMemory(to: Double.self).map(Float.init) }
            return floats.withUnsafeBufferPointer { Data(buffer: $0) }
        default:
            return nil
        }
    }

    /// 두 벡터의 거리 (작을수록 비슷함). 길이가 다르면 nil
    static func distance(_ a: Data, _ b: Data) -> Float? {
        guard a.count == b.count, !a.isEmpty, a.count % MemoryLayout<Float>.size == 0 else { return nil }
        var sum: Float = 0
        a.withUnsafeBytes { x in
            b.withUnsafeBytes { y in
                for offset in stride(from: 0, to: x.count, by: MemoryLayout<Float>.size) {
                    let d = x.loadUnaligned(fromByteOffset: offset, as: Float.self) - y.loadUnaligned(fromByteOffset: offset, as: Float.self)
                    sum += d * d
                }
            }
        }
        return sum.squareRoot()
    }

    /// 판별 기준 묶음
    struct Limits {
        var whole: Float        // 전체 FeaturePrint만으로 같다고 볼 거리 (엄격)
        var hash: Int           // dHash 해밍 거리만으로 같다고 볼 값 (점 찍기·재압축·리사이즈)
        var face: Float         // 얼굴 FeaturePrint 거리
        var editHash: Int       // 얼굴이 같을 때 '일부만 바뀐 편집'으로 인정할 전체 dHash 해밍 거리
        var editWhole: Float    // 같은 조건에서 전체 FeaturePrint 거리 (dHash 대신 이 기준만 맞아도 됨)
    }

    /// 2026-12-01 맥에서 32장으로 잰 값(같은 사진 재편집 0.2~0.6, 다른 사진 대부분 0.9 이상, 같은 사람 다른 사진 얼굴 0.63~0.94)을 바탕으로 한 시작값.
    /// 옷만 바꾼 편집 실측(1007 테스트 사진 2장): 전체 FP 0.845, 얼굴 FP 0.460, dHash 해밍 18 → 기본(normal)에서 얼굴·dHash 경로로 잡히게 여유를 둠.
    /// 1008 실기기에서는 기본(0.52/22/0.90)에서 못 잡혀 얼굴·편집 기준을 기본과 느슨 사이로 소폭 올림(기본 0.56/24/0.95). 편집 기준은 이 한 쌍으로만 잰 값이라 써 보며 조정 필요
    static func limits(_ level: SimilarImageLevel, revision: Int) -> Limits {
        let l: Limits
        switch level {
        case .strict: l = Limits(whole: 0.30, hash: 4, face: 0.42, editHash: 16, editWhole: 0.70)
        case .normal: l = Limits(whole: 0.40, hash: 6, face: 0.56, editHash: 24, editWhole: 0.95)
        case .loose:  l = Limits(whole: 0.55, hash: 10, face: 0.60, editHash: 26, editWhole: 1.00)
        }
        if revision == VNGenerateImageFeaturePrintRequestRevision1 {
            let k: Float = 22.5      // 1세대 특징점은 거리 눈금이 다름 (예전 기준 9~14 ↔ 0.4~0.7)
            return Limits(whole: l.whole * k, hash: l.hash, face: l.face * k, editHash: l.editHash, editWhole: l.editWhole * k)
        }
        return l
    }

    /// 차단한 사진(blocked)과 거의 같은 사진인지
    /// ① dHash가 거의 같음 ② 전체 FeaturePrint가 아주 가까움 ③ 얼굴이 같고(얼굴 FeaturePrint) 전체도 어느 정도 같음(옷만 바꾼 편집)
    static func matches(_ blocked: ImageSignature, _ other: ImageSignature, level: SimilarImageLevel) -> Bool {
        guard blocked.revision == other.revision else { return false }
        let limit = limits(level, revision: blocked.revision)
        var hashDistance: Int?
        if let a = blocked.hash, let b = other.hash {
            let d = hamming(a, b)
            hashDistance = d
            if d <= limit.hash { return true }
        }
        let wholeDistance = distance(blocked.whole, other.whole)
        if let d = wholeDistance, d <= limit.whole { return true }
        if let a = blocked.face, let b = other.face, let fd = distance(a, b), fd <= limit.face {
            if let d = hashDistance, d <= limit.editHash { return true }
            if let d = wholeDistance, d <= limit.editWhole { return true }
        }
        return false
    }
}

/// 특징점 계산 담당: 주소별로 기억(NSCache)하고, 제한된 동시성·높은 우선순위(userInitiated)로 빠르게 분석
actor ImageSimilarityEngine {
    static let shared = ImageSimilarityEngine()

    /// 분석할 수 없는 사진은 빈 배열로 기억해 반복 계산하지 않는다.
    private final class Entry {
        let signatures: [ImageSignature]
        init(_ s: [ImageSignature]) { signatures = s }
    }
    private let cache = NSCache<NSString, Entry>()
    private var pending: [String: Task<[ImageSignature], Never>] = [:]
    /// 동시에 받아 분석하는 사진 수 (여러 장의 본문 사진 블러 해제 대기열 최소화)
    private let maxRunning = 6
    private var running = 0
    private var waiters: [(priority: Int, cont: CheckedContinuation<Void, Never>)] = []
    private static let queue = DispatchQueue(label: "dcapp.image-similarity", qos: .userInitiated, attributes: .concurrent)

    private init() { cache.countLimit = 1000 }

    /// 주소와 검사 방식별로 공유한다. 다운로드가 실패한 경우에는 캐시하지 않는다.
    func signatures(urlString: String, data: Data? = nil, priority: Int = 0, sample: Bool = false) async -> [ImageSignature] {
        let key = (sample ? "five:" : "first:") + urlString
        if let hit = cache.object(forKey: key as NSString) { return hit.signatures }
        if let task = pending[key] { return await task.value }
        let task = Task(priority: priority > 0 ? .userInitiated : .medium) {
            await self.compute(key: key, sample: sample, urlString: urlString, data: data, priority: priority)
        }
        pending[key] = task
        let result = await task.value
        pending[key] = nil
        return result
    }

    private func compute(key: String, sample: Bool, urlString: String, data: Data?, priority: Int) async -> [ImageSignature] {
        if running >= maxRunning {
            await withCheckedContinuation { cont in
                waiters.append((priority: priority, cont: cont))
            }
        } else {
            running += 1
        }
        defer {
            if waiters.isEmpty {
                running -= 1
            } else {
                // 화면에 보이는(priority가 높은) 사진부터 먼저 슬롯을 배정
                var best = 0
                for i in 1..<waiters.count where waiters[i].priority > waiters[best].priority { best = i }
                waiters.remove(at: best).cont.resume()
            }
        }
        if let hit = cache.object(forKey: key as NSString) { return hit.signatures }
        var bytes = data
        if bytes == nil { bytes = await ImageBlockHash.downloadShared(urlString) }
        guard let bytes else { return [] }
        let result = await withCheckedContinuation { (c: CheckedContinuation<[ImageSignature], Never>) in
            Self.queue.async { c.resume(returning: autoreleasepool { ImageSimilarity.signatures(data: bytes, sample: sample) }) }
        }
        cache.setObject(Entry(result), forKey: key as NSString)
        return result
    }
}
