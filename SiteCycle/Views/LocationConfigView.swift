import SwiftUI
import SwiftData

private struct ZoneGroup: Identifiable {
    let zone: String
    let isCustom: Bool
    let locations: [Location]
    var id: String { zone }
}

struct LocationConfigView: View {
    @State private var saveFailed = false
    @Environment(\.modelContext) private var modelContext
    @Environment(PhoneConnectivityManager.self) private var connectivityManager
    @Query(sort: \Location.sortOrder) private var allLocations: [Location]
    @State private var showingAddSheet = false

    private var zoneGroups: [ZoneGroup] {
        var groups: [ZoneGroup] = []
        var seen = Set<String>()
        for location in allLocations {
            guard !seen.contains(location.zone) else { continue }
            seen.insert(location.zone)
            let locs = allLocations.filter { $0.zone == location.zone }
            groups.append(ZoneGroup(zone: location.zone, isCustom: location.isCustom, locations: locs))
        }
        return groups
    }

    private var enabledLocationCount: Int {
        allLocations.filter(\.isEnabled).count
    }

    var body: some View {
        List {
            ForEach(zoneGroups) { group in
                ZoneRow(
                    zone: group.zone,
                    isCustom: group.isCustom,
                    locations: group.locations,
                    enabledLocationCount: enabledLocationCount,
                    saveFailed: $saveFailed
                )
                .accessibilityIdentifier("locationConfig.row.\(group.zone)")
            }
            .onDelete(perform: deleteZones)
            .onMove(perform: moveZones)

            Button {
                showingAddSheet = true
            } label: {
                Label("Add Custom Zone", systemImage: "plus.circle")
            }
            .accessibilityIdentifier("locationConfig.addCustomZone")
        }
        .saveFailureAlert(isPresented: $saveFailed)
        .navigationTitle("Manage Locations")
        .toolbar {
            EditButton()
                .accessibilityIdentifier("locationConfig.editMode")
        }
        .sheet(isPresented: $showingAddSheet) {
            AddCustomZoneSheet { input in
                addCustomZone(bodyPart: input.bodyPart, subArea: input.subArea, hasLaterality: input.hasLaterality)
            }
        }
    }

    private func addCustomZone(bodyPart: String, subArea: String?, hasLaterality: Bool) -> Bool {
        guard modelContext.saveEdit({
            let maxSortOrder = allLocations.map(\.sortOrder).max() ?? -1

            if hasLaterality {
                let left = Location(
                    bodyPart: bodyPart,
                    subArea: subArea,
                    side: "left",
                    isEnabled: true,
                    isCustom: true,
                    sortOrder: maxSortOrder + 1
                )
                let right = Location(
                    bodyPart: bodyPart,
                    subArea: subArea,
                    side: "right",
                    isEnabled: true,
                    isCustom: true,
                    sortOrder: maxSortOrder + 2
                )
                modelContext.insert(left)
                modelContext.insert(right)
            } else {
                let location = Location(
                    bodyPart: bodyPart,
                    subArea: subArea,
                    side: nil,
                    isEnabled: true,
                    isCustom: true,
                    sortOrder: maxSortOrder + 1
                )
                modelContext.insert(location)
            }
        }) else {
            return false
        }
        connectivityManager.pushCurrentState()
        return true
    }

    private func deleteZones(at offsets: IndexSet) {
        guard modelContext.saveEdit({
            let groups = zoneGroups
            for index in offsets {
                let group = groups[index]
                guard group.isCustom else { continue }

                let hasHistory = group.locations.contains { !$0.safeEntries.isEmpty }
                for location in group.locations {
                    if hasHistory {
                        location.isEnabled = false
                    } else {
                        modelContext.delete(location)
                    }
                }
            }
        }) else {
            saveFailed = true
            return
        }
        connectivityManager.pushCurrentState()
    }

    private func moveZones(from source: IndexSet, to destination: Int) {
        guard modelContext.saveEdit({
            var groups = zoneGroups
            groups.move(fromOffsets: source, toOffset: destination)

            var sortOrder = 0
            for group in groups {
                for location in group.locations {
                    location.sortOrder = sortOrder
                    sortOrder += 1
                }
            }
        }) else {
            saveFailed = true
            return
        }
        connectivityManager.pushCurrentState()
    }
}

// MARK: - Zone Row

private struct ZoneRow: View {
    let zone: String
    let isCustom: Bool
    let locations: [Location]
    let enabledLocationCount: Int
    @Binding var saveFailed: Bool
    @Environment(\.modelContext) private var modelContext
    @Environment(PhoneConnectivityManager.self) private var connectivityManager

    private var isEnabled: Bool {
        locations.contains { $0.isEnabled }
    }

    private var isLastEnabled: Bool {
        let groupEnabledCount = locations.filter(\.isEnabled).count
        return isEnabled && enabledLocationCount <= groupEnabledCount
    }

    var body: some View {
        Toggle(isOn: Binding(
            get: { isEnabled },
            set: { newValue in
                if !newValue && isLastEnabled { return }
                if modelContext.saveEdit({
                    for location in locations {
                        location.isEnabled = newValue
                    }
                }) {
                    connectivityManager.pushCurrentState()
                } else {
                    saveFailed = true
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(locations.first?.displayName ?? zone)
                    .font(.body)
                if locations.count > 1 {
                    Text("Left & Right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isCustom {
                    Text("Custom")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .accessibilityIdentifier("locationConfig.toggle.\(zone)")
    }
}

// MARK: - Add Custom Zone Sheet

private struct CustomZoneInput {
    let bodyPart: String
    let subArea: String?
    let hasLaterality: Bool
}

private struct AddCustomZoneSheet: View {
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss
    @State private var bodyPart = ""
    @State private var qualifier = ""
    @State private var hasLaterality = true
    let onSave: (CustomZoneInput) -> Bool

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Body Part", text: $bodyPart)
                        .accessibilityIdentifier("addCustomZone.bodyPart")
                    TextField("Qualifier (optional)", text: $qualifier)
                        .accessibilityIdentifier("addCustomZone.qualifier")
                    Toggle("Has Left & Right Sides", isOn: $hasLaterality)
                        .accessibilityIdentifier("addCustomZone.hasLateralityToggle")
                } footer: {
                    if hasLaterality {
                        Text("Two locations will be created: Left and Right.")
                    } else {
                        Text("One location will be created.")
                    }
                }
            }
            .saveFailureAlert(isPresented: $saveFailed)
            .navigationTitle("Add Custom Zone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("addCustomZone.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmedQualifier = qualifier.trimmingCharacters(in: .whitespaces)
                        let input = CustomZoneInput(
                            bodyPart: bodyPart.trimmingCharacters(in: .whitespaces),
                            subArea: trimmedQualifier.isEmpty ? nil : trimmedQualifier,
                            hasLaterality: hasLaterality
                        )
                        guard onSave(input) else {
                            saveFailed = true
                            return
                        }
                        dismiss()
                    }
                    .disabled(bodyPart.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityIdentifier("addCustomZone.save")
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        LocationConfigView()
    }
    .modelContainer(for: [Location.self, SiteChangeEntry.self, SiteProblem.self], inMemory: true)
}
