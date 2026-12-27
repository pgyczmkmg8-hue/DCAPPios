import Foundation

/// 낱말 끝 글자의 받침에 맞춰 조사를 고름
nonisolated enum Josa {
    static func eul(_ word: String) -> String {
        guard let last = word.unicodeScalars.last(where: { CharacterSet.alphanumerics.contains($0) }) else { return word + "를" }
        let v = last.value
        let hasFinal: Bool
        if (0xAC00...0xD7A3).contains(v) { hasFinal = (v - 0xAC00) % 28 != 0 }
        else if (48...57).contains(v) { hasFinal = "013678".unicodeScalars.contains(last) }      // 영·일·삼·육·칠·팔
        else { hasFinal = "lmn".unicodeScalars.contains(Unicode.Scalar(v | 32) ?? "a") }        // 영어: l·m·n으로 끝나면 받침 소리
        return word + (hasFinal ? "을" : "를")
    }
}
