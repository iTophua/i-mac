import AppKit
import EventKit
import SwiftUI

/// 日历模型：今日事件（EventKit，需日历权限）
@MainActor
final class NotchCalendarModel: ObservableObject {
    static let shared = NotchCalendarModel()

    struct Event: Identifiable, Equatable {
        var id: String { "\(title)-\(start.timeIntervalSince1970)" }
        let title: String
        let start: Date
        let end: Date
        let isAllDay: Bool
        let calendarColor: NSColor

        var isNow: Bool {
            start <= Date() && Date() < end
        }

        var isPast: Bool {
            end <= Date()
        }
    }

    @Published private(set) var events: [Event] = []
    @Published private(set) var authorization: EKAuthorizationStatus = .notDetermined

    private let store = EKEventStore()
    private var refreshTimer: Timer?

    private init() {}

    func activate() {
        Task {
            let granted = (try? await store.requestFullAccessToEvents()) ?? false
            await MainActor.run {
                self.authorization = EKEventStore.authorizationStatus(for: .event)
                if granted {
                    self.refresh()
                    self.startAutoRefresh()
                }
            }
        }
    }

    func deactivate() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func startAutoRefresh() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func refresh() {
        let calendars = store.calendars(for: .event)
        let predicate = store.predicateForEvents(
            withStart: Calendar.current.startOfDay(for: Date()),
            end: Calendar.current.startOfDay(for: Date()).addingTimeInterval(86400),
            calendars: calendars
        )
        let fetched = store.events(matching: predicate)
        events = fetched
            .compactMap { event in
                guard let title = event.title, !title.isEmpty else { return nil }
                return Event(
                    title: title,
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    calendarColor: event.calendar.color
                )
            }
            .sorted { $0.start < $1.start }
    }
}

/// 日历 tab（Atoll NotchCalendarView 风格：今日事件时间线）
struct NotchCalendarTab: View {
    @ObservedObject private var model = NotchCalendarModel.shared

    var body: some View {
        Group {
            switch model.authorization {
            case .authorized, .fullAccess:
                if model.events.isEmpty {
                    emptyState("calendar.badge.exclamationmark", "今天没有日程")
                } else {
                    eventList
                }
            case .denied, .restricted:
                emptyState("lock", "日历权限未授权\n（设置 → 隐私与安全性 → 日历）")
            default:
                ProgressView("请求日历权限…")
                    .tint(.white)
            }
        }
        .onAppear { model.activate() }
    }

    private var eventList: some View {
        VStack(spacing: 0) {
            HStack {
                Text(Date().formatted(.dateTime.month().day().weekday()))
                    .font(.system(.headline, design: .rounded))
                    .foregroundStyle(.white)
                Spacer()
                Text("\(model.events.count) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.4))
            }
            .padding(.bottom, DS.Space.s2)

            ScrollView {
                VStack(spacing: DS.Space.s1) {
                    ForEach(model.events.prefix(10)) { event in
                        eventRow(event)
                    }
                }
            }
        }
    }

    private func eventRow(_ event: NotchCalendarModel.Event) -> some View {
        HStack(spacing: DS.Space.s2) {
            // 时间线圆点/色条
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(nsColor: event.calendarColor))
                .frame(width: 3, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.caption.weight(event.isNow ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(event.isPast ? 0.35 : 0.9))
                    .lineLimit(1)
                if event.isAllDay {
                    Text("全天")
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.4))
                } else {
                    Text("\(event.start.formatted(.dateTime.hour().minute())) – \(event.end.formatted(.dateTime.hour().minute()))")
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.4))
                }
            }

            Spacer()

            if event.isNow {
                Text("进行中")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.orange.opacity(0.15)))
            }
        }
        .padding(.horizontal, DS.Space.s2)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(.white.opacity(event.isNow ? 0.06 : 0.03))
        )
    }

    private func emptyState(_ icon: String, _ text: String) -> some View {
        VStack(spacing: DS.Space.s2) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.white.opacity(0.35))
            Text(text)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.45))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}
