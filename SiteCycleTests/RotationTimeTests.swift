import Testing
import Foundation
import SwiftData
@testable import SiteCycle

@MainActor
struct RotationTimeTests {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([Location.self, SiteChangeEntry.self, SiteProblem.self])
        let config = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: true,
            cloudKitDatabase: .none
        )
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// 2026-01-01 00:00 UTC.
    private let reference = Date(timeIntervalSince1970: 1_767_225_600)

    private func daysBefore(_ days: Double) -> Date {
        reference.addingTimeInterval(-days * 86400)
    }

    private func approx(_ value: Double?, _ expected: Double) -> Bool {
        guard let value else { return false }
        return abs(value - expected) < 0.001
    }

    /// Inserts one entry per start, each ending 2 days later; the last is
    /// left active when `lastIsActive`.
    private func insertSelections(
        _ context: ModelContext,
        location: Location,
        daysBefore starts: [Double],
        lastIsActive: Bool = false
    ) {
        for (index, days) in starts.enumerated() {
            let start = daysBefore(days)
            let isActive = lastIsActive && index == starts.count - 1
            context.insert(SiteChangeEntry(
                startTime: start,
                endTime: isActive ? nil : start.addingTimeInterval(48 * 3600),
                location: location
            ))
        }
    }

    // MARK: - gapHours

    @Test func gapsAreBetweenConsecutiveSelectionsOfTheSameLocation() {
        let gaps = RotationTime.gapHours(
            selectionsByLocation: [
                // Out of order on purpose: gaps must follow time, not array order.
                [daysBefore(6), daysBefore(30), daysBefore(20)],
                [daysBefore(26)],
                [daysBefore(10), daysBefore(12)]
            ],
            since: nil
        )
        #expect(gaps == [240, 336, 48])
    }

    @Test func windowKeepsGapsWhoseLaterSelectionIsInside() {
        let gaps = RotationTime.gapHours(
            selectionsByLocation: [[daysBefore(60), daysBefore(20), daysBefore(5), daysBefore(100)]],
            since: daysBefore(31)
        )
        // 100→60 is dropped; 60→20 counts although its start is before the window.
        #expect(gaps == [960, 360])
    }

    @Test func noReusedLocationHasNoMedian() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let first = Location(bodyPart: "Abdomen", subArea: "Front", side: "left")
        let second = Location(bodyPart: "Abdomen", subArea: "Front", side: "right")
        context.insert(first)
        context.insert(second)
        insertSelections(context, location: first, daysBefore: [4])
        insertSelections(context, location: second, daysBefore: [2], lastIsActive: true)
        try context.save()

        #expect(RotationTime.medianHours(of: [first, second], since: nil) == nil)
    }

    // MARK: - Statistics and Home

    @Test func statisticsMedianCountsActiveSelectionAndSkipsDisabledLocations() throws {
        let container = try makeContainer()
        let context = ModelContext(container)

        let first = Location(bodyPart: "Abdomen", subArea: "Front", side: "left")
        let second = Location(bodyPart: "Abdomen", subArea: "Front", side: "right")
        let disabled = Location(bodyPart: "Thigh", subArea: "Front", side: "left")
        disabled.isEnabled = false
        for location in [first, second, disabled] { context.insert(location) }

        insertSelections(context, location: first, daysBefore: [30, 20, 6])        // 240h, 336h
        insertSelections(context, location: second, daysBefore: [26, 10], lastIsActive: true) // 384h
        insertSelections(context, location: disabled, daysBefore: [30, 29])        // 24h, ignored
        try context.save()

        let viewModel = StatisticsViewModel(modelContext: context)
        viewModel.refresh(now: reference)
        #expect(approx(viewModel.overallMedianRotationHours, 336))
    }

    @Test func homeRotationUsesQuickStatWindow() throws {
        let container = try makeContainer()
        let context = ModelContext(container)
        let location = Location(bodyPart: "Abdomen", subArea: "Front", side: "left")
        context.insert(location)
        insertSelections(context, location: location, daysBefore: [100, 60, 20, 5], lastIsActive: true)
        try context.save()

        let viewModel = HomeViewModel(modelContext: context, quickStatWindow: .oneMonth)
        viewModel.refreshQuickStat(now: reference)
        #expect(approx(viewModel.quickRotationHours, 660))   // median of 960h, 360h

        viewModel.quickStatWindow = .allTime
        viewModel.refreshQuickStat(now: reference)
        #expect(approx(viewModel.quickRotationHours, 960))   // median of 960h, 960h, 360h
    }
}
