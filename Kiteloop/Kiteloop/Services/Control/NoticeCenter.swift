import Foundation
import KiteloopCore

/// Tells the person something wherever they are — a banner on this Mac, a
/// push on every paired phone — and keeps what it told them. An alarm stays
/// open until someone acknowledges it, and one that says how often is sent
/// again while it waits.
@MainActor @Observable
final class NoticeCenter {
    static let shared = NoticeCenter()

    var log = NoticeLog()
    /// Moves whenever a notice is written, so a page that shows them knows to
    /// read again.
    private(set) var revision = 0
    /// The alarms nobody has acknowledged, as the log has them: read when
    /// the app starts and after every notice written, so a page asks for
    /// them without reading a file.
    private(set) var waiting: [Notice] = []
    /// Sends a notice to the phones and answers what became of it.
    var push: (Notice, TimeInterval?) async -> String = { notice, keepFor in
        await PushRelay.shared.notice(notice, keepFor: keepFor)
    }
    /// Shows a notice on this Mac.
    var banner: (Notice) -> Void = { NotificationService.shared.notify(of: $0) }
    var now: () -> Date = Date.init
    /// Waits until a reminder falls due; a test steps past it.
    var wait: (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }

    private var reminders: [String: Task<Void, Never>] = [:]

    init() {}

    /// Raises a notice: sends it, shows it, keeps it, and for an alarm with
    /// reminders, arranges the next one. Answers the notice as kept.
    @discardableResult
    func raise(_ notice: Notice, keepFor: TimeInterval? = nil) async -> Notice {
        banner(notice)
        let sent = await send(notice, keepFor: keepFor)
        remindLater(sent)
        return sent
    }

    /// One sending of a notice, written down.
    private func send(_ notice: Notice, keepFor: TimeInterval? = nil) async -> Notice {
        var sent = notice
        sent.told = await push(notice, keepFor)
        sent.sent += 1
        sent.lastSentAt = now()
        keep(sent)
        return sent
    }

    /// The reminder an unacknowledged alarm has coming, if any.
    private func remindLater(_ notice: Notice) {
        reminders[notice.id]?.cancel()
        reminders[notice.id] = nil
        guard let due = notice.reminderDue else { return }
        reminders[notice.id] = Task { [weak self] in
            guard let self else { return }
            await self.wait(max(0, due.timeIntervalSince(self.now())))
            guard !Task.isCancelled else { return }
            await self.remind(notice.id)
        }
    }

    /// Sends an alarm again if it still waits, as the log has it now.
    private func remind(_ id: String) async {
        reminders[id] = nil
        guard let notice = log.notice(id, now: now()), notice.reminderDue != nil else { return }
        remindLater(await send(notice))
    }

    /// The person has seen it: its reminders stop. Nil for no such notice;
    /// one already acknowledged is answered as it stands.
    func acknowledge(_ id: String) -> Notice? {
        guard var notice = log.notice(id, now: now()) else { return nil }
        reminders[id]?.cancel()
        reminders[id] = nil
        guard notice.acknowledgedAt == nil else { return notice }
        notice.acknowledgedAt = now()
        keep(notice)
        return notice
    }

    /// The person opened it: the first time is written down. Nil for no such
    /// notice; one already opened is answered as it stands. An alarm is not
    /// acknowledged by being opened.
    func open(_ id: String) -> Notice? {
        guard var notice = log.notice(id, now: now()) else { return nil }
        guard notice.openedAt == nil else { return notice }
        notice.openedAt = now()
        keep(notice)
        return notice
    }

    private func keep(_ notice: Notice) {
        log.append(notice)
        revision += 1
        readWaiting()
    }

    private func readWaiting() {
        waiting = log.all(now: now()).filter(\.awaitsAcknowledgement)
    }

    /// The waiting alarms about a project, by any of the names it goes by.
    func alarms(about names: Set<String>) -> [Notice] {
        waiting.filter { $0.project.map(names.contains) ?? false }
    }

    /// The waiting alarms no reading holds, as the waiting list takes them.
    func unclaimedAlarms(by readings: [WaitingOnYou.ProjectReading]) -> [WaitingOnYou.ProjectReading.Waiter] {
        alarms(besides: Set(readings.flatMap(\.alarms).map(\.id))).map { alarm in
            .init(id: alarm.id, title: alarm.title, detail: alarm.body, since: alarm.at, source: alarm.source)
        }
    }

    /// The waiting alarms none of `claimed` holds: the ones that name no
    /// open project.
    func alarms(besides claimed: Set<String>) -> [Notice] {
        waiting.filter { !claimed.contains($0.id) }
    }

    /// The notices kept, newest first.
    func recent(limit: Int, waitingOnly: Bool = false, unreadOnly: Bool = false) -> [Notice] {
        let all = log.all(now: now()).reversed()
        return Array(all.filter { (!waitingOnly || $0.awaitsAcknowledgement) && (!unreadOnly || $0.openedAt == nil) }
            .prefix(limit))
    }

    var unreadCount: Int { log.all(now: now()).filter { $0.openedAt == nil }.count }

    var waitingCount: Int { log.all(now: now()).filter(\.awaitsAcknowledgement).count }

    /// After a launch: the alarms that still wait get the reminders they are owed.
    func resume() {
        readWaiting()
        for notice in log.all(now: now()) where notice.reminderDue != nil { remindLater(notice) }
    }
}
