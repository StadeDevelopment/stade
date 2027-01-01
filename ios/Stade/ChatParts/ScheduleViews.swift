import StadeKit
import StadeUI
import SwiftUI

struct ScheduleMessageDialog: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    @State private var time = Date.now
    @State private var picksTime = false
    let onCancel: () -> Void
    let onConfirm: (Int64) -> Void

    private var target: Date {
        let calendar = Calendar.current
        return calendar.date(from: calendar.dateComponents([.year, .month, .day, .hour, .minute], from: time)) ?? time
    }

    private var milliseconds: Int64 { Int64(target.timeIntervalSince1970 * 1000) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let isFuture = target > context.date
            DialogCard {
                Text(strings(picksTime ? .scheduleMessagePickTime : .scheduleMessagePickDate))
                    .typography(.titleMedium).frame(maxWidth: .infinity, alignment: .leading)
                if picksTime {
                    DatePicker("", selection: $time, displayedComponents: .hourAndMinute).datePickerStyle(.wheel).labelsHidden()
                        .environment(\.locale, Locale(identifier: strings.locale.identifier + "@hours=h23"))
                    Text(isFuture ? strings(.scheduleDeliveryAt, ChatClock.scheduled(milliseconds)) : strings(.scheduleTimeInPast))
                        .typography(.bodySmall)
                        .foregroundStyle(isFuture ? palette.onSurfaceVariant.color : palette.error.color)
                        .accessibilityIdentifier("scheduleTime")
                } else {
                    DatePicker("", selection: $time, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
                        .environment(\.locale, strings.locale)
                }
                HStack(spacing: 8) {
                    Button(strings(picksTime ? .back : .cancel)) { if picksTime { picksTime = false } else { onCancel() } }
                    Button(strings(picksTime ? .scheduleConfirmAction : .scheduleNextAction)) {
                        if picksTime { onConfirm(milliseconds) } else { picksTime = true }
                    }
                    .disabled(picksTime && !isFuture)
                    .accessibilityIdentifier("scheduleNext")
                }
                .buttonStyle(.action(.text))
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
    }
}

struct ScheduledMessagesSheet: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let messages: [ScheduledMessage]
    let onDelete: (ScheduledMessage) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(strings(.scheduledMessagesSheetTitle)).typography(.titleMedium).padding(.horizontal, 20).padding(.vertical, 12)
                if messages.isEmpty {
                    Text(strings(.noScheduledMessages)).typography(.bodyMedium).foregroundStyle(palette.onSurfaceVariant.color)
                        .padding(.horizontal, 20).padding(.vertical, 12)
                }
                ForEach(messages) { message in
                    HStack(spacing: 12) {
                        Icon(.schedule, size: 20).foregroundStyle(palette.primary.color).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(message.text).typography(.bodyMedium).lineLimit(2)
                            Text(ChatClock.scheduled(message.scheduledAt)).typography(.labelMedium).foregroundStyle(palette.onSurfaceVariant.color)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        ChatIconButton(icon: .delete, title: strings(.deleteScheduledMessage)) { onDelete(message) }
                            .foregroundStyle(palette.error.color)
                    }
                    .padding(.leading, 20)
                    .padding(.trailing, 8)
                    .padding(.vertical, 10)
                    Divider()
                }
            }
            .padding(.vertical, 16)
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("scheduledMessages")
    }
}

struct ScheduledMessagesBanner: View {
    @Environment(\.stadePalette) private var palette
    @Environment(\.chatStrings) private var strings
    let count: Int
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            Label { Text(strings.plural(.scheduledMessagesBanner, count)) } icon: { Icon(.schedule, size: 20) }
                .typography(.labelMedium)
                .foregroundStyle(palette.primary.color)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 16)
                .contentShape(Rectangle())
        }
        .buttonStyle(StadePressStyle())
        .accessibilityIdentifier("scheduledBanner")
    }
}
