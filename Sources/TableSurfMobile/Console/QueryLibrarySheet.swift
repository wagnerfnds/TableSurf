import SwiftUI
import TableSurfCore

/// Histórico da sessão e scripts `.sql` (globais, com pastas).
struct QueryLibrarySheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: ConnectionSession
    /// Script aberto no console agora.
    let currentScript: URL?
    /// Usar uma consulta do histórico no editor.
    let onPick: (String) -> Void
    /// Abrir um script no console.
    let onOpenScript: (URL) -> Void
    var initialMode: Mode = .history

    enum Mode: String, CaseIterable, Identifiable {
        case history = "Histórico"
        case scripts = "Scripts"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .history
    @State private var search = ""
    @State private var showingSavePrompt = false
    @State private var saveTitle = ""
    @State private var pendingSaveSQL = ""
    @State private var saveError: String?

    var body: some View {
        Group {
            switch mode {
            case .history:
                historyList
            case .scripts:
                ScriptsBrowser(currentScript: currentScript) { url in
                    onOpenScript(url)
                    dismiss()
                }
            }
        }
        .navigationTitle("Biblioteca")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Modo", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Fechar") { dismiss() }
            }
        }
        .alert("Salvar como script", isPresented: $showingSavePrompt) {
            TextField("Nome do script", text: $saveTitle)
            Button("Salvar") { saveAsScript() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("O script fica em Scripts, como um arquivo .sql.")
        }
        .alert("Não foi possível salvar", isPresented: .init(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveError ?? "")
        }
        .onAppear {
            mode = initialMode
            if mode == .history && session.queryHistory.isEmpty { mode = .scripts }
        }
    }

    private var historyList: some View {
        List {
            ForEach(Array(filteredHistory.enumerated()), id: \.offset) { _, sql in
                Button {
                    pick(sql)
                } label: {
                    SQLPreview(sql: sql)
                }
                .swipeActions(edge: .leading) {
                    Button {
                        askToSave(sql)
                    } label: { Label("Salvar", systemImage: "doc.badge.plus") }
                    .tint(.orange)
                }
                .contextMenu {
                    Button { pick(sql) } label: { Label("Usar no editor", systemImage: "square.and.pencil") }
                    Button { askToSave(sql) } label: { Label("Salvar como script…", systemImage: "doc.badge.plus") }
                    Button {
                        UIPasteboard.general.string = sql
                    } label: { Label("Copiar", systemImage: "doc.on.doc") }
                }
            }
        }
        .listStyle(.plain)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Buscar")
        .overlay {
            if filteredHistory.isEmpty {
                ContentUnavailableView(
                    search.isEmpty ? "Sem histórico" : "Nada encontrado",
                    systemImage: "clock.arrow.circlepath",
                    description: search.isEmpty ? Text("As consultas executadas nesta sessão aparecem aqui.") : nil
                )
            }
        }
    }

    private var filteredHistory: [String] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return session.queryHistory }
        return session.queryHistory.filter { $0.lowercased().contains(query) }
    }

    private func askToSave(_ sql: String) {
        pendingSaveSQL = sql
        saveTitle = ""
        showingSavePrompt = true
    }

    private func saveAsScript() {
        let name = saveTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try ScriptLibrary.shared.createScript(named: name.isEmpty ? "Consulta" : name, in: nil, contents: pendingSaveSQL)
            mode = .scripts
            Haptics.success()
        } catch {
            saveError = error.localizedDescription
        }
    }

    private func pick(_ sql: String) {
        Haptics.tap()
        onPick(sql)
        dismiss()
    }
}

private struct SQLPreview: View {
    let sql: String

    var body: some View {
        Text(AttributedString(SQLSyntaxHighlighter.attributed(String(sql.flattenedSQL.prefix(400)), fontSize: 13)))
            .lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
    }
}
