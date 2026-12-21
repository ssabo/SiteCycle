import SwiftUI
import SwiftData

struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(PhoneConnectivityManager.self) private var connectivityManager
    @AppStorage("targetDurationHours") private var targetDurationHours: Int = 72
    @AppStorage(RecommendationStrategy.storageKey)
    private var recommendationStrategyRaw: String = RecommendationStrategy.bySite.rawValue
    @AppStorage(RecommendationStrategy.cooldownCountKey)
    private var bodyPartCooldownCount: Int = RecommendationStrategy.defaultCooldownCount
    @AppStorage(HomeStatMetric.storageKey)
    private var homeStatMetricRaw: String = HomeStatMetric.median.rawValue
    @AppStorage(StatsTimeWindow.homeStatStorageKey)
    private var homeStatWindowRaw: String = StatsTimeWindow.defaultHomeStatWindow.rawValue
    @State private var viewModel: HomeViewModel?
    @State private var siteChangeViewModel: SiteChangeViewModel?
    @State private var showingSiteSheet = false
    @State private var now = Date()
    @State private var quickLogLocation: Location?

    private let timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        Group {
            if let viewModel {
                if viewModel.hasActiveSite {
                    activeSiteContent(viewModel: viewModel)
                } else {
                    emptyStateContent
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("SiteCycle")
        .onAppear { setupViewModel() }
        .onReceive(timer) { now = $0 }
        .onChange(of: targetDurationHours) { _, newValue in
            viewModel?.targetDurationHours = Double(newValue)
        }
        .onChange(of: recommendationStrategyRaw) {
            siteChangeViewModel?.refresh()
        }
        .onChange(of: bodyPartCooldownCount) {
            siteChangeViewModel?.refresh()
        }
        .onChange(of: connectivityManager.lastWatchCommandDate) {
            refreshViewModels()
        }
        // On an iCloud store the default sites can be seeded, and superseded
        // active entries closed, after launch.
        .onReceive(NotificationCenter.default.publisher(for: .storeMaintenanceDidChangeData)) { _ in
            refreshViewModels()
        }
        .sheet(isPresented: $showingSiteSheet, onDismiss: {
            refreshViewModels()
        }, content: {
            SiteSelectionSheet()
        })
        .sheet(item: $quickLogLocation, onDismiss: {
            refreshViewModels()
        }, content: { location in
            SiteChangeConfirmationSheet(
                targetLocation: location,
                previousEntry: viewModel?.activeSiteEntry,
                onConfirm: { confirmation in
                    guard let siteChangeViewModel else { return false }
                    guard siteChangeViewModel.logSiteChange(
                        location: location,
                        note: confirmation.newNote,
                        previousNote: confirmation.previousNote,
                        previousProblems: confirmation.previousProblems,
                        previousEntry: confirmation.previousEntry,
                        changeTime: confirmation.changeTime
                    ) else { return false }
                    connectivityManager.pushCurrentState()
                    return true
                }
            )
        })
    }

    private func refreshViewModels() {
        viewModel?.refreshActiveSite()
        siteChangeViewModel?.refresh()
    }

    private func setupViewModel() {
        if viewModel == nil {
            viewModel = HomeViewModel(
                modelContext: modelContext,
                targetDurationHours: Double(targetDurationHours),
                quickStatWindow: homeStatWindow
            )
        } else {
            // The window is changed in Settings, which returns here via onAppear.
            viewModel?.quickStatWindow = homeStatWindow
            viewModel?.refreshActiveSite()
        }
        if siteChangeViewModel == nil {
            siteChangeViewModel = SiteChangeViewModel(modelContext: modelContext)
        } else {
            siteChangeViewModel?.refresh()
        }
    }

    // MARK: - Active Site Content

    private func activeSiteContent(viewModel: HomeViewModel) -> some View {
        let elapsed = viewModel.elapsedHours(at: now)
        let fraction = viewModel.progressFraction(at: now)
        let color = progressColor(for: fraction)

        return ScrollView {
            VStack(spacing: 24) {
                progressRing(elapsed: elapsed, fraction: fraction, color: color)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .topLeading) {
                        QuickStatBadge.rotation(hours: viewModel.quickRotationHours, window: homeStatWindow)
                            .padding(.leading, 16)
                    }
                    .overlay(alignment: .topTrailing) {
                        QuickStatBadge.duration(
                            hours: viewModel.quickStat?.value(for: homeStatMetric),
                            metric: homeStatMetric,
                            window: homeStatWindow
                        )
                        .padding(.trailing, 16)
                    }
                    .padding(.top, 24)

                locationInfo(viewModel: viewModel)

                if let scvm = siteChangeViewModel, !scvm.recommendations.recommended.isEmpty {
                    recommendedShortcuts(scvm: scvm)
                }

                allLocationsButton
                    .padding(.bottom, 24)
            }
        }
    }

    private func recommendedShortcuts(scvm: SiteChangeViewModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Recommended Next", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
                .padding(.horizontal)

            VStack(spacing: 8) {
                ForEach(scvm.recommendations.recommended) { location in
                    quickLogButton(for: location)
                }
            }
            .padding(.horizontal)
        }
    }

    private func quickLogButton(for location: Location) -> some View {
        Button {
            quickLogLocation = location
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    LocationLabelView(location: location)
                        .fontWeight(.medium)
                    Text(daysAgoText(for: location))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "plus.circle.fill")
                    .foregroundStyle(.green)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .tint(.primary)
    }

    private func daysAgoText(for location: Location) -> String {
        guard let lastUsed = location.safeEntries.map(\.startTime).max() else { return "Never used" }
        let days = Calendar.current.dateComponents([.day], from: lastUsed, to: .now).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "1 day ago"
        default: return "\(days) days ago"
        }
    }

    // MARK: - Progress Ring

    private func progressRing(elapsed: Double, fraction: Double, color: Color) -> some View {
        ZStack {
            Circle()
                .stroke(Color.gray.opacity(0.2), lineWidth: 16)

            Circle()
                .trim(from: 0, to: min(CGFloat(fraction), 1.0))
                .stroke(color, style: StrokeStyle(lineWidth: 16, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut, value: fraction)

            VStack(spacing: 4) {
                Text(String(format: "%.1f", elapsed))
                    .font(.system(.largeTitle, design: .rounded))
                    .fontWeight(.bold)
                Text("hours")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 200, height: 200)
    }

    private func locationInfo(viewModel: HomeViewModel) -> some View {
        VStack(spacing: 8) {
            if let loc = viewModel.currentLocation {
                LocationLabelView(location: loc, font: .title2)
                    .fontWeight(.semibold)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(loc.fullDisplayName)
                    .accessibilityIdentifier("home.activeSite.label")
            } else {
                Text("Unknown Location")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("home.activeSite.label")
            }

            if let startTime = viewModel.startTime {
                Text("Since \(startTime, format: .dateTime.month().day().hour().minute())")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text("Target: \(targetDurationHours) hours")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Empty State

    private var emptyStateContent: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "cross.circle")
                    .font(.system(size: 64))
                    .foregroundStyle(.secondary)
                    .padding(.top, 40)

                Text("No Active Site")
                    .font(.title2)
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("home.emptyState")

                Text("Log your first site change to start tracking your rotation.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)

                if let scvm = siteChangeViewModel, !scvm.recommendations.recommended.isEmpty {
                    recommendedShortcuts(scvm: scvm)
                        .padding(.top, 8)
                }

                allLocationsButton
                    .padding(.bottom, 24)
            }
        }
    }

    // MARK: - Shared Components

    private var allLocationsButton: some View {
        Button {
            showingSiteSheet = true
        } label: {
            Label("All Locations", systemImage: "list.bullet")
                .font(.subheadline)
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
        .tint(.secondary)
        .accessibilityIdentifier("home.allLocations")
    }

    // MARK: - Helpers

    private var homeStatMetric: HomeStatMetric {
        HomeStatMetric(rawValue: homeStatMetricRaw) ?? .median
    }

    private var homeStatWindow: StatsTimeWindow {
        StatsTimeWindow(rawValue: homeStatWindowRaw) ?? StatsTimeWindow.defaultHomeStatWindow
    }

    private func progressColor(for fraction: Double) -> Color {
        if fraction < 0.8 { return .green }
        if fraction <= 1.0 { return .yellow }
        return .red
    }
}

// MARK: - Quick Stat Badges

/// Small circular stat shown at the top corners of the active site ring:
/// site duration on the right, rotation time on the left.
private struct QuickStatBadge: View {
    let valueText: String
    let caption: String
    let accessibilityLabelText: String
    let accessibilityValueText: String
    let identifier: String

    static func duration(hours: Double?, metric: HomeStatMetric, window: StatsTimeWindow) -> QuickStatBadge {
        QuickStatBadge(
            valueText: hours.map { String(format: "%.0fh", $0) } ?? "–",
            caption: "\(metric.shortName) · \(window.shortName)",
            accessibilityLabelText: "\(metric.displayName) site duration, \(window.displayName)",
            accessibilityValueText: hours.map { String(format: "%.0f hours", $0) } ?? "Not enough data",
            identifier: "home.quickStat"
        )
    }

    static func rotation(hours: Double?, window: StatsTimeWindow) -> QuickStatBadge {
        let days = hours.map { $0 / 24 }
        return QuickStatBadge(
            valueText: days.map { String(format: "%.0fd", $0) } ?? "–",
            // The window is the same as the duration badge's, which shows it; repeating it here would not fit.
            caption: "Rotation",
            accessibilityLabelText: "Median rotation time, \(window.displayName)",
            accessibilityValueText: days.map { String(format: "%.0f days", $0) } ?? "Not enough data",
            identifier: "home.quickRotation"
        )
    }

    var body: some View {
        VStack(spacing: 1) {
            Text(valueText)
                .font(.system(.subheadline, design: .rounded))
                .fontWeight(.semibold)
            Text(caption)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(4)
        .frame(width: 56, height: 56)
        .background(Circle().fill(Color(.secondarySystemGroupedBackground)))
        .overlay(Circle().stroke(Color.gray.opacity(0.3), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabelText)
        .accessibilityValue(accessibilityValueText)
        .accessibilityIdentifier(identifier)
    }
}

#Preview {
    NavigationStack {
        HomeView()
    }
    .modelContainer(for: [Location.self, SiteChangeEntry.self, SiteProblem.self], inMemory: true)
}
