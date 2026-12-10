import SwiftUI

struct MediaView: View {
    @Environment(JellyfinStore.self) private var store
    @Environment(\.openURL) private var openURL
    @Environment(AppleTVStore.self) private var appleTV
    @State private var searchText = ""
    @State private var category = Category.movies
    @State private var isShowingRemote = false

    enum Category: String, CaseIterable {
        case movies = "Films"
        case series = "Séries"
    }

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 12)]

    private var gridItems: [JellyfinItem] {
        let items = category == .movies ? store.movies : store.series
        guard !searchText.isEmpty else { return items }
        return items.filter { $0.name.localizedStandardContains(searchText) }
    }

    var body: some View {
        NavigationStack {
            Group {
                if !store.isConfigured {
                    ContentUnavailableView(
                        "Jellyfin non configuré",
                        systemImage: "film.stack",
                        description: Text("Renseigne l'URL et la clé d'API Jellyfin dans Réglages > Connexions.")
                    )
                } else if store.movies.isEmpty, store.series.isEmpty, store.isLoading {
                    ProgressView("Chargement de la médiathèque…")
                } else {
                    content
                }
            }
            .navigationTitle("Médiathèque")
            .navigationDestination(for: JellyfinItem.self) { MediaDetailView(item: $0) }
            .sheet(isPresented: $isShowingRemote) {
                RemoteControlView()
                    .presentationDetents([.medium, .large])
            }
            .toolbar {
                if appleTV.isConfigured {
                    ToolbarItem {
                        Button("Télécommande", systemImage: "appletvremote.gen4.fill") { isShowingRemote = true }
                    }
                }
                ToolbarItem {
                    Button("Ouvrir Infuse", systemImage: "play.rectangle.fill") {
                        if let url = URL(string: "infuse://") { openURL(url) }
                    }
                }
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let error = store.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if searchText.isEmpty {
                    if !store.resume.isEmpty {
                        PosterRow(title: "Reprendre", items: store.resume)
                    }
                }

                Picker("Catégorie", selection: $category) {
                    ForEach(Category.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)

                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(gridItems) { item in
                        NavigationLink(value: item) {
                            PosterCell(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding()
        }
        .searchable(text: $searchText, prompt: "Rechercher un titre")
        .refreshable { await store.refresh() }
    }
}

/// Horizontal row of posters, used by the media tab and the dashboard.
struct PosterRow: View {
    let title: LocalizedStringKey
    let items: [JellyfinItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.bold())
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink(value: item) {
                            PosterCell(item: item)
                                .frame(width: 120)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

struct PosterCell: View {
    @Environment(JellyfinStore.self) private var store
    let item: JellyfinItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PosterImage(url: store.posterURL(for: item))
                .overlay(alignment: .bottom) {
                    if let progress = item.progress {
                        ProgressView(value: progress)
                            .tint(.white)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if item.userData?.played == true {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, .green)
                            .padding(6)
                    }
                }
            Text(item.displayTitle)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            if let subtitle = item.subtitle {
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct PosterImage: View {
    let url: URL?

    var body: some View {
        Color.secondary.opacity(0.2)
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Image(systemName: "film")
                        .font(.title)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(.rect(cornerRadius: 10))
    }
}

struct MediaDetailView: View {
    @Environment(JellyfinStore.self) private var store
    let item: JellyfinItem
    @State private var episodes: [JellyfinItem] = []
    @State private var itemToPlay: JellyfinItem?
    @State private var selectedSeason: Int?

    private var seasons: [(number: Int, episodes: [JellyfinItem])] {
        Dictionary(grouping: episodes) { $0.parentIndexNumber ?? 0 }
            .map { (number: $0.key, episodes: $0.value) }
            // Regular seasons in order, specials (season 0) last.
            .sorted { ($0.number == 0 ? Int.max : $0.number) < ($1.number == 0 ? Int.max : $1.number) }
    }

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 16) {
                    PosterImage(url: store.posterURL(for: item))
                        .frame(width: 120)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.displayTitle)
                            .font(.title2.bold())
                        if let subtitle = item.subtitle {
                            Text(subtitle)
                                .foregroundStyle(.secondary)
                        }
                        metadata
                        if item.isPlayable {
                            playButton(for: item)
                                .buttonStyle(.borderedProminent)
                                .padding(.top, 4)
                        } else if let episode = nextEpisode {
                            Button("Continuer", systemImage: "play.fill") {
                                itemToPlay = episode
                            }
                            .buttonStyle(.borderedProminent)
                            .padding(.top, 4)
                            Text(Self.episodeLabel(episode))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let overview = item.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.callout)
                }
            }

            if !seasons.isEmpty {
                Section("Épisodes") {
                    if seasons.count > 1 {
                        Picker("Saison", selection: $selectedSeason) {
                            ForEach(seasons, id: \.number) { season in
                                Text(Self.seasonName(season.number)).tag(Optional(season.number))
                            }
                        }
                        .pickerStyle(.menu)
                    }
                    ForEach(seasons.first { $0.number == selectedSeason }?.episodes ?? []) { episode in
                        EpisodeRow(episode: episode) { itemToPlay = episode }
                    }
                }
            }
        }
        .navigationTitle(item.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .playbackChooser(item: $itemToPlay)
        .task {
            guard item.isFolder else { return }
            episodes = await store.episodes(for: item)
            selectedSeason = defaultSeason
        }
    }

    /// Episode to resume: the one in progress, else the first unwatched one.
    private var nextEpisode: JellyfinItem? {
        let ordered = seasons.flatMap(\.episodes)
        return ordered.first { $0.progress != nil } ?? ordered.first { $0.userData?.played != true }
    }

    private static func episodeLabel(_ episode: JellyfinItem) -> String {
        episode.subtitle ?? episode.name
    }

    /// Season to show first: the one with an episode in progress, else the first with an
    /// unwatched episode, else the first season.
    private var defaultSeason: Int? {
        let ordered = seasons.flatMap(\.episodes)
        let next = ordered.first { $0.progress != nil } ?? ordered.first { $0.userData?.played != true }
        return next?.parentIndexNumber ?? seasons.first?.number
    }

    private static func seasonName(_ number: Int) -> String {
        number == 0 ? "Spéciaux" : "Saison \(number)"
    }

    private var metadata: some View {
        HStack(spacing: 8) {
            if let rating = item.communityRating {
                Label(rating.formatted(.number.precision(.fractionLength(1))), systemImage: "star.fill")
                    .foregroundStyle(.yellow)
            }
            if let duration = item.duration {
                Text(duration.formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
            }
            if let officialRating = item.officialRating {
                Text(officialRating)
                    .padding(.horizontal, 4)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(.secondary))
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func playButton(for item: JellyfinItem) -> some View {
        Button("Lire dans Infuse", systemImage: "play.fill") {
            itemToPlay = item
        }
    }
}

private struct EpisodeRow: View {
    @Environment(JellyfinStore.self) private var store
    let episode: JellyfinItem
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            HStack(spacing: 12) {
                AsyncImage(url: store.thumbnailURL(for: episode)) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.2)
                }
                .frame(width: 96, height: 54)
                .clipShape(.rect(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(episode.indexNumber.map { "\($0). " } ?? "")\(episode.name)")
                        .lineLimit(2)
                    if let duration = episode.duration {
                        Text(duration.formatted(.units(allowed: [.hours, .minutes], width: .narrow)))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let progress = episode.progress {
                        ProgressView(value: progress)
                    }
                }
                Spacer()
                Image(systemName: episode.userData?.played == true ? "checkmark.circle.fill" : "play.circle")
                    .foregroundStyle(episode.userData?.played == true ? .green : .accentColor)
            }
        }
        .tint(.primary)
    }
}
