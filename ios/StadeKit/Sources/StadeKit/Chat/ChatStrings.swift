import Foundation
import StadeUI

public enum ChatTextKey: String, CaseIterable, Sendable {
    case addressCopied
    case archiveChatAction
    case archiveSettingsTitle
    case archivedChatsTitle
    case attachPhoto
    case back
    case backToChatsAction
    case cancel
    case cancelReply
    case cancelSelection
    case changeAvatarAction
    case chatWallpaperOffSubtitle
    case chatWallpaperOnSubtitle
    case chatWallpaperTitle
    case closeAction
    case closePhoto
    case closeSearch
    case copyAddressAction
    case copyImageAction
    case copyMessage
    case createStickerAction
    case cropToolAction
    case delete
    case deleteMessagesForMe
    case deleteScheduledMessage
    case deleteStickerConfirmBody
    case deleteStickerConfirmTitle
    case drawToolAction
    case emojiPickerAction
    case emojiTabLabel
    case imageCopied
    case imageCopyFailed
    case imageSaveFailed
    case imageSaved
    case importStickersAction
    case importStickersHint
    case keepChatsArchivedSubtitle
    case keepChatsArchivedTitle
    case linkPreviewsSettingSubtitle
    case linkPreviewsSettingTitle
    case messageCopied
    case messageScheduled
    case moneroAmountLabel
    case moneroPaymentLabel
    case muteChatAction
    case myProfileTitle
    case noArchivedChats
    case noCustomEmojiYet
    case noMoneroWalletFound
    case noScheduledMessages
    case noStarredMessages
    case noStickersYet
    case offline
    case online
    case openInWalletAction
    case originalMessageUnavailable
    case padAttachMedia
    case photoMessage
    case photoSendFailed
    case photoTooBig
    case pinChatAction
    case pinMessageAction
    case pinnedMessageLabel
    case pinnedMessagesBanner
    case profileAboutPlaceholder
    case profileAboutSection
    case profileSaved
    case profileSharedNote
    case profileStatusDnd
    case profileStatusIdle
    case profileStatusManualNote
    case profileStatusNone
    case profileStatusSection
    case recordVoice
    case removeAttachment
    case removeAvatarAction
    case removeAvatarConfirmBody
    case removeAvatarConfirmTitle
    case removeWallpaperAction
    case replyingToLabel
    case resetCropAction
    case rotateLeftAction
    case rotateRightAction
    case saveAction
    case saveEditsAction
    case saveImageAction
    case saveStickerAction
    case saveStickerToPackAction
    case scheduleConfirmAction
    case scheduleDeliveryAt
    case scheduleMessagePickDate
    case scheduleMessagePickTime
    case scheduleNextAction
    case scheduleTextOnly
    case scheduleTimeInPast
    case scheduledMessagesBanner
    case scheduledMessagesSheetTitle
    case searchFilterAction
    case searchFilterAll
    case searchFilterBrowsing
    case searchFilterMedia
    case searchFilterStickers
    case searchFilterVoice
    case searchInChatAction
    case searchInChatCount
    case searchInChatNext
    case searchInChatNoResults
    case searchInChatPlaceholder
    case searchInChatPrevious
    case selectedCount
    case sendButton
    case sendFailed
    case showKeyboardAction
    case starMessageAction
    case starredMessagesSubtitle
    case starredMessagesTitle
    case stickerCreationFailed
    case stickerGifTooLarge
    case stickerMakerTitle
    case stickerMessage
    case stickerPackDeleteAction
    case stickerPackDeleteBody
    case stickerPackDeleteTitle
    case stickerSavedToPack
    case stickersImportDuplicates
    case stickersImportUnreadable
    case stickersImported
    case stickersImportedNone
    case stickersTabLabel
    case stopRecording
    case tapToPlayVideo
    case typeMessagePlaceholder
    case typingIndicator
    case typingSignalSettingSubtitle
    case typingSignalSettingTitle
    case unarchiveAllConfirmBody
    case unarchiveAllConfirmTitle
    case unarchiveAllSubtitle
    case unarchiveAllTitle
    case unarchiveChatAction
    case understood
    case undoAction
    case unmuteChatAction
    case unpinChatAction
    case unpinMessageAction
    case unstarMessageAction
    case unsupportedMessage
    case videoAttached
    case videoMessage
    case videoSendFailed
    case videoTooBig
    case voiceCancelRecording
    case voiceCodecUnavailable
    case voiceMaxDurationReached
    case voiceMessage
    case voicePlaybackFailed
    case voiceRecordingFailed
    case voiceSendFailed
    case voiceSlideToCancel
    case voiceTooShort
    case youLabel
}

public struct ChatStrings: Sendable {
    public let localizer: Localizer

    public init(_ language: StadeLanguage) {
        localizer = Localizer(language: language, bundle: .module, tableName: "Chat")
    }

    public var locale: Locale { localizer.language.locale }

    public func callAsFunction(_ key: ChatTextKey) -> String { localizer.text(key.rawValue) }
    public func callAsFunction(_ key: ChatTextKey, _ arguments: any CVarArg...) -> String { localizer.text(key.rawValue, arguments) }
    public func plural(_ key: ChatTextKey, _ count: Int) -> String { localizer.plural(key.rawValue, count) }

    public var labels: ChatText.Labels {
        ChatText.Labels(
            photo: self(.photoMessage), voice: self(.voiceMessage), video: self(.videoMessage), sticker: self(.stickerMessage),
            unsupported: self(.unsupportedMessage)
        )
    }
}
