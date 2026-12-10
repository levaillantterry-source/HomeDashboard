import SwiftUI

/// Asks where to play an item (this device or the Apple TV) and, for a started item,
/// whether to resume or start over, then launches it in Infuse.
/// When there is only one possible choice, plays it without asking.
struct PlaybackChooser: ViewModifier {
    @Environment(JellyfinStore.self) private var jellyfin
    @Environment(AppleTVStore.self) private var appleTV
    @Environment(\.openURL) private var openURL
    @Binding var item: JellyfinItem?
    @State private var choiceItem: JellyfinItem?
    @State private var isShowingRemote = false
    @AppStorage(SettingsKey.appleTVShowRemoteAfterPlay) private var showRemoteAfterPlay = true

    private enum Destination {
        case here, appleTV
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: item) {
                guard let item else { return }
                if appleTV.isConfigured || item.resumePosition != nil {
                    choiceItem = item
                } else {
                    play(item, on: .here, resume: false)
                }
                self.item = nil
            }
            .confirmationDialog(
                choiceItem.map { "Lire « \($0.episodeCode.map { "\($0) " } ?? "")\($0.name) »" } ?? "",
                isPresented: Binding(get: { choiceItem != nil }, set: { if !$0 { choiceItem = nil } }),
                titleVisibility: .visible,
                presenting: choiceItem
            ) { item in
                if let position = item.resumePosition {
                    let time = position.formatted(.time(pattern: position >= .seconds(3600) ? .hourMinuteSecond : .minuteSecond))
                    buttons(for: item, resume: true, start: "Reprendre à \(time)")
                    buttons(for: item, resume: false, start: "Depuis le début")
                } else {
                    buttons(for: item, resume: false, start: nil)
                }
            }
            .overlay {
                if appleTV.isSending {
                    ProgressView("Lancement sur l'Apple TV…")
                        .padding()
                        .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
            }
            .sheet(isPresented: $isShowingRemote) {
                RemoteControlView()
                    .presentationDetents([.medium, .large])
            }
            .alert(
                "Apple TV",
                isPresented: Binding(get: { appleTV.errorMessage != nil }, set: { if !$0 { appleTV.errorMessage = nil } }),
                presenting: appleTV.errorMessage
            ) { _ in
                Button("OK") {}
            } message: { message in
                Text(message)
            }
    }

    /// One button per destination. `start` ("Reprendre à 42:10", "Depuis le début") is set
    /// only when the item can be resumed.
    @ViewBuilder
    private func buttons(for item: JellyfinItem, resume: Bool, start: String?) -> some View {
        if appleTV.isConfigured {
            Button(start.map { "\($0) sur cet appareil" } ?? "Sur cet appareil", systemImage: "iphone") {
                play(item, on: .here, resume: resume)
            }
            Button(start.map { "\($0) sur l'Apple TV" } ?? "Sur l'Apple TV", systemImage: "appletv") {
                play(item, on: .appleTV, resume: resume)
            }
        } else if let start {
            Button(start, systemImage: resume ? "play.fill" : "arrow.counterclockwise") {
                play(item, on: .here, resume: resume)
            }
        }
    }

    private func play(_ item: JellyfinItem, on destination: Destination, resume: Bool) {
        guard let url = jellyfin.infuseURL(for: item, resume: resume, onHomeDevice: destination == .appleTV) else { return }
        switch destination {
        case .here:
            openURL(url)
        case .appleTV:
            Task {
                if await appleTV.play(url), showRemoteAfterPlay {
                    isShowingRemote = true
                }
            }
        }
    }
}

extension View {
    func playbackChooser(item: Binding<JellyfinItem?>) -> some View {
        modifier(PlaybackChooser(item: item))
    }
}
