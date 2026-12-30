import SwiftUI

struct StadeIcon: Hashable {
    fileprivate enum Source: Hashable {
        case asset(String)
        case symbol(String)
    }

    fileprivate let source: Source

    private init(_ asset: String) { source = .asset("Icon" + asset) }

    init(symbol: String) { source = .symbol(symbol) }

    static let accountCircle = StadeIcon("AccountCircle")
    static let add = StadeIcon("Add")
    static let addCircleOutline = StadeIcon("AddCircleOutline")
    static let archive = StadeIcon("Archive")
    static let arrowBack = StadeIcon("ArrowBack")
    static let attachFile = StadeIcon("AttachFile")
    static let backspace = StadeIcon("Backspace")
    static let badge = StadeIcon("Badge")
    static let block = StadeIcon("Block")
    static let bluetoothSearching = StadeIcon("BluetoothSearching")
    static let brokenImage = StadeIcon("BrokenImage")
    static let calendarMonth = StadeIcon("CalendarMonth")
    static let chat = StadeIcon("Chat")
    static let check = StadeIcon("Check")
    static let checkCircle = StadeIcon("CheckCircle")
    static let chevronRight = StadeIcon("ChevronRight")
    static let close = StadeIcon("Close")
    static let contentCopy = StadeIcon("ContentCopy")
    static let contentPaste = StadeIcon("ContentPaste")
    static let delete = StadeIcon("Delete")
    static let description = StadeIcon("Description")
    static let download = StadeIcon("Download")
    static let edit = StadeIcon("Edit")
    static let email = StadeIcon("Email")
    static let emojiEmotions = StadeIcon("EmojiEmotions")
    static let error = StadeIcon("Error")
    static let factCheck = StadeIcon("FactCheck")
    static let fileDownload = StadeIcon("FileDownload")
    static let filterList = StadeIcon("FilterList")
    static let fingerprint = StadeIcon("Fingerprint")
    static let grid3x3 = StadeIcon("Grid3x3")
    static let group = StadeIcon("Group")
    static let groupAdd = StadeIcon("GroupAdd")
    static let groups = StadeIcon("Groups")
    static let image = StadeIcon("Image")
    static let info = StadeIcon("Info")
    static let insertEmoticon = StadeIcon("InsertEmoticon")
    static let key = StadeIcon("Key")
    static let keyboard = StadeIcon("Keyboard")
    static let keyboardArrowDown = StadeIcon("KeyboardArrowDown")
    static let keyboardArrowUp = StadeIcon("KeyboardArrowUp")
    static let lightbulb = StadeIcon("Lightbulb")
    static let link = StadeIcon("Link")
    static let lock = StadeIcon("Lock")
    static let logout = StadeIcon("Logout")
    static let mic = StadeIcon("Mic")
    static let moreVert = StadeIcon("MoreVert")
    static let noAccounts = StadeIcon("NoAccounts")
    static let notifications = StadeIcon("Notifications")
    static let notificationsOff = StadeIcon("NotificationsOff")
    static let openInNew = StadeIcon("OpenInNew")
    static let palette = StadeIcon("Palette")
    static let pause = StadeIcon("Pause")
    static let payments = StadeIcon("Payments")
    static let person = StadeIcon("Person")
    static let personAdd = StadeIcon("PersonAdd")
    static let personRemove = StadeIcon("PersonRemove")
    static let photoCamera = StadeIcon("PhotoCamera")
    static let playArrow = StadeIcon("PlayArrow")
    static let podcasts = StadeIcon("Podcasts")
    static let powerSettingsNew = StadeIcon("PowerSettingsNew")
    static let globe = StadeIcon("Public")
    static let pushPin = StadeIcon("PushPin")
    static let reply = StadeIcon("Reply")
    static let reportProblem = StadeIcon("ReportProblem")
    static let rotateLeft = StadeIcon("RotateLeft")
    static let rotateRight = StadeIcon("RotateRight")
    static let save = StadeIcon("Save")
    static let schedule = StadeIcon("Schedule")
    static let search = StadeIcon("Search")
    static let send = StadeIcon("Send")
    static let sensors = StadeIcon("Sensors")
    static let settings = StadeIcon("Settings")
    static let settingsEthernet = StadeIcon("SettingsEthernet")
    static let share = StadeIcon("Share")
    static let smartToy = StadeIcon("SmartToy")
    static let star = StadeIcon("Star")
    static let starBorder = StadeIcon("StarBorder")
    static let stop = StadeIcon("Stop")
    static let sync = StadeIcon("Sync")
    static let systemUpdateAlt = StadeIcon("SystemUpdateAlt")
    static let timer = StadeIcon("Timer")
    static let touchApp = StadeIcon("TouchApp")
    static let translate = StadeIcon("Translate")
    static let tune = StadeIcon("Tune")
    static let unarchive = StadeIcon("Unarchive")
    static let verified = StadeIcon("Verified")
    static let videocam = StadeIcon("Videocam")
    static let visibilityOff = StadeIcon("VisibilityOff")
    static let volumeOff = StadeIcon("VolumeOff")
    static let volumeUp = StadeIcon("VolumeUp")
    static let wallpaper = StadeIcon("Wallpaper")
    static let warningAmber = StadeIcon("WarningAmber")
    static let wifiOff = StadeIcon("WifiOff")
    static let wifiTethering = StadeIcon("WifiTethering")

    static let all: [StadeIcon] = [
        .accountCircle, .add, .addCircleOutline, .archive, .arrowBack, .attachFile, .backspace, .badge,
        .block, .bluetoothSearching, .brokenImage, .calendarMonth, .chat, .check, .checkCircle, .chevronRight,
        .close, .contentCopy, .contentPaste, .delete, .description, .download, .edit, .email, .emojiEmotions,
        .error, .factCheck, .fileDownload, .filterList, .fingerprint, .grid3x3, .group, .groupAdd, .groups,
        .image, .info, .insertEmoticon, .key, .keyboard, .keyboardArrowDown, .keyboardArrowUp, .lightbulb,
        .link, .lock, .logout, .mic, .moreVert, .noAccounts, .notifications, .notificationsOff, .openInNew,
        .palette, .pause, .payments, .person, .personAdd, .personRemove, .photoCamera, .playArrow, .podcasts,
        .powerSettingsNew, .globe, .pushPin, .reply, .reportProblem, .rotateLeft, .rotateRight, .save,
        .schedule, .search, .send, .sensors, .settings, .settingsEthernet, .share, .smartToy, .star,
        .starBorder, .stop, .sync, .systemUpdateAlt, .timer, .touchApp, .translate, .tune, .unarchive,
        .verified, .videocam, .visibilityOff, .volumeOff, .volumeUp, .wallpaper, .warningAmber, .wifiOff,
        .wifiTethering
    ]

    var hasPicture: Bool {
        switch source {
        case .asset(let name): UIImage(named: name) != nil
        case .symbol(let name): UIImage(systemName: name) != nil
        }
    }
}

struct Icon: View {
    let icon: StadeIcon
    let size: CGFloat

    init(_ icon: StadeIcon, size: CGFloat) {
        self.icon = icon
        self.size = size
    }

    var body: some View {
        switch icon.source {
        case .asset(let name): Image(name).resizable().renderingMode(.template).scaledToFit().frame(width: size, height: size)
        case .symbol(let name): Image(systemName: name).icon(size)
        }
    }
}
