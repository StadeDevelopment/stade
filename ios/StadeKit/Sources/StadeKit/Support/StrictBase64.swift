import Foundation

enum StrictBase64 {
    static func decode(_ text: String) -> Data? {
        guard let data = Data(base64Encoded: text), KotlinText.sameBytes(data.base64EncodedString(), text) else { return nil }
        return data
    }
}
