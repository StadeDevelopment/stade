import StadeKit
import StadeUI
import SwiftUI

struct PictureEditor: View {
    private enum Mode {
        case crop
        case draw
    }

    static let swatches: [(color: UInt32, name: ChatTextKey)] = [
        (0xff0000, .colorRed), (0xffc107, .colorYellow), (0x2196f3, .colorBlue), (0x4caf50, .colorGreen), (0xffffff, .colorWhite),
        (0x000000, .colorBlack)
    ]
    private static let space = "picture"

    @Environment(\.chatStrings) private var strings
    @State private var mode = Mode.crop
    @State private var crop: CropArea
    @State private var strokes = [PictureStroke]()
    @State private var color = swatches[0].color
    @State private var isDrawing = false
    @State private var isSaving = false
    @State private var dragStart: CropArea?
    @State private var notice: ChatNotice?
    let contents: Data
    let picture: UIImage
    let isCircular: Bool
    let onSave: (Data) -> Void
    let onCancel: () -> Void

    init?(contents: Data, isCircular: Bool = false, onSave: @escaping (Data) -> Void, onCancel: @escaping () -> Void) {
        guard let decoded = MessageImage.decoded(contents, maximumEdge: 2048, maximumPixels: 100_000_000) else { return nil }
        self.contents = contents
        picture = UIImage(cgImage: decoded)
        self.isCircular = isCircular
        self.onSave = onSave
        self.onCancel = onCancel
        _crop = State(initialValue: isCircular ? CropArea.full.square(width: decoded.width, height: decoded.height) : .full)
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            GeometryReader { space in
                let ratio = picture.size.width / picture.size.height
                let width = max(1, space.size.width - 64), height = max(1, space.size.height - 24)
                let size = width / ratio <= height ? CGSize(width: width, height: width / ratio) : CGSize(width: height * ratio, height: height)
                canvas(size).frame(width: size.width, height: size.height).position(x: space.size.width / 2, y: space.size.height / 2)
            }
            .environment(\.layoutDirection, .leftToRight)
            if mode == .draw { swatches } else {
                Button(strings(.resetCropAction)) { crop = fitted(.full) }.typography(.titleSmall).frame(minHeight: 44).padding(12)
            }
        }
        .foregroundStyle(.white)
        .tint(.white)
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .chatNotice($notice)
        .interactiveDismissDisabled()
        .accessibilityIdentifier("pictureEditor")
    }

    private var toolbar: some View {
        HStack {
            ChatIconButton(icon: .close, title: strings(.cancel), action: onCancel).disabled(isSaving)
            Spacer()
            if !isCircular {
                ChatIconButton(icon: StadeIcon(symbol: "crop"), title: strings(.cropToolAction)) { mode = .crop }.opacity(mode == .crop ? 1 : 0.5)
                ChatIconButton(icon: .edit, title: strings(.drawToolAction)) { mode = .draw }.opacity(mode == .draw ? 1 : 0.5)
                Spacer()
            }
            if isSaving {
                ProgressView().tint(.white).frame(width: 44, height: 44)
            } else {
                ChatIconButton(icon: .check, title: strings(.saveEditsAction), action: save).accessibilityIdentifier("savePicture")
            }
        }
        .padding(6)
    }

    private var swatches: some View {
        HStack(spacing: 10) {
            ForEach(Self.swatches, id: \.color) { swatch, name in
                Button { color = swatch } label: {
                    Circle().fill(TonePair(swatch, swatch).color)
                        .overlay { Circle().stroke(.white.opacity(0.4)) }
                        .frame(width: swatch == color ? 32 : 26, height: swatch == color ? 32 : 26)
                        .frame(width: 36, height: 44)
                }
                .buttonStyle(StadePressStyle())
                .accessibilityLabel(strings(name))
                .accessibilityAddTraits(swatch == color ? .isSelected : [])
            }
            ChatIconButton(icon: StadeIcon(symbol: "arrow.uturn.backward"), title: strings(.undoAction)) { _ = strokes.popLast() }.disabled(strokes.isEmpty)
        }
        .padding(12)
    }

    private func canvas(_ size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            Image(uiImage: picture).resizable().accessibilityHidden(true)
            Canvas { context, _ in
                for stroke in strokes { draw(stroke, size, in: context) }
                if mode == .crop { shade(size, in: context) }
            }
            .gesture(drawing(size), including: mode == .draw ? .all : .none)
            if mode == .crop { handles(size) }
        }
        .coordinateSpace(.named(Self.space))
    }

    private func draw(_ stroke: PictureStroke, _ size: CGSize, in context: GraphicsContext) {
        let line = PictureStroke.width * size.width, tone = GraphicsContext.Shading.color(TonePair(stroke.color, stroke.color).color)
        let points = stroke.points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        if points.count == 1 {
            context.fill(Path(ellipseIn: CGRect(x: points[0].x - line / 2, y: points[0].y - line / 2, width: line, height: line)), with: tone)
        } else {
            context.stroke(Path { $0.addLines(points) }, with: tone, style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
        }
    }

    private func shade(_ size: CGSize, in context: GraphicsContext) {
        let area = frame(size)
        let hole = isCircular ? Path(ellipseIn: area) : Path(area)
        var cover = Path(CGRect(origin: .zero, size: size))
        cover.addPath(hole)
        context.fill(cover, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
        context.stroke(hole, with: .color(.white), lineWidth: 2)
    }

    private func frame(_ size: CGSize) -> CGRect {
        CGRect(
            x: crop.left * size.width, y: crop.top * size.height,
            width: (crop.right - crop.left) * size.width, height: (crop.bottom - crop.top) * size.height
        )
    }

    private func handles(_ size: CGSize) -> some View {
        let area = frame(size)
        return ZStack(alignment: .topLeading) {
            Color.clear.contentShape(Rectangle())
                .frame(width: area.width, height: area.height)
                .position(x: area.midX, y: area.midY)
                .gesture(dragging(size) { $0.moved(x: $1, y: $2) })
            ForEach(CropArea.Corner.allCases, id: \.self) { corner in
                Circle().fill(.white)
                    .frame(width: 24, height: 24)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .position(position(of: corner, area))
                    .gesture(dragging(size) { $0.resized(corner, x: $1, y: $2) })
            }
        }
        .accessibilityHidden(true)
    }

    private func position(of corner: CropArea.Corner, _ area: CGRect) -> CGPoint {
        switch corner {
        case .topLeft: CGPoint(x: area.minX, y: area.minY)
        case .topRight: CGPoint(x: area.maxX, y: area.minY)
        case .bottomLeft: CGPoint(x: area.minX, y: area.maxY)
        case .bottomRight: CGPoint(x: area.maxX, y: area.maxY)
        }
    }

    private func dragging(_ size: CGSize, _ change: @escaping (CropArea, Double, Double) -> CropArea) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let start = dragStart ?? crop
                dragStart = start
                crop = fitted(change(start, value.translation.width / size.width, value.translation.height / size.height))
            }
            .onEnded { _ in dragStart = nil }
    }

    private func drawing(_ size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let point = CGPoint(x: value.location.x / size.width, y: value.location.y / size.height)
                if isDrawing, let last = strokes.indices.last {
                    strokes[last].points.append(point)
                } else {
                    strokes.append(PictureStroke(points: [point], color: color))
                    isDrawing = true
                }
            }
            .onEnded { _ in isDrawing = false }
    }

    private func fitted(_ area: CropArea) -> CropArea {
        isCircular ? area.square(width: Int(picture.size.width), height: Int(picture.size.height)) : area
    }

    private func save() {
        isSaving = true
        let contents = contents, crop = crop, strokes = strokes
        Task {
            if let edited = await Self.edited(contents, crop: crop, strokes: strokes) { return onSave(edited) }
            isSaving = false
            notice = ChatNotice(text: strings(.operationFailed), kind: .error)
        }
    }

    static func edited(_ contents: Data, crop: CropArea, strokes: [PictureStroke]) async -> Data? {
        await Task.detached(priority: .userInitiated) { try? PictureEditing.apply(crop: crop, strokes: strokes, to: contents) }.value
    }
}
