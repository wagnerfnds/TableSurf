import Foundation
import Observation
import TableSurfCore

/// Scripts SQL do app: arquivos `.sql` em `Documents/Scripts`, que aparecem no app
/// Arquivos (No Meu iPad › TableSurf › Scripts). Dá para soltar ali, pelo Finder ou
/// AirDrop, a pasta de scripts do DBeaver inteira.
///
/// Mantém a árvore em memória para a UI e corrige as abas do console quando um script
/// aberto é renomeado, movido ou excluído.
@MainActor
@Observable
final class ScriptLibrary {
    static let shared = ScriptLibrary()

    let store: ScriptStore
    private(set) var tree: ScriptNode
    /// Pastas abertas na árvore, pelo caminho relativo à raiz. Guardado entre aberturas.
    var expanded: Set<String> {
        didSet { UserDefaults.standard.set(Array(expanded), forKey: Self.expandedKey) }
    }

    private static let expandedKey = "scripts.expandedFolders"
    private static let migratedKey = "scripts.savedQueriesMigrated"

    private init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        store = ScriptStore(root: documents.appending(path: "Scripts", directoryHint: .isDirectory))
        expanded = Set(UserDefaults.standard.stringArray(forKey: Self.expandedKey) ?? [])
        // Uma vez só: as "consultas salvas" de antes viram scripts. O JSON fica intacto.
        if !UserDefaults.standard.bool(forKey: Self.migratedKey) {
            do {
                try store.importSavedQueries(SavedQueryStore.load())
                UserDefaults.standard.set(true, forKey: Self.migratedKey)
            } catch {
                NSLog("TableSurf: falha ao migrar consultas salvas: \(error)")
            }
        }
        tree = store.tree()
    }

    /// Relê a pasta (arquivos podem chegar pelo app Arquivos a qualquer momento).
    func reload() {
        tree = store.tree()
    }

    /// Pastas da árvore em ordem de exibição, com a profundidade (para "Mover para…").
    var allFolders: [(node: ScriptNode, depth: Int)] {
        func walk(_ node: ScriptNode, _ depth: Int) -> [(ScriptNode, Int)] {
            (node.children ?? []).filter(\.isFolder).flatMap { [($0, depth)] + walk($0, depth + 1) }
        }
        return walk(tree, 0)
    }

    func relativePath(_ url: URL) -> String {
        let rootPath = store.root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(rootPath) ? String(path.dropFirst(rootPath.count)).trimmingCharacters(in: ["/"]) : path
    }

    func isExpanded(_ folder: ScriptNode) -> Bool { expanded.contains(relativePath(folder.url)) }

    func setExpanded(_ folder: ScriptNode, _ value: Bool) {
        let key = relativePath(folder.url)
        if value { expanded.insert(key) } else { expanded.remove(key) }
    }

    // MARK: - Operações (todas relêem a árvore)

    @discardableResult
    func createScript(named name: String, in folder: URL?, contents: String = "") throws -> URL {
        defer { reload() }
        if let folder { expanded.insert(relativePath(folder)) }
        return try store.createScript(named: name, in: folder, contents: contents)
    }

    @discardableResult
    func createFolder(named name: String, in folder: URL?) throws -> URL {
        defer { reload() }
        if let folder { expanded.insert(relativePath(folder)) }
        let url = try store.createFolder(named: name, in: folder)
        expanded.insert(relativePath(url))
        return url
    }

    func duplicate(_ url: URL) throws {
        defer { reload() }
        try store.duplicate(url)
    }

    func importFiles(_ urls: [URL], into folder: URL?) throws -> Int {
        defer { reload() }
        // URLs do seletor de arquivos são de fora do sandbox: precisam de acesso explícito.
        let accessed = urls.map { $0.startAccessingSecurityScopedResource() }
        defer { for (url, ok) in zip(urls, accessed) where ok { url.stopAccessingSecurityScopedResource() } }
        return try store.importFiles(urls, into: folder).count
    }

    func rename(_ url: URL, to name: String, state: AppState) throws {
        defer { reload() }
        let wasExpanded = expanded.contains(relativePath(url))
        let target = try store.rename(url, to: name)
        if wasExpanded { expanded.remove(relativePath(url)); expanded.insert(relativePath(target)) }
        relocate(from: url, to: target, state: state)
    }

    func move(_ url: URL, to folder: URL?, state: AppState) throws {
        defer { reload() }
        let target = try store.move(url, to: folder)
        if let folder { expanded.insert(relativePath(folder)) }
        relocate(from: url, to: target, state: state)
    }

    /// Excluir não perde o que está aberto: a aba fica com o texto, só sem arquivo.
    func delete(_ url: URL, state: AppState) throws {
        defer { reload() }
        try store.delete(url)
        let prefix = url.standardizedFileURL.path
        for tab in queryTabs(state) {
            guard let current = tab.scriptURL?.standardizedFileURL.path,
                  current == prefix || current.hasPrefix(prefix + "/") else { continue }
            tab.scriptURL = nil
            tab.scriptSavedText = nil
        }
    }

    /// Abas apontando para o item movido (ou para dentro da pasta movida) seguem o arquivo.
    private func relocate(from old: URL, to new: URL, state: AppState) {
        let oldPath = old.standardizedFileURL.path
        let newPath = new.standardizedFileURL.path
        for tab in queryTabs(state) {
            guard let current = tab.scriptURL?.standardizedFileURL.path else { continue }
            if current == oldPath {
                tab.scriptURL = new
            } else if current.hasPrefix(oldPath + "/") {
                tab.scriptURL = URL(fileURLWithPath: newPath + current.dropFirst(oldPath.count))
            }
        }
    }

    private func queryTabs(_ state: AppState) -> [EditorTab] {
        state.sessions.values.flatMap(\.tabs).filter { $0.kind == .query }
    }
}

// MARK: - Aba do console ligada a um script

extension EditorTab {
    var scriptName: String? { scriptURL?.deletingPathExtension().lastPathComponent }

    var hasUnsavedScriptChanges: Bool { scriptURL != nil && sqlText != scriptSavedText }

    /// Grava o texto no script, se mudou. Em erro a aba continua com o texto e ligada ao
    /// arquivo (a próxima edição tenta de novo); quem chama avisa o usuário.
    @discardableResult
    func saveScript(_ library: ScriptLibrary = .shared) -> Bool {
        guard let url = scriptURL, sqlText != scriptSavedText else { return true }
        do {
            try library.store.write(sqlText, to: url)
            scriptSavedText = sqlText
            return true
        } catch {
            NSLog("TableSurf: falha ao salvar script: \(error)")
            return false
        }
    }

    /// Abre um script nesta aba, salvando antes o que estiver aberto.
    func openScript(_ url: URL, library: ScriptLibrary = .shared) throws {
        saveScript(library)
        let text = try library.store.read(url)
        scriptURL = url
        scriptSavedText = text
        sqlText = text
    }

    /// Solta o script (já salvo) e deixa a aba como console avulso. Com `replacingWith`,
    /// troca o texto — é o caminho de tudo que reescreve o editor (histórico, "SELECT no
    /// console", Limpar): com o salvamento automático, escrever por cima de uma aba
    /// ligada a um script apagaria o arquivo.
    func detachScript(replacingWith sql: String? = nil, library: ScriptLibrary = .shared) {
        saveScript(library)
        scriptURL = nil
        scriptSavedText = nil
        if let sql { sqlText = sql }
    }
}
