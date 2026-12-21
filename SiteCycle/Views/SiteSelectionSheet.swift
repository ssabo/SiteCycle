import SwiftUI
import SwiftData

struct SiteSelectionSheet: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(PhoneConnectivityManager.self) private var connectivityManager
    @State private var viewModel: SiteChangeViewModel?
    @State private var selectedLocation: Location?

    var body: some View {
        NavigationStack {
            Group {
                if let viewModel {
                    locationList(viewModel: viewModel)
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Log Site Change")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("siteSelection.cancel")
                }
            }
            .onAppear {
                if viewModel == nil {
                    viewModel = SiteChangeViewModel(modelContext: modelContext)
                }
            }
            .sheet(item: $selectedLocation) { location in
                SiteChangeConfirmationSheet(
                    targetLocation: location,
                    previousEntry: viewModel?.activeSiteEntry,
                    onConfirm: { confirmation in
                        guard let viewModel else { return false }
                        guard viewModel.logSiteChange(
                            location: location,
                            note: confirmation.newNote,
                            previousNote: confirmation.previousNote,
                            previousProblems: confirmation.previousProblems,
                            previousEntry: confirmation.previousEntry,
                            changeTime: confirmation.changeTime
                        ) else { return false }
                        connectivityManager.pushCurrentState()
                        dismiss()
                        return true
                    }
                )
            }
        }
    }

    private func locationList(viewModel: SiteChangeViewModel) -> some View {
        List {
            if !viewModel.recommendations.recommended.isEmpty {
                Section {
                    ForEach(viewModel.recommendations.recommended) { location in
                        locationRow(location: location, viewModel: viewModel, category: .recommended)
                    }
                } header: {
                    Label("Recommended", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.subheadline.weight(.semibold))
                }
            }

            Section("All Locations") {
                ForEach(viewModel.recommendations.allSorted) { location in
                    locationRow(
                        location: location,
                        viewModel: viewModel,
                        category: viewModel.category(for: location)
                    )
                }
            }
        }
    }

    private func locationRow(
        location: Location,
        viewModel: SiteChangeViewModel,
        category: LocationCategory
    ) -> some View {
        Button {
            selectedLocation = location
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    LocationLabelView(location: location)
                        .foregroundStyle(.primary)

                    if let lastUsed = viewModel.lastUsedDate(for: location) {
                        HStack {
                            Text(daysAgoText(from: lastUsed))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(lastUsed, format: .dateTime.month().day())
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        Text("Never used")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                categoryBadge(category)
            }
        }
        .accessibilityIdentifier("siteSelection.row.\(location.fullDisplayName)")
    }

    @ViewBuilder
    private func categoryBadge(_ category: LocationCategory) -> some View {
        switch category {
        case .avoid:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.caption)
        case .recommended:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .font(.caption)
        case .neutral:
            EmptyView()
        }
    }

    private func daysAgoText(from date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: date, to: .now).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "1 day ago"
        default: return "\(days) days ago"
        }
    }
}

#Preview {
    SiteSelectionSheet()
        .modelContainer(for: [Location.self, SiteChangeEntry.self, SiteProblem.self], inMemory: true)
}
