import Foundation
import Testing
@testable import CodaCore

struct ListeningReportTests {
    private func track(_ id: Int) -> Track {
        try! JSONDecoder().decode(Track.self, from: Data(
            "{\"id\":\(id),\"name\":\"Song \(id)\",\"ar\":[{\"id\":1,\"name\":\"Singer\"}],\"al\":{\"id\":1,\"name\":\"Album\"},\"dt\":200000}".utf8))
    }

    private func event(_ trackID: Int, daysAgo: Int, seconds: TimeInterval,
                       now: Date, calendar: Calendar) -> ListeningEvent {
        ListeningEvent(id: UUID(), trackID: trackID,
                       startedAt: calendar.date(byAdding: .day, value: -daysAgo, to: now)!,
                       seconds: seconds, duration: 200)
    }

    /// Period switching must refilter: events from last month count
    /// toward month/year/all only as their dates allow.
    @Test func periodsFilterByDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        calendar.firstWeekday = 2
        // Thursday 2026-12-24 15:00 Shanghai.
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 24, hour: 15))!
        let tracks = [1: track(1)]
        let events = [
            event(1, daysAgo: 1, seconds: 600, now: now, calendar: calendar),   // this week
            event(1, daysAgo: 10, seconds: 600, now: now, calendar: calendar),  // this month, not week
            event(1, daysAgo: 60, seconds: 600, now: now, calendar: calendar),  // this year, not month
            event(1, daysAgo: 400, seconds: 600, now: now, calendar: calendar), // last year
        ]
        func minutes(_ period: ListeningReportPeriod, offset: Int = 0) -> Int {
            ListeningReport(events: events, tracks: tracks, period: period,
                            offset: offset, now: now, calendar: calendar).minutes
        }
        #expect(minutes(.week) == 10)
        #expect(minutes(.month) == 20)
        #expect(minutes(.year) == 30)
        #expect(minutes(.all) == 40)
        // offset 1 is the previous period (label: 上周 / 2026年11月):
        // the 12-14 event is last week, November has no events.
        #expect(minutes(.month, offset: 1) == 0)
        #expect(minutes(.week, offset: 1) == 10)
    }
}
