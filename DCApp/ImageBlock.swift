import UIKit
import ImageIO
import CryptoKit

/// 본문 사진 차단에 쓰는 사진 생김새 해시 (같은 사진을 다른 이름으로 다시 올린 것도 찾으려고)
/// - 64비트 dHash: 9x8 축소본에서 가로로 이웃한 두 픽셀 중 왼쪽이 더 밝은지 비교 → 16자리 hex
/// - 단색(거의 한 가지 색) 사진은 dHash가 모두 0으로 같게 나와 아무 단색 사진이나 잡으므로,
///   축소본 색 값의 SHA-256 앞 16자리에 "s:"를 붙여 완전히 같은 것만 맞춤
enum ImageBlockHash {
    /// 주소별로 받은 해시 (같은 사진을 다시 받지 않도록)
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSString> = {
        let c = NSCache<NSString, NSString>()
        c.countLimit = 1000
        return c
    }()

    /// 같은 주소의 동시 다운로드를 하나로 합침
    private actor DownloadCoalescer {
        static let shared = DownloadCoalescer()
        private var inflight: [String: Task<Data?, Never>] = [:]
        func download(_ urlString: String) async -> Data? {
            if let t = inflight[urlString] { return await t.value }
            let t = Task(priority: .userInitiated) { await ImageBlockHash.download(urlString) }
            inflight[urlString] = t
            let data = await t.value
            inflight[urlString] = nil
            return data
        }
    }

    nonisolated static func cached(_ urlString: String) -> String? {
        cache.object(forKey: urlString as NSString) as String?
    }

    // 기존 차단 기준은 첫 장이다. 검사하는 쪽만 최대 다섯 장으로 늘린다.
    nonisolated static func frameIndices(count: Int, sample: Bool) -> [Int] {
        guard count > 0 else { return [] }
        guard sample else { return [0] }
        if count <= 5 { return Array(0..<count) }
        let thirdQuarter = count / 4 * 3 + (count % 4 * 3) / 4
        return [0, count / 4, count / 2, thirdQuarter, count - 1]
    }

    nonisolated static func frames<T>(data: Data, sample: Bool, read: (CGImageSource, Int) -> T?) -> [T] {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        let count = CGImageSourceGetCount(src)
        return frameIndices(count: count, sample: sample).compactMap { index in
            autoreleasepool { read(src, index) }
        }
    }

    nonisolated static func hash(data: Data) -> String? {
        hashes(data: data, sample: false).first
    }

    nonisolated static func hashes(data: Data, sample: Bool) -> [String] {
        frames(data: data, sample: sample) { src, i in
            guard let cg = CGImageSourceCreateImageAtIndex(src, i, nil) else { return nil }
            return hash(cg)
        }
    }

    nonisolated private static func hash(_ cg: CGImage) -> String? {
        let w = 9, h = 8
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        // 회색 값 (밝기 가중 평균)
        var gray = [Int](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Int(px[i * 4]), g = Int(px[i * 4 + 1]), b = Int(px[i * 4 + 2])
            gray[i] = (r * 299 + g * 587 + b * 114) / 1000
        }
        if let lo = gray.min(), let hi = gray.max(), hi - lo <= 3 {
            // 단색: 색 값 자체의 해시 (dHash는 단색끼리 모두 같아져서 쓸 수 없음)
            let digest = SHA256.hash(data: Data(px))
            return "s:" + digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        var bits: UInt64 = 0
        for y in 0..<h {
            for x in 0..<(w - 1) {
                bits <<= 1
                if gray[y * w + x] > gray[y * w + x + 1] { bits |= 1 }
            }
        }
        let s = String(bits, radix: 16)
        return String(repeating: "0", count: 16 - s.count) + s
    }

    /// 두 해시가 같은 사진인지: dHash는 해밍 거리 5 이하, 단색("s:")은 완전히 같을 때만
    nonisolated static func matches(_ a: String, _ b: String) -> Bool {
        if a.hasPrefix("s:") || b.hasPrefix("s:") { return a == b }
        guard let x = UInt64(a, radix: 16), let y = UInt64(b, radix: 16) else { return false }
        return (x ^ y).nonzeroBitCount <= 5
    }

    /// 디시 사진 서버는 Referer가 있어야 내주므로 붙여서 받음. 실패하면 nil
    nonisolated static func download(_ urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.setValue("https://m.dcinside.com/", forHTTPHeaderField: "Referer")
        guard let (data, res) = try? await URLSession.shared.data(for: req),
              (res as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else { return nil }
        return data
    }

    /// 같은 주소의 동시 다운로드를 공유해 중복 요청 방지
    nonisolated static func downloadShared(_ urlString: String) async -> Data? {
        await DownloadCoalescer.shared.download(urlString)
    }

    // 단일 프레임 해시와 섞지 않는다. 원본 데이터는 캐시에 남기지 않는다.
    nonisolated(unsafe) private static let sampled: NSCache<NSString, NSArray> = {
        let c = NSCache<NSString, NSArray>()
        c.countLimit = 1000
        return c
    }()

    nonisolated static func cachedHashes(_ url: String, sample: Bool) -> [String]? {
        if sample { return sampled.object(forKey: url as NSString) as? [String] }
        return cached(url).map { [$0] }
    }

    nonisolated static func hashesAsync(urlString: String, data: Data, sample: Bool) async -> [String] {
        if let hit = cachedHashes(urlString, sample: sample) { return hit }
        if !sample { return await hashAsync(urlString: urlString, data: data).map { [$0] } ?? [] }
        let values = await Task.detached(priority: .userInitiated) { hashes(data: data, sample: true) }.value
        if !values.isEmpty { sampled.setObject(values as NSArray, forKey: urlString as NSString) }
        return values
    }

    /// 이미 받아 둔 데이터로 해시를 백그라운드 계산하고 캐시에 저장
    nonisolated static func hashAsync(urlString: String, data: Data) async -> String? {
        if let c = cached(urlString) { return c }
        let h = await Task.detached(priority: .userInitiated) { hash(data: data) }.value
        if let h { cache.setObject(h as NSString, forKey: urlString as NSString) }
        return h
    }

    /// 주소의 사진을 받아 해시를 구함 (한 번 구한 주소는 캐시에서 바로)
    nonisolated static func fetch(_ urlString: String) async -> String? {
        if let c = cached(urlString) { return c }
        guard let data = await downloadShared(urlString) else { return nil }
        return await hashAsync(urlString: urlString, data: data)
    }
}
