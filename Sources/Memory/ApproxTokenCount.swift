import Foundation

/// 粗略 Token 估算，只给上下文截断用。
/// 汉字和其它非 ASCII 字符按 1 个算，ASCII 每 4 个字符算 1 个。
enum ApproxTokenCount {
    static func estimate(_ text: String) -> Int {
        var tokens = 0
        var ascii = 0
        func flush() {
            if ascii > 0 {
                tokens += (ascii + 3) / 4
                ascii = 0
            }
        }
        for scalar in text.unicodeScalars {
            if scalar.isASCII {
                ascii += 1
            } else {
                flush()
                tokens += 1
            }
        }
        flush()
        return tokens
    }
}
