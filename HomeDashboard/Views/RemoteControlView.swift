import SwiftUI

/// Apple TV remote, driven through the server bridge.
struct RemoteControlView: View {
    @Environment(AppleTVStore.self) private var appleTV
    @Environment(\.dismiss) private var dismiss
    @State private var pressCount = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                directionPad

                HStack(spacing: 20) {
                    RemoteButton("Retour", systemImage: "chevron.backward") { send(.menu) }
                    RemoteButton("Accueil", systemImage: "tv") { send(.home) }
                    RemoteButton("Lecture/Pause", systemImage: "playpause.fill") { send(.playPause) }
                }

                HStack(spacing: 20) {
                    RemoteButton("Reculer", systemImage: "gobackward") { send(.skipBackward) }
                    RemoteButton("Baisser le volume", systemImage: "speaker.minus.fill") { send(.volumeDown) }
                    RemoteButton("Monter le volume", systemImage: "speaker.plus.fill") { send(.volumeUp) }
                    RemoteButton("Avancer", systemImage: "goforward") { send(.skipForward) }
                }

                if let error = appleTV.remoteError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sensoryFeedback(.impact(weight: .light), trigger: pressCount)
            .navigationTitle("Télécommande")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }

    /// Circular pad: four arrows around a central "OK" button, like the Siri Remote.
    private var directionPad: some View {
        ZStack {
            Circle()
                .fill(.fill.tertiary)
            VStack {
                padArrow("Haut", systemImage: "chevron.up") { send(.up) }
                Spacer()
                padArrow("Bas", systemImage: "chevron.down") { send(.down) }
            }
            .padding(.vertical, 12)
            HStack {
                padArrow("Gauche", systemImage: "chevron.left") { send(.left) }
                Spacer()
                padArrow("Droite", systemImage: "chevron.right") { send(.right) }
            }
            .padding(.horizontal, 12)
            Button {
                send(.select)
            } label: {
                Text("OK")
                    .font(.title2.bold())
                    .frame(width: 96, height: 96)
                    .background(.fill.secondary, in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Sélectionner")
        }
        .frame(width: 260, height: 260)
    }

    private func padArrow(_ label: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title.weight(.semibold))
                .frame(width: 60, height: 60)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func send(_ command: RemoteCommand) {
        pressCount += 1
        Task { await appleTV.send(command) }
    }
}

private struct RemoteButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.title2)
                .frame(width: 60, height: 60)
                .background(.fill.tertiary, in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}
