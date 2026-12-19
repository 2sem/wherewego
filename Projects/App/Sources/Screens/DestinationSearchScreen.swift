import SwiftUI

struct DestinationSearchScreen: View {
    @State private var model = DestinationSearchModel(
        service: MapKitDestinationSearch(), autocomplete: MapKitDestinationSearch()
    )
    @FocusState private var isQueryFocused: Bool
    @Environment(\.dismiss) private var dismiss

    let onSelect: (MapDestination) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                searchField
                results
            }
            .navigationTitle("Search destinations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        model.cancel()
                        dismiss()
                    }
                }
            }
            .defaultFocus($isQueryFocused, true)
        }
        .onDisappear { model.cancel() }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            TextField("City, neighborhood, or landmark", text: $model.query)
                .textFieldStyle(.roundedBorder)
                .focused($isQueryFocused)
                .submitLabel(.search)
                .onSubmit(submit)
                .frame(minHeight: 44)

            Button(action: submit) {
                Image(systemName: "magnifyingglass")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Search")
            .disabled(!model.canSearch)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var results: some View {
        switch model.state {
        case .suggestions(let suggestions):
            List(suggestions) { suggestion in
                destinationRow(title: suggestion.title, subtitle: suggestion.subtitle) {
                    model.resolve(suggestion, onSelect: select)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.never)
        case .results(let destinations):
            List {
                resultRows(destinations)
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
        case .suggestionChoices(let destinations):
            List {
                Section("Choose a destination") {
                    resultRows(destinations)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
        case .loading, .resolving:
            ProgressView("Searching for destinations…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            ScrollView {
                searchMessage
            }
        }
    }

    private func resultRows(_ destinations: [MapDestination]) -> some View {
        ForEach(destinations) { destination in
            destinationRow(title: destination.title, subtitle: destination.subtitle) {
                model.chooseResult(id: destination.id, onSelect: select)
            }
        }
    }

    private func destinationRow(title: String, subtitle: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows nearby places on the map")
    }

    @ViewBuilder
    private var searchMessage: some View {
        switch model.state {
        case .idle:
            ContentUnavailableView {
                Label("Search destinations", systemImage: "magnifyingglass")
            } description: {
                Text("Try a city, neighborhood, or landmark in Korea.")
            }
        case .empty:
            ContentUnavailableView {
                Label("No destinations found", systemImage: "mappin.slash")
            } description: {
                Text("Check the spelling or try a different name.")
            } actions: {
                Button("Edit search") { isQueryFocused = true }
            }
        case .failed:
            ContentUnavailableView {
                Label("Couldn't search destinations", systemImage: "wifi.exclamationmark")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try Again", action: submit)
            }
        case .suggestionFailed:
            ContentUnavailableView {
                Label("Couldn't confirm this destination", systemImage: "mappin.slash")
            } description: {
                Text("Edit your query or search for the full name.")
            } actions: {
                Button("Edit search") { isQueryFocused = true }
                Button("Search", action: submit)
            }
        default:
            EmptyView()
        }
    }

    private func submit() {
        guard model.canSearch else { return }
        isQueryFocused = false
        model.submit()
    }

    private func select(_ destination: MapDestination) {
        isQueryFocused = false
        onSelect(destination)
        dismiss()
    }
}
