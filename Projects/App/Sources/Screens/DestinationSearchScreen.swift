import SwiftUI

struct DestinationSearchScreen: View {
    @State private var model = DestinationSearchModel(service: MapKitDestinationSearch())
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
                    Button("Cancel") { dismiss() }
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
        case .results(let destinations):
            List(destinations) { destination in
                Button {
                    isQueryFocused = false
                    onSelect(destination)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(destination.title)
                        if let subtitle = destination.subtitle {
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
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
        case .loading:
            ProgressView("Searching for destinations…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            ScrollView {
                searchMessage
            }
        }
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
        default:
            EmptyView()
        }
    }

    private func submit() {
        guard model.canSearch else { return }
        isQueryFocused = false
        model.submit()
    }
}
