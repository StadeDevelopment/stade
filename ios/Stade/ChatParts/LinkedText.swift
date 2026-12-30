import StadeKit
import SwiftUI

struct LinkedText: View {
    let text: String
    let tone: Color

    var body: some View { Text(Self.linked(text, tone)).tint(tone) }

    static func linked(_ text: String, _ tone: Color) -> AttributedString {
        var result = AttributedString()
        var cursor = text.startIndex
        for span in LinkFinder.links(in: text) {
            guard let range = Range(span.range, in: text), let address = URL(string: span.url) else { continue }
            result += AttributedString(text[cursor..<range.lowerBound])
            var link = AttributedString(text[range])
            link.link = address
            link.underlineStyle = .single
            link.foregroundColor = tone
            result += link
            cursor = range.upperBound
        }
        return result + AttributedString(text[cursor...])
    }
}
