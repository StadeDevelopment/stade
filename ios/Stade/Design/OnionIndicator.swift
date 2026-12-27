import StadeKit
import StadeUI
import SwiftUI

struct OnionIndicator: View {
    private enum Look {
        case offline
        case connecting
        case connected
        case failed
    }

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat

    var body: some View {
        Group {
            if look == .connecting, !reduceMotion {
                TimelineView(.animation(minimumInterval: 1 / 30)) { timeline in
                    let phase = timeline.date.timeIntervalSinceReferenceDate / 0.9
                    drawing(glow: 0.5 - 0.5 * cos(.pi * phase))
                }
            } else {
                drawing(glow: 1)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
        .accessibilityIdentifier("torNotice")
    }

    private var look: Look {
        switch model.onionState {
        case .off, .suspended, .failed(.noNetwork): .offline
        case .starting, .publishing: .connecting
        case .online: .connected
        case .failed: .failed
        }
    }

    private var label: String {
        switch look {
        case .offline: model.onionState == .failed(.noNetwork) ? model.strings(.torOffline) : model.torStatus
        case .connecting: model.strings(.torConnecting)
        case .connected: model.strings(.torConnected)
        case .failed: model.strings(.torFailed)
        }
    }

    private var tone: Color {
        switch look {
        case .offline: palette.offline
        case .connecting: palette.pending
        case .connected: palette.ready
        case .failed: palette.broken
        }
    }

    private func drawing(glow: Double) -> some View {
        Canvas { context, area in
            let (width, height, center) = (area.width, area.height, area.width / 2)
            context.opacity = look == .connecting ? 0.55 + 0.45 * glow : look == .offline ? 0.5 : 1
            var stem = Path()
            stem.move(to: CGPoint(x: center, y: height * 0.06))
            stem.addLine(to: CGPoint(x: center, y: height * 0.28))
            context.stroke(stem, with: .color(tone), style: StrokeStyle(lineWidth: width * 0.07, lineCap: .round))
            let body = Self.bulb(center, height * 0.24, height * 0.96, width * 0.44)
            if look == .connected { context.fill(body, with: .color(tone.opacity(0.31))) }
            context.stroke(body, with: .color(tone), lineWidth: width * 0.09)
            context.stroke(
                Self.bulb(center, height * 0.40, height * 0.86, width * 0.26), with: .color(tone.opacity(0.8)), lineWidth: width * 0.07
            )
            context.stroke(
                Self.bulb(center, height * 0.54, height * 0.74, width * 0.12), with: .color(tone.opacity(0.65)), lineWidth: width * 0.06
            )
            if look == .offline {
                var slash = Path()
                slash.move(to: CGPoint(x: width * 0.14, y: height * 0.10))
                slash.addLine(to: CGPoint(x: width * 0.86, y: height * 0.90))
                context.stroke(slash, with: .color(tone), style: StrokeStyle(lineWidth: width * 0.12, lineCap: .round))
            }
        }
    }

    private static func bulb(_ center: CGFloat, _ top: CGFloat, _ bottom: CGFloat, _ half: CGFloat) -> Path {
        let shoulder = top + (bottom - top) * 0.28
        var path = Path()
        path.move(to: CGPoint(x: center, y: top))
        path.addCurve(
            to: CGPoint(x: center, y: bottom),
            control1: CGPoint(x: center - half * 1.35, y: shoulder), control2: CGPoint(x: center - half * 1.12, y: bottom)
        )
        path.addCurve(
            to: CGPoint(x: center, y: top),
            control1: CGPoint(x: center + half * 1.12, y: bottom), control2: CGPoint(x: center + half * 1.35, y: shoulder)
        )
        return path
    }
}

struct TorCard: View {
    private static let hops = 4

    @Environment(AppModel.self) private var model
    @Environment(\.stadePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var completed = false

    var body: some View {
        Group {
            if let percent { card(percent: percent, complete: false) } else if completed { card(percent: 100, complete: true) }
        }
        .onChange(of: percent, initial: true) { _, value in
            if value != nil { shown = true }
        }
        .task(id: model.onionState == .online) {
            guard model.onionState == .online, shown else { return }
            completed = true
            try? await Task.sleep(for: .seconds(1.6))
            withAnimation { completed = false }
            shown = false
        }
    }

    private var percent: Int? {
        switch model.onionState {
        case .starting(let value): min(max(value, 0), 100)
        case .publishing: 100
        default: nil
        }
    }

    private func card(percent: Int, complete: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || complete)) { timeline in
                let pulse = (timeline.date.timeIntervalSinceReferenceDate / 1.6).truncatingRemainder(dividingBy: 1)
                Canvas { context, size in
                    draw(context, size, fraction: Double(percent) / 100, pulse: complete || reduceMotion ? nil : pulse, complete: complete)
                }
            }
            .frame(height: 28)
            HStack(spacing: 8) {
                Text(model.strings(complete ? .torComplete : .torCircuit))
                    .foregroundStyle(complete ? palette.ready : palette.onBackground.color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !complete { Text("\(percent)%") }
            }
            .typography(.labelLarge, weight: .semibold)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(palette.surfaceContainerHigh.color, in: RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("torCard")
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize, fraction: Double, pulse: Double?, complete: Bool) {
        let radius: CGFloat = 5, middle = size.height / 2, first = radius, span = size.width - 2 * radius
        let idle = palette.onSurfaceVariant.color.opacity(0.28), accent = complete ? palette.ready : palette.primary.color
        func line(to end: CGFloat, _ color: Color, _ width: CGFloat) {
            var path = Path()
            path.move(to: CGPoint(x: first, y: middle))
            path.addLine(to: CGPoint(x: end, y: middle))
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
        }
        func circle(_ x: CGFloat, _ radius: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: x - radius, y: middle - radius, width: radius * 2, height: radius * 2))
        }
        line(to: first + span, idle, 2)
        if fraction > 0 { line(to: first + span * fraction, accent, complete ? 3 : 2) }
        if let pulse, fraction > 0 {
            let x = first + span * fraction * pulse, glow = 1 - abs(pulse - 0.5) * 2
            context.fill(circle(x, radius * 2.1), with: .color(accent.opacity(0.3 * glow)))
            context.fill(circle(x, radius * 0.65), with: .color(accent.opacity(glow)))
        }
        for hop in 0..<Self.hops {
            let place = Double(hop) / Double(Self.hops - 1), x = first + span * place
            let reached = fraction >= place - 0.001
            if reached { context.fill(circle(x, radius), with: .color(accent)) }
            context.stroke(circle(x, radius), with: .color(reached ? accent : idle), lineWidth: 1.5)
        }
    }
}
