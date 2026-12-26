import StadeKit
import StadeUI
import Testing

@Suite("Chat wording")
struct ChatWordingTests {
    @Test(arguments: StadeLanguage.allCases) func everyKeyHasWording(_ language: StadeLanguage) {
        let known = ChatStrings(language).localizer.keys
        for key in ChatTextKey.allCases {
            #expect(known.contains(key.rawValue) || (known.contains(key.rawValue + ".one") && known.contains(key.rawValue + ".other")), "\(key)")
        }
        #expect(known == ChatStrings(.english).localizer.keys)
    }

    @Test func wordingIsFilledIn() {
        let turkish = ChatStrings(.turkish)
        #expect(turkish(.searchInChatCount, 2, 5) == "2 / 5")
        #expect(turkish(.moneroAmountLabel, "1.5") == "1.5 XMR istendi")
        #expect(turkish.plural(.scheduledMessagesBanner, 1) == "1 planlanmış mesajın var")
        #expect(turkish.plural(.unarchiveAllConfirmBody, 3) == "3 sohbet sohbet listene geri taşınacak.")
        #expect(ChatStrings(.english).plural(.scheduledMessagesBanner, 3) == "There are 3 scheduled messages")
    }
}
