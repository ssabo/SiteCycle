import SwiftUI

struct ContentView: View {
    @Environment(PhoneConnectivityManager.self) private var connectivityManager
    let isCloudKitEnabled: Bool
    @State private var syncViewModel: CloudKitSyncViewModel

    init(isCloudKitEnabled: Bool) {
        self.isCloudKitEnabled = isCloudKitEnabled
        _syncViewModel = State(initialValue: CloudKitSyncViewModel(isCloudKitEnabled: isCloudKitEnabled))
    }

    var body: some View {
        @Bindable var connectivity = connectivityManager
        TabView {
            NavigationStack {
                HomeView()
                    .toolbar {
                        toolbarItems
                    }
            }
            .tabItem {
                Label("Home", systemImage: "house")
            }

            NavigationStack {
                HistoryView()
                    .toolbar {
                        toolbarItems
                    }
            }
            .tabItem {
                Label("History", systemImage: "clock")
            }

            NavigationStack {
                StatisticsView()
                    .toolbar {
                        toolbarItems
                    }
            }
            .tabItem {
                Label("Statistics", systemImage: "chart.bar")
            }
        }
        .alert("Couldn’t Save Watch Change", isPresented: $connectivity.watchSaveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The site change from your Apple Watch wasn’t saved. Log it again on your iPhone.")
        }
        .alert(
            syncViewModel.state.alertTitle,
            isPresented: $syncViewModel.showingStatusAlert,
            actions: {
                Button("OK", role: .cancel) {}
            },
            message: {
                Text(syncViewModel.statusAlertMessage ?? "")
            }
        )
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            syncIconView
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            NavigationLink(destination: SettingsView()) {
                Image(systemName: "gear")
            }
            .accessibilityIdentifier("home.settingsButton")
        }
    }

    private var syncIconView: some View {
        Button(action: { syncViewModel.handleTap() }, label: {
            Image(systemName: syncViewModel.state.iconName)
                .font(.subheadline)
                .foregroundStyle(syncViewModel.state.foregroundColor)
        })
        .accessibilityLabel(syncViewModel.state.accessibilityLabel)
    }
}

#Preview {
    ContentView(isCloudKitEnabled: false)
        .modelContainer(for: [Location.self, SiteChangeEntry.self, SiteProblem.self], inMemory: true)
}
