import SwiftUI
import Testing
import UIKit
@testable import Stade

@MainActor
@Suite("Layout")
struct LayoutTests {
    private func height(of row: some View, _ size: DynamicTypeSize, width: CGFloat) -> CGFloat {
        UIHostingController(rootView: row.dynamicTypeSize(size)).sizeThatFits(in: CGSize(width: width, height: .infinity)).height
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func aStadeIDStaysOnOneLine(_ size: DynamicTypeSize) {
        for width: CGFloat in [288, 343, 370, 640] {
            let row = height(of: StadeIDRow(title: "Stade ID", stadeID: "STADE-WWWW-WWWW-WWWW") {}, size, width: width)
            #expect(row <= height(of: StadeIDRow(title: "Stade ID", stadeID: "S") {}, size, width: width))
        }
        let wrapping = RowButton(title: "Stade ID", subtitle: "STADE-WWWW-WWWW-WWWW", systemImage: "number") {} trailing: { EmptyView() }
        let single = RowButton(title: "Stade ID", subtitle: "S", systemImage: "number") {} trailing: { EmptyView() }
        #expect(height(of: wrapping, .accessibility5, width: 288) > height(of: single, .accessibility5, width: 288))
    }
}
