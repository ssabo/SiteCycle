import SwiftUI
import SwiftData
import Charts

struct StatisticsView: View {
    @Environment(\.modelContext) private var modelContext
    @AppStorage("absorptionAlertThreshold") private var absorptionThreshold: Int = 20
    @AppStorage(StatsTimeWindow.statisticsStorageKey)
    private var timeWindowRaw: String = StatsTimeWindow.allTime.rawValue
    @State private var viewModel: StatisticsViewModel?

    var body: some View {
        Group {
            if let viewModel {
                if viewModel.locationStats.isEmpty {
                    emptyState
                } else {
                    statisticsContent(viewModel)
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Statistics")
        .onAppear {
            if let viewModel {
                viewModel.refresh()
            } else {
                let vm = StatisticsViewModel(
                    modelContext: modelContext,
                    absorptionThreshold: absorptionThreshold,
                    timeWindow: timeWindow
                )
                vm.refresh()
                viewModel = vm
            }
        }
        .onChange(of: timeWindowRaw) {
            viewModel?.timeWindow = timeWindow
            viewModel?.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: .storeMaintenanceDidChangeData)) { _ in
            viewModel?.refresh()
        }
    }

    private var timeWindow: StatsTimeWindow {
        StatsTimeWindow(rawValue: timeWindowRaw) ?? .allTime
    }

    private var timeWindowPicker: some View {
        Picker("Time Window", selection: $timeWindowRaw) {
            ForEach(StatsTimeWindow.allCases) { window in
                Text(window.shortName).tag(window.rawValue)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("statistics.timeWindowPicker")
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "No Statistics Yet",
            systemImage: "chart.bar",
            description: Text("Log site changes to see usage statistics and insights.")
        )
    }

    private func statisticsContent(_ vm: StatisticsViewModel) -> some View {
        List {
            Section {
                timeWindowPicker
            } footer: {
                Text("Durations exclude the active site.")
            }
            overallSection(vm)
            if vm.durationTrend.contains(where: { $0.averageDuration != nil }) {
                DurationTrendSection(points: vm.durationTrend)
            }
            if vm.problemSummary.siteCount > 0 {
                problemsSection(vm.problemSummary)
            }
            perLocationSection(vm.locationStats)
            siteRestSection(vm.locationStats)
            if !vm.usageDistribution.isEmpty {
                usageChartSection(vm.usageDistribution)
            }
        }
    }
}

// MARK: - Usage Distribution Chart

private extension StatisticsView {
    func usageChartSection(_ distribution: [UsageDistributionItem]) -> some View {
        Section("Usage Distribution") {
            Chart(distribution, id: \.locationName) { item in
                BarMark(
                    x: .value("Uses", item.count),
                    y: .value("Location", item.locationName)
                )
                .foregroundStyle(.tint)
            }
            .frame(height: max(CGFloat(distribution.count) * 32, 120))
        }
    }
}

// MARK: - Overall Section

private extension StatisticsView {
    func overallSection(_ vm: StatisticsViewModel) -> some View {
        Section {
            overallRow("Median Site Duration", value: vm.overallMedianDuration.map { formatHours($0) })
            overallRow(
                "\(StatisticsViewModel.percentileDisplayName) Site Duration",
                value: vm.overallPercentileDuration.map { formatHours($0) }
            )
            overallRow("Median Rotation Time", value: vm.overallMedianRotationHours.map { formatDays($0) })
                .accessibilityIdentifier("statistics.overall.medianRotation")
            overallRow("Locations Tracked", value: "\(vm.locationStats.count)")
            overallRow(
                timeWindow == .allTime ? "Total Site Changes" : "Site Changes",
                value: "\(vm.locationStats.reduce(0) { $0 + $1.totalUses })"
            )
            let totalAnomalies = vm.locationStats.reduce(0) { $0 + $1.anomalyCount }
            if totalAnomalies > 0 {
                overallRow("Anomalies excluded", value: "\(totalAnomalies)")
            }
        } header: {
            Text("Overall")
        } footer: {
            Text(
                "Site duration is how long a site was worn before it was changed. "
                + "1 in 4 sites ended before the 25th percentile, so a low value means sites are failing early. "
                + "Rotation time is how long it takes to return to the same location."
            )
        }
    }

    /// A label and a secondary value; nil shows "–".
    func overallRow(_ label: String, value: String?) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value ?? "–")
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Problems Section

private extension StatisticsView {
    func problemsSection(_ summary: ProblemSummary) -> some View {
        Section {
            HStack {
                Text("Any Problem")
                Spacer()
                Text(problemCountText(summary.problemSiteCount, of: summary.siteCount, rate: summary.anyProblemRate))
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("statistics.problems.any")

            if summary.items.isEmpty {
                Text("No problems recorded.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(summary.items) { item in
                    HStack(spacing: 8) {
                        Text(item.problem.displayEmoji)
                        Text(item.problem.name)
                        Spacer()
                        Text(problemCountText(item.count, of: summary.siteCount, rate: item.rate))
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        } header: {
            Text("Problems")
        } footer: {
            Text("Share of finished sites with a problem recorded (the active site counts only once it has one). "
                + "Set a problem when logging a site change or from History.")
        }
    }

    /// `rate` comes from the view model so the percentage math lives in one place.
    /// e.g. "Problems: 3 of 9 · 33%  💧2 🤕1" — a rate rather than a raw count,
    /// since locations are used different numbers of times.
    func locationProblemsLine(_ summary: ProblemSummary) -> some View {
        let rate = problemCountText(summary.problemSiteCount, of: summary.siteCount, rate: summary.anyProblemRate)
        let breakdown = summary.items
            .map { "\($0.problem.displayEmoji)\($0.count)" }
            .joined(separator: " ")
        return Label("Problems: \(rate)  \(breakdown)", systemImage: "bandage")
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityLabel(
                "Problems: \(rate). "
                    + summary.items.map { "\($0.problem.name) \($0.count)" }.joined(separator: ", ")
            )
    }

    func problemCountText(_ count: Int, of total: Int, rate: Double?) -> String {
        guard let rate else { return "\(count)" }
        return "\(count) of \(total) · \(Int((rate * 100).rounded()))%"
    }
}

// MARK: - Per-Location Stats

private extension StatisticsView {
    func perLocationSection(_ stats: [LocationStats]) -> some View {
        Section("Per-Location Statistics") {
            ForEach(stats, id: \.location.id) { stat in
                locationStatsRow(stat)
            }
        }
    }

    func locationStatsRow(_ stat: LocationStats) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                LocationLabelView(location: stat.location, font: .headline)
                Spacer()
                let subtitle = stat.anomalyCount > 0
                    ? "\(stat.totalUses) uses · \(stat.anomalyCount) skipped"
                    : "\(stat.totalUses) uses"
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let flag = stat.absorptionFlag {
                Label(flag, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            if stat.totalUses > 0 {
                locationMetricsGrid(stat)
            }

            if stat.problems.problemSiteCount > 0 {
                locationProblemsLine(stat.problems)
            }
        }
        .padding(.vertical, 4)
    }

    func locationMetricsGrid(_ stat: LocationStats) -> some View {
        let metrics = buildMetrics(stat)
        return LazyVGrid(
            columns: [
                GridItem(.flexible()),
                GridItem(.flexible())
            ],
            alignment: .leading,
            spacing: 4
        ) {
            ForEach(metrics, id: \.label) { metric in
                HStack(spacing: 4) {
                    Text(metric.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(metric.value)
                        .font(.caption)
                        .foregroundStyle(metric.isMuted ? .secondary : .primary)
                }
            }
        }
    }
}

// MARK: - Site Rest Time Chart

private extension StatisticsView {
    func siteRestSection(_ stats: [LocationStats]) -> some View {
        let items = stats
            .compactMap { stat -> SiteRestItem? in
                guard let days = stat.daysSinceLastUse else { return nil }
                return SiteRestItem(
                    locationName: stat.location.fullDisplayName,
                    days: days
                )
            }
            .sorted { $0.days > $1.days }

        return Section("Site Rest Time") {
            if items.isEmpty {
                Text("No location data available.")
                    .foregroundStyle(.secondary)
                    .font(.subheadline)
            } else {
                Chart(items, id: \.locationName) { item in
                    BarMark(
                        x: .value("Days", item.days),
                        y: .value("Location", item.locationName)
                    )
                    .foregroundStyle(restColor(days: item.days))
                }
                .frame(height: max(CGFloat(items.count) * 32, 120))
            }
        }
    }

    func restColor(days: Int) -> Color {
        if days >= 14 { return .green }
        if days >= 7 { return .orange }
        return .red
    }
}

// MARK: - Helpers

private extension StatisticsView {
    struct MetricItem: Hashable {
        let label: String
        let value: String
        var isMuted: Bool = false
    }

    struct SiteRestItem {
        let locationName: String
        let days: Int
    }

    func buildMetrics(_ stat: LocationStats) -> [MetricItem] {
        var items: [MetricItem] = []
        if let median = stat.medianDuration {
            items.append(MetricItem(label: "Median:", value: formatHours(median)))
        }
        if let percentile = stat.percentileDuration {
            items.append(MetricItem(
                label: "\(StatisticsViewModel.percentileShortName):",
                value: formatHours(percentile)
            ))
        }
        if let lastUsed = stat.lastUsed {
            items.append(MetricItem(
                label: "Last used:",
                value: lastUsed.formatted(date: .abbreviated, time: .omitted)
            ))
        }
        if let days = stat.daysSinceLastUse {
            items.append(MetricItem(label: "Days since:", value: "\(days)"))
        }
        if stat.anomalyCount > 0 {
            items.append(MetricItem(
                label: "Skipped:",
                value: "\(stat.anomalyCount)",
                isMuted: true
            ))
        }
        return items
    }

    func formatHours(_ hours: Double) -> String {
        String(format: "%.1fh", hours)
    }

    func formatDays(_ hours: Double) -> String {
        String(format: "%.1f days", hours / 24)
    }
}

#Preview {
    NavigationStack {
        StatisticsView()
    }
    .modelContainer(for: [Location.self, SiteChangeEntry.self, SiteProblem.self], inMemory: true)
}
