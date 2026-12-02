import Foundation

/// Item da árvore de scripts: uma pasta ou um arquivo `.sql`.
public struct ScriptNode: Identifiable, Hashable, Sendable {
    public var url: URL
    public var isFolder: Bool
    public var modifiedAt: Date?
    /// Conteúdo da pasta (pastas primeiro, depois scripts). `nil` para scripts.
    public var children: [ScriptNode]?

    public var id: URL { url }

    /// Nome para exibir: o arquivo sem a extensão `.sql`.
    public var name: String {
        isFolder ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
    }

    /// Quantos scripts há dentro (recursivo). 0 para um script.
    public var scriptCount: Int {
        (children ?? []).reduce(0) { $0 + ($1.isFolder ? $1.scriptCount : 1) }
    }

    /// Todos os scripts da subárvore, em ordem de exibição.
    public var allScripts: [ScriptNode] {
        (children ?? []).flatMap { $0.isFolder ? $0.allScripts : [$0] }
    }
}

public enum ScriptStoreError: LocalizedError {
    case invalidName
    case alreadyExists(String)
    case moveIntoItself

    public var errorDescription: String? {
        switch self {
        case .invalidName: "Nome inválido."
        case .alreadyExists(let name): "Já existe “\(name)” nesta pasta."
        case .moveIntoItself: "Uma pasta não pode ir para dentro dela mesma."
        }
    }
}

/// Scripts SQL guardados como arquivos `.sql` numa pasta comum, com subpastas — o mesmo
/// modelo do DBeaver. Sendo arquivos de verdade, dá para trazê-los do computador (Finder,
/// AirDrop, app Arquivos) e levá-los de volta sem exportar nada.
public struct ScriptStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static let fileExtension = "sql"

    // MARK: - Leitura

    /// Árvore completa a partir da raiz (que é criada se não existir).
    public func tree() -> ScriptNode {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return node(at: root, isFolder: true)
    }

    private func node(at url: URL, isFolder: Bool) -> ScriptNode {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard isFolder else { return ScriptNode(url: url, isFolder: false, modifiedAt: modified, children: nil) }
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        )) ?? []
        var folders: [ScriptNode] = []
        var scripts: [ScriptNode] = []
        for entry in entries {
            let directory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            if directory {
                folders.append(node(at: entry, isFolder: true))
            } else if entry.pathExtension.lowercased() == Self.fileExtension {
                scripts.append(node(at: entry, isFolder: false))
            }
        }
        // Ordem "natural" (GLP-1317 antes de GLP-1381, "Calculo 2" antes de "Calculo 10").
        let byName: (ScriptNode, ScriptNode) -> Bool = { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return ScriptNode(
            url: url,
            isFolder: true,
            modifiedAt: modified,
            children: folders.sorted(by: byName) + scripts.sorted(by: byName)
        )
    }

    public func read(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        // Scripts vindos do Windows às vezes não são UTF-8 (DBeaver usa o encoding do sistema).
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
    }

    public func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    // MARK: - Criação

    /// Cria um script vazio (ou com `contents`) em `folder`. Se o nome já existir, numera:
    /// "Novo script 2", "Novo script 3"…
    @discardableResult
    public func createScript(named name: String, in folder: URL? = nil, contents: String = "") throws -> URL {
        let base = try Self.sanitized(name, stripping: Self.fileExtension)
        let directory = folder ?? root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = uniqueURL(base: base, ext: Self.fileExtension, in: directory)
        try write(contents, to: url)
        return url
    }

    @discardableResult
    public func createFolder(named name: String, in folder: URL? = nil) throws -> URL {
        let base = try Self.sanitized(name, stripping: nil)
        let url = uniqueURL(base: base, ext: nil, in: folder ?? root)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Cópia de um script ao lado do original ("Custos cópia.sql").
    @discardableResult
    public func duplicate(_ url: URL) throws -> URL {
        let base = url.deletingPathExtension().lastPathComponent + " cópia"
        let target = uniqueURL(base: base, ext: url.pathExtension, in: url.deletingLastPathComponent())
        try FileManager.default.copyItem(at: url, to: target)
        return target
    }

    /// Copia arquivos de fora (app Arquivos, AirDrop) para `folder`. Nomes repetidos são
    /// numerados em vez de sobrescrever.
    public func importFiles(_ urls: [URL], into folder: URL? = nil) throws -> [URL] {
        let directory = folder ?? root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try urls.map { source in
            let base = source.deletingPathExtension().lastPathComponent
            let target = uniqueURL(base: base, ext: Self.fileExtension, in: directory)
            try FileManager.default.copyItem(at: source, to: target)
            return target
        }
    }

    // MARK: - Alteração

    /// Renomeia mantendo a pasta e a extensão. Devolve a nova URL.
    @discardableResult
    public func rename(_ url: URL, to name: String) throws -> URL {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
        let base = try Self.sanitized(name, stripping: isFolder ? nil : Self.fileExtension)
        var target = url.deletingLastPathComponent().appending(path: base, directoryHint: isFolder ? .isDirectory : .notDirectory)
        if !isFolder { target.appendPathExtension(url.pathExtension.isEmpty ? Self.fileExtension : url.pathExtension) }
        if target.standardizedFileURL == url.standardizedFileURL { return url }
        // Só muda maiúsculas/minúsculas: no APFS sem distinção de caixa é o mesmo arquivo.
        let sameItem = target.path.lowercased() == url.path.lowercased()
        if !sameItem, FileManager.default.fileExists(atPath: target.path) {
            throw ScriptStoreError.alreadyExists(target.lastPathComponent)
        }
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }

    /// Move um script ou pasta para `folder` (nil = raiz). Devolve a nova URL.
    @discardableResult
    public func move(_ url: URL, to folder: URL?) throws -> URL {
        let directory = (folder ?? root).standardizedFileURL
        let source = url.standardizedFileURL
        if directory.path == source.path || directory.path.hasPrefix(source.path + "/") {
            throw ScriptStoreError.moveIntoItself
        }
        if source.deletingLastPathComponent().path == directory.path { return url }
        let base = source.deletingPathExtension().lastPathComponent
        let ext = source.pathExtension.isEmpty ? nil : source.pathExtension
        let target = uniqueURL(base: base, ext: ext, in: directory)
        try FileManager.default.moveItem(at: source, to: target)
        return target
    }

    public func delete(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    // MARK: - Consultas salvas

    /// Converte as consultas salvas (JSON antigo) em scripts dentro de `folderName`.
    /// Não apaga o JSON: o app do Mac continua usando a lista dele.
    @discardableResult
    public func importSavedQueries(_ queries: [SavedQuery], folderName: String = "Consultas salvas") throws -> [URL] {
        guard !queries.isEmpty else { return [] }
        let folder = root.appending(path: folderName, directoryHint: .isDirectory)
        return try queries.map { query in
            let title = query.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return try createScript(named: title.isEmpty ? "Consulta" : title, in: folder, contents: query.sql)
        }
    }

    // MARK: - Nomes

    /// Nome seguro para arquivo: sem barras, dois-pontos ou ponto inicial (que esconderia o
    /// arquivo), sem a extensão repetida e com no máximo 120 caracteres.
    static func sanitized(_ name: String, stripping ext: String?) throws -> String {
        var base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let ext, base.lowercased().hasSuffix("." + ext) {
            base = String(base.dropLast(ext.count + 1)).trimmingCharacters(in: .whitespaces)
        }
        base = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while base.hasPrefix(".") { base.removeFirst() }
        base = String(base.prefix(120)).trimmingCharacters(in: .whitespaces)
        guard !base.isEmpty else { throw ScriptStoreError.invalidName }
        return base
    }

    private func uniqueURL(base: String, ext: String?, in directory: URL) -> URL {
        func candidate(_ name: String) -> URL {
            var url = directory.appending(path: name, directoryHint: ext == nil ? .isDirectory : .notDirectory)
            if let ext { url.appendPathExtension(ext) }
            return url
        }
        var url = candidate(base)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = candidate("\(base) \(number)")
            number += 1
        }
        return url
    }
}
