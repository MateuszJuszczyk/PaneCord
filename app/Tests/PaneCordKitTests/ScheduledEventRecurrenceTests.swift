import Foundation
import Testing
import PaneCordCore
@testable import PaneCordKit

@MainActor
@Suite struct ScheduledEventRecurrenceTests {
    private func model() async -> AppModel {
        let model = AppModel(service: MockDiscordClient(), persistsAppearance: false)
        await model.bootstrap()
        return model
    }

    private func firstGuild(_ model: AppModel) -> Snowflake? {
        model.guildNodes.flatMap(\.allGuilds).first?.id
    }

    private func weekly() -> RecurrenceRule {
        RecurrenceRule(start: "2026-05-01T18:00:00Z", frequency: .weekly, interval: 1,
                       byWeekday: [0, 2])
    }

    // MARK: - The model

    @Test func aOneOffEventCarriesNoRuleAndNoExceptions() {
        let event = ScheduledEvent(id: 1, name: "Launch", start: Date(), status: .scheduled,
                                   entityType: .voice)
        #expect(!event.isRecurring)
        #expect(event.recurrenceRule == nil)
        #expect(event.exceptions.isEmpty)
        #expect(event.cancelledOccurrences.isEmpty)
        #expect(event.movedOccurrences.isEmpty)
    }

    @Test func exceptionsSplitIntoCancelledAndMoved() {
        let cancelled = ScheduledEventException(eventID: 1, isCanceled: true)
        let moved = ScheduledEventException(eventID: 1, start: Date(), isCanceled: false)
        let event = ScheduledEvent(id: 1, name: "Weekly", start: Date(), status: .scheduled,
                                   entityType: .voice, recurrenceRule: weekly(),
                                   exceptions: [cancelled, moved])
        #expect(event.isRecurring)
        #expect(event.cancelledOccurrences.count == 1)
        #expect(event.movedOccurrences.count == 1)
        #expect(event.cancelledOccurrences[0].isCanceled)
        #expect(!event.movedOccurrences[0].isCanceled)
    }

    // MARK: - The summary

    @Test func theSummaryNamesTheFrequencyAndTheDays() {
        let rule = RecurrenceRule(start: "2026-05-01T18:00:00Z", frequency: .weekly,
                                  interval: 1, byWeekday: [0])
        let summary = rule.summary
        #expect(summary.contains(RecurrenceRule.weekdayName(0)))
        // A single interval reads "Every week", not "Every 1 weeks".
        #expect(!summary.contains("1"))
    }

    @Test func anIntervalAboveOneIsNamed() {
        let rule = RecurrenceRule(start: "2026-05-01T18:00:00Z", frequency: .weekly, interval: 2)
        #expect(rule.summary.contains("2"))
    }

    @Test func aCountIsNamed() {
        let rule = RecurrenceRule(start: "2026-05-01T18:00:00Z", frequency: .daily, count: 10)
        #expect(rule.summary.contains("10"))
    }

    @Test func weekdayNamesStartAtMonday() {
        // Discord numbers Monday as 0, while `Calendar` starts its symbols at Sunday.
        let monday = RecurrenceRule.weekdayName(0)
        let sunday = RecurrenceRule.weekdayName(6)
        #expect(monday != sunday)
        #expect(monday == Calendar.current.weekdaySymbols[1])
        #expect(sunday == Calendar.current.weekdaySymbols[0])
        // An out-of-range day falls back to its number rather than crashing.
        #expect(RecurrenceRule.weekdayName(9) == "9")
    }

    @Test func theLastWeekdayOfTheMonthIsNamedAsSuch() {
        #expect(RecurrenceRule.ordinal(-1) == LocalizedString.string("members.events.recurrence.last"))
        #expect(RecurrenceRule.ordinal(2).contains("2"))
    }

    @Test func anUnknownFrequencyStillSummarises() {
        let rule = RecurrenceRule(start: "2026-05-01T18:00:00Z", frequency: .unknown)
        #expect(!rule.summary.isEmpty)
    }

    // MARK: - The projection

    @Test func theCoreProjectionMapsEveryRuleField() {
        let view = RecurrenceRuleView(
            start: "2026-05-01T18:00:00Z", end: "2026-08-01T18:00:00Z", frequency: 2,
            interval: 3, byWeekday: Data([0, 2]), byNWeekday: [NWeekdayView(n: 2, day: 1)],
            byMonth: Data([5]), byMonthDay: [-1], byYearDay: [100], count: 10)
        let rule = CoreDiscordClient.recurrenceRule(view)
        #expect(rule.start == "2026-05-01T18:00:00Z")
        #expect(rule.end == "2026-08-01T18:00:00Z")
        #expect(rule.frequency == .weekly)
        #expect(rule.interval == 3)
        #expect(rule.byWeekday == [0, 2])
        #expect(rule.byNWeekday == [RecurrenceRule.NWeekday(n: 2, day: 1)])
        #expect(rule.byMonth == [5])
        #expect(rule.byMonthDay == [-1])
        #expect(rule.byYearDay == [100])
        #expect(rule.count == 10)
    }

    @Test func anUnknownFrequencyProjectsAsUnknown() {
        let view = RecurrenceRuleView(start: "2026-05-01T18:00:00Z", end: nil, frequency: 9,
                                      interval: 1, byWeekday: Data(), byNWeekday: [],
                                      byMonth: Data(), byMonthDay: [], byYearDay: [], count: nil)
        #expect(CoreDiscordClient.recurrenceRule(view).frequency == .unknown)
    }

    @Test func aRuleSurvivesTheRoundTripThroughTheView() {
        let rule = RecurrenceRule(start: "2026-05-01T18:00:00Z", end: nil, frequency: .monthly,
                                  interval: 2, byWeekday: [1], byNWeekday: [.init(n: -1, day: 4)],
                                  byMonth: [5], byMonthDay: [-1], byYearDay: [], count: nil)
        let view = CoreDiscordClient.recurrenceRuleView(rule)
        #expect(CoreDiscordClient.recurrenceRule(view) == rule)
    }

    @Test func anExceptionProjectsItsTimes() {
        let view = ScheduledEventExceptionView(
            eventId: 7, scheduledStartTime: "2026-05-08T18:00:00Z",
            scheduledEndTime: "2026-05-08T20:00:00Z", isCanceled: false)
        let exception = CoreDiscordClient.scheduledEventException(view)
        #expect(exception.eventID == 7)
        #expect(exception.start != nil)
        #expect(exception.end != nil)
        #expect(exception.rawStart == "2026-05-08T18:00:00Z")
        #expect(!exception.isCanceled)
    }

    @Test func aCancelledExceptionCarriesNoTime() {
        let view = ScheduledEventExceptionView(eventId: 7, scheduledStartTime: nil,
                                               scheduledEndTime: nil, isCanceled: true)
        let exception = CoreDiscordClient.scheduledEventException(view)
        #expect(exception.start == nil)
        #expect(exception.rawStart == nil)
        #expect(exception.isCanceled)
    }

    // MARK: - The draft

    @Test func aDraftCarryingOnlyARuleIsNotEmpty() {
        let draft = ScheduledEventDraft(recurrenceRule: weekly())
        #expect(!draft.isEmpty)
        #expect(ScheduledEventDraft().isEmpty)
    }

    // MARK: - The mock and the model

    @Test func creatingARecurringEventKeepsTheRule() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.loadScheduledEvents(guild: guild)
        await model.createScheduledEvent(guild, draft: ScheduledEventDraft(
            name: "Weekly", start: Date().addingTimeInterval(3_600), entityType: .external,
            location: "The park", recurrenceRule: weekly()))
        let created = (model.scheduledEventsByGuild[guild] ?? []).first { $0.name == "Weekly" }
        #expect(created?.isRecurring == true)
        #expect(created?.recurrenceRule?.frequency == .weekly)
        #expect(created?.recurrenceRule?.byWeekday == [0, 2])
    }

    @Test func cancellingAnOccurrenceAddsAnException() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.loadScheduledEvents(guild: guild)
        await model.createScheduledEvent(guild, draft: ScheduledEventDraft(
            name: "Weekly", start: Date().addingTimeInterval(3_600), entityType: .external,
            location: "The park", recurrenceRule: weekly()))
        guard let event = (model.scheduledEventsByGuild[guild] ?? []).first(where: { $0.name == "Weekly" }) else {
            Issue.record("the mock did not keep the event")
            return
        }
        let applied = await model.createScheduledEventException(event.id, start: nil, end: nil, isCanceled: true)
        #expect(applied)
        let updated = (model.scheduledEventsByGuild[guild] ?? []).first { $0.id == event.id }
        #expect(updated?.cancelledOccurrences.count == 1)
        #expect(model.scheduledEventError == nil)
    }

    @Test func restoringAnOccurrenceDropsTheException() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.loadScheduledEvents(guild: guild)
        await model.createScheduledEvent(guild, draft: ScheduledEventDraft(
            name: "Weekly", start: Date().addingTimeInterval(3_600), entityType: .external,
            location: "The park", recurrenceRule: weekly()))
        guard let event = (model.scheduledEventsByGuild[guild] ?? []).first(where: { $0.name == "Weekly" }) else {
            Issue.record("the mock did not keep the event")
            return
        }
        await model.createScheduledEventException(event.id, start: nil, end: nil, isCanceled: true)
        let applied = await model.deleteScheduledEventException(event.id, exception: event.id)
        #expect(applied)
        let updated = (model.scheduledEventsByGuild[guild] ?? []).first { $0.id == event.id }
        #expect(updated?.exceptions.isEmpty == true)
    }

    @Test func aOneOffEventRefusesAnOccurrence() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.loadScheduledEvents(guild: guild)
        guard let event = (model.scheduledEventsByGuild[guild] ?? []).first(where: { !$0.isRecurring }) else {
            Issue.record("the mock seeds no one-off event")
            return
        }
        let applied = await model.createScheduledEventException(event.id, start: nil, end: nil, isCanceled: true)
        #expect(!applied)
        #expect(model.scheduledEventError != nil)
    }

    @Test func aCancelledOccurrenceCarryingATimeIsRefused() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        await model.loadScheduledEvents(guild: guild)
        await model.createScheduledEvent(guild, draft: ScheduledEventDraft(
            name: "Weekly", start: Date().addingTimeInterval(3_600), entityType: .external,
            location: "The park", recurrenceRule: weekly()))
        guard let event = (model.scheduledEventsByGuild[guild] ?? []).first(where: { $0.name == "Weekly" }) else {
            Issue.record("the mock did not keep the event")
            return
        }
        let applied = await model.createScheduledEventException(event.id, start: Date(), end: nil, isCanceled: true)
        #expect(!applied)
        #expect(model.scheduledEventError != nil)
    }

    @Test func aGatewayChangeReloadsOnlyACachedGuild() async {
        let model = await model()
        guard let guild = firstGuild(model) else {
            Issue.record("the mock seeds no guild")
            return
        }
        // Nothing is cached yet, so the change is ignored rather than fetching.
        await model.handleScheduledEventsChanged(guild: guild)
        #expect(model.scheduledEventsByGuild[guild] == nil)
        await model.loadScheduledEvents(guild: guild)
        let before = model.scheduledEventsByGuild[guild]?.count
        await model.handleScheduledEventsChanged(guild: guild)
        #expect(model.scheduledEventsByGuild[guild]?.count == before)
    }
}
