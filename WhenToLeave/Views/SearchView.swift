import SwiftUI
import MapKit

struct SearchView: View {
    @EnvironmentObject private var store: PlaceStore
    @StateObject private var search = PlaceSearch()
    @State private var selected: Place?
    @State private var resolving = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                list
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(item: $selected) { place in
                PlanView(place: place)
            }
            .overlay {
                if resolving {
                    ProgressView()
                        .controlSize(.large)
                        .padding(28)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Where to?")
                .font(.system(size: 38, weight: .heavy))
                .foregroundStyle(.white)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search a place or address", text: $search.query)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .font(.system(size: 17))
                if !search.query.isEmpty {
                    Button {
                        search.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
            .environment(\.colorScheme, .light)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.ignoresSafeArea(edges: .top))
    }

    private var list: some View {
        List {
            if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Section {
                    if let home = store.home {
                        placeRow(icon: "house.fill", title: "Home", subtitle: home.name) { selected = home }
                    } else {
                        HStack(spacing: 14) {
                            Image(systemName: "house")
                                .font(.system(size: 20))
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Set your home").font(.headline)
                                Text("Search your address, open it, then tap ••• › Set as Home.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
                if !store.recents.isEmpty {
                    Section("Recent") {
                        ForEach(store.recents) { p in
                            placeRow(icon: "clock", title: p.name, subtitle: p.subtitle) { selected = p }
                        }
                        .onDelete { store.removeRecents(at: $0) }
                    }
                }
            } else {
                ForEach(search.results, id: \.self) { c in
                    placeRow(icon: "mappin.circle.fill", title: c.title, subtitle: c.subtitle) { open(c) }
                }
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
    }

    private func placeRow(icon: String, title: String, subtitle: String,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 20))
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @MainActor
    private func open(_ completion: MKLocalSearchCompletion) {
        focused = false
        resolving = true
        Task { @MainActor in
            let place = await search.resolve(completion)
            resolving = false
            if let place {
                store.addRecent(place)
                selected = place
            }
        }
    }
}
