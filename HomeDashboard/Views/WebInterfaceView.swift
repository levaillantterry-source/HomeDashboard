import SafariServices
import SwiftUI

/// Opens a service's web interface in Safari, inside the app.
///
/// Safari rather than an embedded web view on purpose: it shares its cookies and saved passwords
/// with the Safari app, so a login typed once — or stored in the iCloud keychain — is offered again.
struct WebInterfaceView: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let controller = SFSafariViewController(url: url)
        controller.dismissButtonStyle = .close
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

extension View {
    /// Presents the web interface at `url`, and dismisses it when the binding clears.
    func webInterface(url: Binding<URL?>) -> some View {
        sheet(isPresented: Binding(get: { url.wrappedValue != nil },
                                   set: { if !$0 { url.wrappedValue = nil } })) {
            if let address = url.wrappedValue {
                WebInterfaceView(url: address)
                    .ignoresSafeArea()
            }
        }
    }
}
