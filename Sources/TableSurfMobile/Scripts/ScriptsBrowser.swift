import SwiftUI
import UniformTypeIdentifiers
import TableSurfCore

/// Árvore de scripts `.sql` com pastas — o "Scripts" do DBeaver. Tocar num script abre no
/// console; o toque longo tem renomear, duplicar, mover, compartilhar e excluir.
struct ScriptsBrowser: View {
    @Environment(AppState.self) private var state
    /// Script aberto no console agora (fica destacado).
    var currentScript: URL?
    var onOpen: (URL) -> Void

    private var library: ScriptLibrary { .shared }

    @State private var search = ""
    @State private var prompt: NamePrompt?
    @State private var promptText = ""
    @State private var deleting: ScriptNode?
    @State private var importTarget: ImportTarget?
    @State private var errorMessage: String?

    var body: some View {
        List {
            if search.isEmpty {
                ScriptTreeRows(node: library.tree, current: currentScript, perform: perform)
            } else {
                ForEach(matches) { script in
                    ScriptRow(script: script, folderPath: folderPath(of: script), isCurrent: isCurrent(script))
                        .contentShape(Rectangle())
                        .onTapGesture { perform(.open, script) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "Buscar scripts")
        .refreshable { library.reload() }
        .onAppear { library.reload() }
        .overlay {
            if library.tree.children?.isEmpty ?? true {
                emptyState
            } else if !search.isEmpty && matches.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    addButtons(in: nil)
                } label: {
                    Label("Adicionar", systemImage: "plus")
                }
            }
        }
        .alert(prompt?.title ?? "", isPresented: .init(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField("Nome", text: $promptText)
                .textInputAutocapitalization(.sentences)
            Button(prompt?.confirmLabel ?? "OK") { commitPrompt() }
            Button("Cancelar", role: .cancel) { prompt = nil }
        }
        .confirmationDialog(
            deleting.map { $0.isFolder ? "Excluir a pasta “\($0.name)”?" : "Excluir “\($0.name).sql”?" } ?? "",
            isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Excluir", role: .destructive) {
                if let node = deleting { attempt { try library.delete(node.url, state: state) } }
                deleting = nil
            }
        } message: {
            if let node = deleting, node.isFolder, node.scriptCount > 0 {
                Text("\(node.scriptCount) script(s) dentro dela também serão apagados. Não dá para desfazer.")
            } else {
                Text("Não dá para desfazer.")
            }
        }
        .fileImporter(
            isPresented: .init(get: { importTarget != nil }, set: { if !$0 { importTarget = nil } }),
            allowedContentTypes: [UTType(filenameExtension: "sql") ?? .plainText, .plainText],
            allowsMultipleSelection: true
        ) { outcome in
            let folder = importTarget?.folder
            importTarget = nil
            switch outcome {
            case .success(let urls):
                attempt {
                    let count = try library.importFiles(urls, into: folder)
                    if count > 0 { Haptics.success() }
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
        .alert("Não foi possível concluir", isPresented: .init(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Partes

    @ViewBuilder
    private func addButtons(in folder: URL?) -> some View {
        Button { ask(.newScript(folder: folder)) } label: {
            Label("Novo script", systemImage: "doc.badge.plus")
        }
        Button { ask(.newFolder(folder: folder)) } label: {
            Label("Nova pasta", systemImage: "folder.badge.plus")
        }
        Button { importTarget = ImportTarget(folder: folder) } label: {
            Label("Importar arquivos .sql…", systemImage: "square.and.arrow.down")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Nenhum script", systemImage: "doc.text")
        } description: {
            Text("Crie scripts para guardar suas consultas, ou traga seus arquivos .sql pelo app Arquivos: No Meu iPad › TableSurf › Scripts.")
        } actions: {
            Button { ask(.newScript(folder: nil)) } label: {
                Label("Novo script", systemImage: "doc.badge.plus")
            }
            .buttonStyle(.borderedProminent)
            Button { importTarget = ImportTarget(folder: nil) } label: {
                Label("Importar arquivos", systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.bordered)
        }
    }

    private var matches: [ScriptNode] {
        let query = search.trimmingCharacters(in: .whitespaces)
        return library.tree.allScripts.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private func folderPath(of script: ScriptNode) -> String? {
        let path = library.relativePath(script.url.deletingLastPathComponent())
        return path.isEmpty ? nil : path.replacingOccurrences(of: "/", with: " › ")
    }

    private func isCurrent(_ node: ScriptNode) -> Bool {
        currentScript?.standardizedFileURL == node.url.standardizedFileURL
    }

    // MARK: - Ações

    private func perform(_ action: ScriptAction, _ node: ScriptNode) {
        switch action {
        case .open:
            Haptics.tap()
            onOpen(node.url)
        case .newScript:
            ask(.newScript(folder: node.url))
        case .newFolder:
            ask(.newFolder(folder: node.url))
        case .importHere:
            importTarget = ImportTarget(folder: node.url)
        case .rename:
            ask(.rename(node))
        case .duplicate:
            attempt { try library.duplicate(node.url) }
        case .move(let folder):
            attempt { try library.move(node.url, to: folder, state: state) }
        case .delete:
            deleting = node
        }
    }

    private func ask(_ next: NamePrompt) {
        promptText = next.initialText
        prompt = next
    }

    private func commitPrompt() {
        guard let current = prompt else { return }
        prompt = nil
        let name = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        attempt {
            switch current {
            case .newScript(let folder):
                let url = try library.createScript(named: name.isEmpty ? "Novo script" : name, in: folder)
                Haptics.success()
                onOpen(url)
            case .newFolder(let folder):
                try library.createFolder(named: name.isEmpty ? "Nova pasta" : name, in: folder)
                Haptics.success()
            case .rename(let node):
                guard !name.isEmpty else { return }
                try library.rename(node.url, to: name, state: state)
            }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.error()
        }
    }
}

// MARK: - Tipos de apoio

enum ScriptAction {
    case open, newScript, newFolder, importHere, rename, duplicate, delete
    case move(to: URL?)
}

private enum NamePrompt {
    case newScript(folder: URL?)
    case newFolder(folder: URL?)
    case rename(ScriptNode)

    var title: String {
        switch self {
        case .newScript: "Novo script"
        case .newFolder: "Nova pasta"
        case .rename(let node): node.isFolder ? "Renomear pasta" : "Renomear script"
        }
    }

    var confirmLabel: String {
        if case .rename = self { return "Salvar" }
        return "Criar"
    }

    var initialText: String {
        if case .rename(let node) = self { return node.name }
        return ""
    }
}

private struct ImportTarget {
    var folder: URL?
}

// MARK: - Árvore

/// Conteúdo de uma pasta: subpastas recolhíveis e scripts. Recursivo.
private struct ScriptTreeRows: View {
    let node: ScriptNode
    let current: URL?
    let perform: (ScriptAction, ScriptNode) -> Void

    private var library: ScriptLibrary { .shared }

    var body: some View {
        ForEach(node.children ?? []) { child in
            if child.isFolder {
                DisclosureGroup(isExpanded: Binding(
                    get: { library.isExpanded(child) },
                    set: { library.setExpanded(child, $0) }
                )) {
                    ScriptTreeRows(node: child, current: current, perform: perform)
                    if child.children?.isEmpty ?? true {
                        Text("Pasta vazia").font(.subheadline).foregroundStyle(.tertiary)
                    }
                } label: {
                    folderLabel(child)
                        .contextMenu { folderMenu(child) }
                }
            } else {
                ScriptRow(script: child, folderPath: nil, isCurrent: isCurrent(child))
                    .contentShape(Rectangle())
                    .onTapGesture { perform(.open, child) }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { perform(.delete, child) } label: {
                            Label("Excluir", systemImage: "trash")
                        }
                        Button { perform(.rename, child) } label: {
                            Label("Renomear", systemImage: "pencil")
                        }
                        .tint(.indigo)
                    }
                    .contextMenu { scriptMenu(child) }
            }
        }
    }

    private func isCurrent(_ node: ScriptNode) -> Bool {
        current?.standardizedFileURL == node.url.standardizedFileURL
    }

    private func folderLabel(_ folder: ScriptNode) -> some View {
        HStack(spacing: 10) {
            Image(systemName: library.isExpanded(folder) ? "folder" : "folder.fill")
                .foregroundStyle(.tint)
                .frame(width: 24)
            Text(folder.name).font(.body.weight(.medium)).lineLimit(1)
            Spacer(minLength: 4)
            Text("\(folder.scriptCount)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Pasta \(folder.name), \(folder.scriptCount) scripts")
    }

    @ViewBuilder
    private func scriptMenu(_ script: ScriptNode) -> some View {
        Button { perform(.open, script) } label: { Label("Abrir no console", systemImage: "terminal") }
        Button { perform(.rename, script) } label: { Label("Renomear", systemImage: "pencil") }
        Button { perform(.duplicate, script) } label: { Label("Duplicar", systemImage: "plus.square.on.square") }
        moveMenu(script)
        ShareLink(item: script.url) { Label("Compartilhar", systemImage: "square.and.arrow.up") }
        Divider()
        Button(role: .destructive) { perform(.delete, script) } label: { Label("Excluir", systemImage: "trash") }
    }

    @ViewBuilder
    private func folderMenu(_ folder: ScriptNode) -> some View {
        Button { perform(.newScript, folder) } label: { Label("Novo script aqui", systemImage: "doc.badge.plus") }
        Button { perform(.newFolder, folder) } label: { Label("Nova pasta aqui", systemImage: "folder.badge.plus") }
        Button { perform(.importHere, folder) } label: { Label("Importar arquivos aqui…", systemImage: "square.and.arrow.down") }
        Divider()
        Button { perform(.rename, folder) } label: { Label("Renomear", systemImage: "pencil") }
        moveMenu(folder)
        Divider()
        Button(role: .destructive) { perform(.delete, folder) } label: { Label("Excluir pasta", systemImage: "trash") }
    }

    /// Destinos: a raiz e todas as pastas, menos a pasta atual do item e (para pastas)
    /// ela mesma e o que está dentro dela.
    private func moveMenu(_ item: ScriptNode) -> some View {
        let parent = item.url.deletingLastPathComponent().standardizedFileURL.path
        let own = item.url.standardizedFileURL.path
        let rootPath = library.store.root.standardizedFileURL.path
        return Menu {
            if parent != rootPath {
                Button { perform(.move(to: nil), item) } label: { Label("Scripts (raiz)", systemImage: "tray") }
            }
            ForEach(library.allFolders, id: \.node.id) { entry in
                let path = entry.node.url.standardizedFileURL.path
                if path != parent, path != own, !path.hasPrefix(own + "/") {
                    Button { perform(.move(to: entry.node.url), item) } label: {
                        Label(String(repeating: "    ", count: entry.depth) + entry.node.name, systemImage: "folder")
                    }
                }
            }
        } label: {
            Label("Mover para…", systemImage: "folder")
        }
    }
}

/// Linha de um script: ícone, nome e (na busca) a pasta onde ele está.
private struct ScriptRow: View {
    let script: ScriptNode
    let folderPath: String?
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.text")
                .foregroundStyle(.orange)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(script.name)
                    .font(isCurrent ? .body.weight(.semibold) : .body)
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                if let folderPath {
                    Text(folderPath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if let modified = script.modifiedAt {
                    Text(modified, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if isCurrent {
                Image(systemName: "checkmark").font(.footnote.weight(.semibold)).foregroundStyle(.tint)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}
