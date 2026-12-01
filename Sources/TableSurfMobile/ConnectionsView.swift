import SwiftUI
import TableSurfCore

/// Tela inicial: conexões agrupadas por workspace.
struct ConnectionsView: View {
    @Environment(AppState.self) private var state
    @Environment(Navigator.self) private var navigator

    @State private var search = ""
    @State private var editing: ConnectionDraft?
    @State private var showSettings = false
    @State private var showNewWorkspace = false
    @State private var newWorkspaceName = ""
    @State private var renamingWorkspace: Workspace?
    @State private var deletingConnection: ConnectionConfig?
    @State private var deletingWorkspace: Workspace?
    @State private var folderPrompt: FolderPrompt?
    @State private var folderName = ""
    @State private var deletingFolder: FolderRef?

    var body: some View {
        @Bindable var navigator = navigator
        List(selection: $navigator.connectionID) {
            ForEach(state.workspaces) { workspace in
                let connections = filtered(workspace.connections)
                if !connections.isEmpty || search.isEmpty {
                    Section {
                        ForEach(workspace.folders) { folder in
                            let inFolder = filtered(workspace.connections(in: folder.id))
                            if search.isEmpty || !inFolder.isEmpty {
                                DisclosureGroup(isExpanded: expansion(of: folder, in: workspace)) {
                                    ForEach(inFolder) { connection in
                                        connectionRow(connection, in: workspace)
                                    }
                                    if inFolder.isEmpty {
                                        Button {
                                            newConnection(in: workspace.id, folder: folder.id)
                                        } label: {
                                            Label("Adicionar conexão", systemImage: "plus.circle")
                                                .font(.subheadline)
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                } label: {
                                    folderLabel(folder, count: workspace.connections(in: folder.id).count)
                                        .contextMenu { folderMenu(folder, in: workspace) }
                                }
                            }
                        }
                        ForEach(filtered(workspace.looseConnections)) { connection in
                            connectionRow(connection, in: workspace)
                        }
                        if connections.isEmpty {
                            if workspace.folders.isEmpty {
                                Button {
                                    newConnection(in: workspace.id)
                                } label: {
                                    Label("Adicionar conexão", systemImage: "plus.circle")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    } header: {
                        workspaceHeader(workspace)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("TableSurf")
        .searchable(text: $search, prompt: "Buscar conexões")
        .overlay {
            if state.workspaces.allSatisfy({ $0.connections.isEmpty }) && search.isEmpty {
                emptyState
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { showSettings = true } label: {
                    Label("Preferências", systemImage: "gearshape")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { newConnection(in: nil) } label: {
                        Label("Nova conexão", systemImage: "cylinder.split.1x2")
                    }
                    if state.workspaces.count > 1 {
                        Menu {
                            ForEach(state.workspaces) { workspace in
                                Button(workspace.name) { promptNewFolder(in: workspace.id) }
                            }
                        } label: {
                            Label("Nova pasta", systemImage: "folder.badge.plus")
                        }
                    } else {
                        Button { promptNewFolder(in: nil) } label: {
                            Label("Nova pasta", systemImage: "folder.badge.plus")
                        }
                    }
                    Button {
                        newWorkspaceName = ""
                        showNewWorkspace = true
                    } label: {
                        Label("Novo workspace", systemImage: "square.stack.3d.up.badge.automatic")
                    }
                } label: {
                    Label("Adicionar", systemImage: "plus")
                } primaryAction: {
                    newConnection(in: nil)
                }
            }
        }
        .sheet(item: $editing) { draft in
            NavigationStack {
                ConnectionFormView(draft: draft)
            }
        }
        .sheet(isPresented: $showSettings) {
            NavigationStack { SettingsScreen() }
        }
        .alert("Novo workspace", isPresented: $showNewWorkspace) {
            TextField("Nome", text: $newWorkspaceName)
            Button("Criar") {
                let name = newWorkspaceName.trimmingCharacters(in: .whitespaces)
                state.addWorkspace(named: name.isEmpty ? "Workspace" : name)
            }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Workspaces agrupam conexões — por cliente, ambiente ou projeto.")
        }
        .alert("Renomear workspace", isPresented: .init(
            get: { renamingWorkspace != nil },
            set: { if !$0 { renamingWorkspace = nil } }
        )) {
            TextField("Nome", text: $newWorkspaceName)
            Button("Salvar") {
                if let workspace = renamingWorkspace,
                   let index = state.workspaces.firstIndex(where: { $0.id == workspace.id }) {
                    let name = newWorkspaceName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty {
                        state.workspaces[index].name = name
                        WorkspaceStore.save(state.workspaces)
                    }
                }
                renamingWorkspace = nil
            }
            Button("Cancelar", role: .cancel) { renamingWorkspace = nil }
        }
        .confirmationDialog(
            "Remover “\(deletingConnection?.name ?? "")”?",
            isPresented: .init(get: { deletingConnection != nil }, set: { if !$0 { deletingConnection = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remover conexão", role: .destructive) {
                if let connection = deletingConnection {
                    if navigator.connectionID == connection.id { navigator.connectionID = nil }
                    state.deleteConnection(connection)
                    Haptics.success()
                }
                deletingConnection = nil
            }
        } message: {
            Text("A senha guardada no Keychain também é apagada.")
        }
        .alert(folderPrompt?.title ?? "", isPresented: .init(
            get: { folderPrompt != nil },
            set: { if !$0 { folderPrompt = nil } }
        )) {
            TextField("Nome da pasta", text: $folderName)
            Button(folderPrompt?.isRename == true ? "Salvar" : "Criar") { commitFolderPrompt() }
            Button("Cancelar", role: .cancel) { folderPrompt = nil }
        } message: {
            if folderPrompt?.isRename != true {
                Text("Pastas organizam as conexões dentro do workspace — por ambiente, cliente ou serviço.")
            }
        }
        .confirmationDialog(
            "Remover a pasta “\(deletingFolder?.name ?? "")”?",
            isPresented: .init(get: { deletingFolder != nil }, set: { if !$0 { deletingFolder = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remover pasta", role: .destructive) {
                if let folder = deletingFolder {
                    state.deleteFolder(folder.id, in: folder.workspaceID)
                    Haptics.success()
                }
                deletingFolder = nil
            }
        } message: {
            Text("As conexões da pasta continuam no workspace, fora de pastas.")
        }
        .confirmationDialog(
            "Remover o workspace “\(deletingWorkspace?.name ?? "")”?",
            isPresented: .init(get: { deletingWorkspace != nil }, set: { if !$0 { deletingWorkspace = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remover workspace e conexões", role: .destructive) {
                if let workspace = deletingWorkspace {
                    if let id = navigator.connectionID, workspace.connections.contains(where: { $0.id == id }) {
                        navigator.connectionID = nil
                    }
                    for connection in workspace.connections {
                        KeychainManager.deletePassword(for: connection.id)
                        KeychainManager.deletePassword(for: connection.id, kind: .ssh)
                    }
                    state.deleteWorkspace(workspace)
                }
                deletingWorkspace = nil
            }
        } message: {
            Text("\(deletingWorkspace?.connections.count ?? 0) conexão(ões) serão removidas.")
        }
    }

    // MARK: - Partes

    private func workspaceHeader(_ workspace: Workspace) -> some View {
        HStack {
            Text(workspace.name)
            Spacer()
            Menu {
                Button { newConnection(in: workspace.id) } label: {
                    Label("Nova conexão aqui", systemImage: "plus")
                }
                Button {
                    promptNewFolder(in: workspace.id)
                } label: {
                    Label("Nova pasta", systemImage: "folder.badge.plus")
                }
                Button {
                    newWorkspaceName = workspace.name
                    renamingWorkspace = workspace
                } label: {
                    Label("Renomear", systemImage: "pencil")
                }
                Divider()
                Button(role: .destructive) { deletingWorkspace = workspace } label: {
                    Label("Remover workspace", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(minWidth: 32, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Opções do workspace \(workspace.name)")
        }
    }

    @ViewBuilder
    private func menu(for connection: ConnectionConfig, in workspace: Workspace) -> some View {
        if state.active[connection.id] != nil {
            Button { disconnect(connection.id) } label: {
                Label("Desconectar", systemImage: "bolt.slash")
            }
        } else {
            Button {
                navigator.connectionID = connection.id
            } label: {
                Label("Conectar", systemImage: "bolt")
            }
        }
        Button {
            editing = ConnectionDraft(config: connection, workspaceID: workspace.id)
        } label: {
            Label("Editar", systemImage: "pencil")
        }
        Button {
            var copy = connection
            copy.id = UUID()
            copy.name = connection.name + " (cópia)"
            copy.password = KeychainManager.password(for: connection.id) ?? ""
            state.addConnection(copy, sshSecret: KeychainManager.password(for: connection.id, kind: .ssh), to: workspace.id)
        } label: {
            Label("Duplicar", systemImage: "plus.square.on.square")
        }
        if state.workspaces.count > 1 || !workspace.folders.isEmpty {
            Menu {
                moveTargets(for: connection, in: workspace)
            } label: {
                Label("Mover para…", systemImage: "folder")
            }
        }
        Divider()
        Button(role: .destructive) { deletingConnection = connection } label: {
            Label("Remover", systemImage: "trash")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Sem conexões", systemImage: "cylinder.split.1x2")
        } description: {
            Text("Conecte-se a PostgreSQL, MySQL ou abra um arquivo SQLite.")
        } actions: {
            Button {
                newConnection(in: nil)
            } label: {
                Label("Nova conexão", systemImage: "plus")
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    // MARK: - Ações

    private func filtered(_ connections: [ConnectionConfig]) -> [ConnectionConfig] {
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return connections }
        return connections.filter {
            $0.name.lowercased().contains(query)
                || $0.host.lowercased().contains(query)
                || $0.database.lowercased().contains(query)
                || $0.engine.displayName.lowercased().contains(query)
        }
    }

    private func newConnection(in workspaceID: UUID?, folder folderID: UUID? = nil) {
        if state.workspaces.isEmpty { state.addWorkspace(named: "Conexões") }
        let target = workspaceID ?? state.workspaces.first?.id
        editing = ConnectionDraft(config: ConnectionConfig(folderID: folderID), workspaceID: target, isNew: true)
    }

    private func disconnect(_ id: UUID) {
        state.disconnect(id)
        navigator.resetTables(for: id)
        if navigator.connectionID == id { navigator.route = nil }
        Haptics.tap()
    }

    private func move(_ connection: ConnectionConfig, to workspaceID: UUID, folder folderID: UUID?) {
        state.moveConnection(connection.id, to: workspaceID, folder: folderID)
        Haptics.success()
    }

    private func promptNewFolder(in workspaceID: UUID?) {
        if state.workspaces.isEmpty { state.addWorkspace(named: "Conexões") }
        guard let target = workspaceID ?? state.workspaces.first?.id else { return }
        folderName = ""
        folderPrompt = FolderPrompt(workspaceID: target, folderID: nil)
    }

    private func commitFolderPrompt() {
        guard let prompt = folderPrompt else { return }
        let name = folderName.trimmingCharacters(in: .whitespaces)
        if let folderID = prompt.folderID {
            if !name.isEmpty { state.renameFolder(folderID, in: prompt.workspaceID, to: name) }
        } else {
            state.addFolder(named: name.isEmpty ? "Nova pasta" : name, to: prompt.workspaceID)
            Haptics.success()
        }
        folderPrompt = nil
    }

    // MARK: - Pastas

    /// Durante a busca as pastas ficam abertas: o resultado não pode ficar escondido
    /// dentro de uma pasta recolhida.
    private func expansion(of folder: ConnectionFolder, in workspace: Workspace) -> Binding<Bool> {
        Binding(
            get: { !search.isEmpty || !folder.isCollapsed },
            set: { expanded in
                guard search.isEmpty else { return }
                state.setFolderCollapsed(folder.id, in: workspace.id, collapsed: !expanded)
            }
        )
    }

    private func folderLabel(_ folder: ConnectionFolder, count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: folder.isCollapsed && search.isEmpty ? "folder.fill" : "folder")
                .foregroundStyle(.tint)
                .frame(width: 24)
            Text(folder.name)
                .font(.body.weight(.medium))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text("\(count)")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Pasta \(folder.name), \(count) conexões")
    }

    @ViewBuilder
    private func folderMenu(_ folder: ConnectionFolder, in workspace: Workspace) -> some View {
        Button { newConnection(in: workspace.id, folder: folder.id) } label: {
            Label("Nova conexão aqui", systemImage: "plus")
        }
        Button {
            folderName = folder.name
            folderPrompt = FolderPrompt(workspaceID: workspace.id, folderID: folder.id)
        } label: {
            Label("Renomear", systemImage: "pencil")
        }
        Divider()
        Button(role: .destructive) {
            deletingFolder = FolderRef(id: folder.id, workspaceID: workspace.id, name: folder.name)
        } label: {
            Label("Remover pasta", systemImage: "folder.badge.minus")
        }
    }

    /// Destinos de "Mover para…": as outras pastas do mesmo workspace, "fora de pasta"
    /// e os outros workspaces (cada um com suas pastas).
    @ViewBuilder
    private func moveTargets(for connection: ConnectionConfig, in workspace: Workspace) -> some View {
        let current = workspace.folders.contains { $0.id == connection.folderID } ? connection.folderID : nil
        if !workspace.folders.isEmpty {
            Section(workspace.name) {
                ForEach(workspace.folders.filter { $0.id != current }) { folder in
                    Button { move(connection, to: workspace.id, folder: folder.id) } label: {
                        Label(folder.name, systemImage: "folder")
                    }
                }
                if current != nil {
                    Button { move(connection, to: workspace.id, folder: nil) } label: {
                        Label("Fora de pasta", systemImage: "tray")
                    }
                }
            }
        }
        ForEach(state.workspaces.filter { $0.id != workspace.id }) { target in
            if target.folders.isEmpty {
                Button { move(connection, to: target.id, folder: nil) } label: {
                    Label(target.name, systemImage: "square.stack.3d.up")
                }
            } else {
                Menu {
                    Button { move(connection, to: target.id, folder: nil) } label: {
                        Label("Fora de pasta", systemImage: "tray")
                    }
                    ForEach(target.folders) { folder in
                        Button { move(connection, to: target.id, folder: folder.id) } label: {
                            Label(folder.name, systemImage: "folder")
                        }
                    }
                } label: {
                    Label(target.name, systemImage: "square.stack.3d.up")
                }
            }
        }
    }

    // MARK: - Linha de conexão

    private func connectionRow(_ connection: ConnectionConfig, in workspace: Workspace) -> some View {
        ConnectionRow(connection: connection)
            .tag(connection.id)
            .swipeActions(edge: .trailing) {
                Button(role: .destructive) {
                    deletingConnection = connection
                } label: { Label("Remover", systemImage: "trash") }
                Button {
                    editing = ConnectionDraft(config: connection, workspaceID: workspace.id)
                } label: { Label("Editar", systemImage: "pencil") }
                .tint(.indigo)
            }
            .swipeActions(edge: .leading) {
                if state.active[connection.id] != nil {
                    Button {
                        disconnect(connection.id)
                    } label: { Label("Desconectar", systemImage: "bolt.slash") }
                    .tint(.orange)
                }
            }
            .contextMenu { menu(for: connection, in: workspace) }
    }
}

/// Alerta de criar (`folderID` nil) ou renomear uma pasta.
private struct FolderPrompt {
    var workspaceID: UUID
    var folderID: UUID?
    var isRename: Bool { folderID != nil }
    var title: String { isRename ? "Renomear pasta" : "Nova pasta" }
}

private struct FolderRef {
    var id: UUID
    var workspaceID: UUID
    var name: String
}

/// O que o formulário de conexão recebe para abrir.
struct ConnectionDraft: Identifiable {
    var id: UUID { config.id }
    var config: ConnectionConfig
    var workspaceID: UUID?
    var isNew = false
}

// MARK: - Linha

private struct ConnectionRow: View {
    @Environment(AppState.self) private var state
    let connection: ConnectionConfig

    var body: some View {
        HStack(spacing: 12) {
            EngineBadge(engine: connection.engine, size: 38)
                .overlay(alignment: .bottomTrailing) {
                    StatusDot(status: state.connectionStatus[connection.id])
                        .padding(2)
                        .background(Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)))
                        .offset(x: 4, y: 4)
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if let color = ConnectionColor.color(for: connection.color) {
                        Circle().fill(color).frame(width: 8, height: 8)
                    }
                    Text(connection.name)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                }
                Text(subtitle)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if case .failed(let message) = state.connectionStatus[connection.id] {
                    Text(message)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        if connection.engine == .sqlite {
            return connection.sqlitePath.isEmpty ? "sem arquivo" : (connection.sqlitePath as NSString).lastPathComponent
        }
        let target = connection.database.isEmpty
            ? "\(connection.host):\(connection.port)"
            : "\(connection.host):\(connection.port)/\(connection.database)"
        return connection.username.isEmpty ? target : "\(connection.username)@\(target)"
    }
}
