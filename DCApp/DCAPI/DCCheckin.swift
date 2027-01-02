import Foundation

/// Google Android checkin 요청/응답(protobuf)입니다.
enum DCCheckin {
    struct Credentials {
        let androidId: UInt64
        let securityToken: UInt64
    }

    private static func varint(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = []
        var current = value
        while current >= 0x80 {
            out.append(UInt8((current & 0x7f) | 0x80))
            current >>= 7
        }
        out.append(UInt8(current))
        return out
    }

    private static func bytesField(_ number: Int, _ value: [UInt8]) -> [UInt8] {
        varint(UInt64((number << 3) | 2)) + varint(UInt64(value.count)) + value
    }

    private static func stringField(_ number: Int, _ value: String) -> [UInt8] {
        bytesField(number, Array(value.utf8))
    }

    private static func boolField(_ number: Int, _ value: Bool) -> [UInt8] {
        varint(UInt64(number << 3)) + varint(value ? 1 : 0)
    }

    private static func varintField(_ number: Int, _ value: UInt64) -> [UInt8] {
        varint(UInt64(number << 3)) + varint(value)
    }

    private static func randomBytes(_ count: Int) -> [UInt8] {
        var generator = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func createRequest() -> Data {
        let nowMs = UInt64(Date().timeIntervalSince1970 * 1000)
        let fingerprint = "samsung/e2sxxx/e2s:16/BP4A.251205.006/S928NKSU5AYE1:user/release-keys"
        let build = stringField(1, fingerprint)
            + stringField(2, "e2s")
            + boolField(3, false)
            + stringField(4, fingerprint)
            + stringField(6, "samsung")
            + varintField(7, nowMs)
            + stringField(9, "e2s")
            + varintField(10, 36)
            + stringField(11, "SM-S928N")
            + stringField(12, "samsung")
            + stringField(13, "e2s")
        let checkin = bytesField(1, build) + varintField(2, 0) + stringField(8, "WIFI::")
        let nowUs = UInt64(Date().timeIntervalSince1970 * 1_000_000) + UInt64.random(in: 0...999)
        let digits = randomBytes(14).map { String($0 % 10) }.joined()
        let body = varintField(1, 0)
            + varintField(2, 0)
            + varintField(3, 3)
            + bytesField(4, checkin)
            + stringField(5, "SM-S928N")
            + stringField(6, "ko_KR")
            + varintField(7, nowUs)
            + stringField(9, hex(randomBytes(6)))
            + stringField(10, digits)
            + stringField(12, "Asia/Seoul")
            + varintField(14, 3)
            + stringField(15, "71Q6Rn2DDZl1zPDVaaeEHItd")
            + stringField(19, "wifi")
            + varintField(20, 0)
            + varintField(22, 0)
        return Data(body)
    }

    private struct PBField {
        let number: Int
        let wire: Int
        let data: [UInt8]
    }

    private static func readVarint(_ bytes: [UInt8], _ start: Int) -> (UInt64, Int) {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        var offset = start
        while offset < bytes.count {
            let byte = bytes[offset]
            offset += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        return (result, offset)
    }

    private static func readFields(_ bytes: [UInt8]) -> [PBField] {
        var fields: [PBField] = []
        var offset = 0
        while offset < bytes.count {
            let (key, next) = readVarint(bytes, offset)
            offset = next
            let number = Int(key >> 3)
            let wire = Int(key & 0x07)
            switch wire {
            case 0:
                let (_, end) = readVarint(bytes, offset)
                fields.append(PBField(number: number, wire: wire, data: Array(bytes[offset..<end])))
                offset = end
            case 1:
                fields.append(PBField(number: number, wire: wire, data: Array(bytes[offset..<min(offset + 8, bytes.count)])))
                offset += 8
            case 2:
                let (length, start) = readVarint(bytes, offset)
                let len = Int(length)
                let end = min(start + len, bytes.count)
                fields.append(PBField(number: number, wire: wire, data: Array(bytes[start..<end])))
                offset = end
            case 5:
                fields.append(PBField(number: number, wire: wire, data: Array(bytes[offset..<min(offset + 4, bytes.count)])))
                offset += 4
            default:
                preconditionFailure("지원하지 않는 protobuf wire type: \(wire)")
            }
        }
        return fields
    }

    private static func readFixed64(_ bytes: [UInt8]) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<min(8, bytes.count) {
            value |= UInt64(bytes[index]) << UInt64(index * 8)
        }
        return value
    }

    static func parseResponse(_ data: Data) throws -> Credentials {
        let fields = readFields(Array(data))
        guard let android = fields.first(where: { $0.number == 7 && $0.wire == 1 }),
              let security = fields.first(where: { $0.number == 8 && $0.wire == 1 }) else {
            throw DCError.message("checkin 응답에 androidId/securityToken이 없습니다.")
        }
        return Credentials(androidId: readFixed64(android.data), securityToken: readFixed64(security.data))
    }
}
