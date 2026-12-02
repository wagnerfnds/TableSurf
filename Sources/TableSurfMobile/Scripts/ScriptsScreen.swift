import SwiftUI
import TableSurfCore

/// Scripts na coluna de conteúdo: tocar num script abre no console desta conexão.
struct ScriptsScreen: View {
    @Environment(AppState.self) private var state
    @Environment(Navigator.self) private var navigator
    let connectionID: UUID

    @State private var failure: String?

    private var consoleTab: EditorTab {
        let session = state.session(for: connectionID)
        return session.tabs.first { $0.kind == .query } ?? session.newQuery()
    }

    var body: some View {
        ScriptsBrowser(
            currentScript: state.session(for: connectionID).tabs.first { $0.kind == .query }?.scriptURL
        ) { url in
            do {
                try consoleTab.openScript(url)
                navigator.route = .console
            } catch {
                failure = error.localizedDescription
                Haptics.error()
            }
        }
        .navigationTitle("Scripts")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Não foi possível abrir o script", isPresented: .init(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }
}
