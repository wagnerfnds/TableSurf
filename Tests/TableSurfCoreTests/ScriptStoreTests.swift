import Foundation
import XCTest
@testable import TableSurfCore

final class ScriptStoreTests: XCTestCase {
    private var root: URL!
    private var store: ScriptStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("tablesurf-scripts-\(UUID().uuidString)")
        store = ScriptStore(root: root)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testArvoreTemPastasPrimeiroEOrdemNatural() throws {
        try store.createScript(named: "GLP-1381")
        try store.createScript(named: "GLP-1317")
        try store.createScript(named: "Calculo 10")
        try store.createScript(named: "Calculo 2")
        let folder = try store.createFolder(named: "Financeiro")
        try store.createScript(named: "DRE SQL", in: folder, contents: "SELECT 1;")
        // Arquivos que não são .sql e ocultos ficam fora.
        try Data().write(to: root.appending(path: "notas.txt"))
        try Data().write(to: root.appending(path: ".oculto.sql"))

        let tree = store.tree()
        XCTAssertEqual(tree.children?.map(\.name), ["Financeiro", "Calculo 2", "Calculo 10", "GLP-1317", "GLP-1381"])
        XCTAssertEqual(tree.children?.first?.children?.map(\.name), ["DRE SQL"])
        XCTAssertEqual(tree.scriptCount, 5)
        XCTAssertEqual(tree.allScripts.first?.name, "DRE SQL")
    }

    func testCriarNumeraNomesRepetidosESanitiza() throws {
        let first = try store.createScript(named: "Custos")
        let second = try store.createScript(named: "Custos.sql")
        let odd = try store.createScript(named: "  ../a/b: c  ")
        XCTAssertEqual(first.lastPathComponent, "Custos.sql")
        XCTAssertEqual(second.lastPathComponent, "Custos 2.sql")
        XCTAssertEqual(odd.lastPathComponent, "-a-b- c.sql")
        XCTAssertThrowsError(try store.createScript(named: "   "))
    }

    func testLerEscreverRenomearDuplicarExcluir() throws {
        let url = try store.createScript(named: "Estoque", contents: "SELECT * FROM estoque;")
        XCTAssertEqual(try store.read(url), "SELECT * FROM estoque;")
        try store.write("SELECT 2;", to: url)
        XCTAssertEqual(try store.read(url), "SELECT 2;")

        let renamed = try store.rename(url, to: "Estoque disponível")
        XCTAssertEqual(renamed.lastPathComponent, "Estoque disponível.sql")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        try store.createScript(named: "Outro")
        XCTAssertThrowsError(try store.rename(renamed, to: "Outro")) { error in
            XCTAssertEqual(error.localizedDescription, "Já existe “Outro.sql” nesta pasta.")
        }

        let copy = try store.duplicate(renamed)
        XCTAssertEqual(copy.lastPathComponent, "Estoque disponível cópia.sql")
        XCTAssertEqual(try store.read(copy), "SELECT 2;")

        try store.delete(copy)
        XCTAssertEqual(store.tree().scriptCount, 2)
    }

    func testMoverEntrePastasSemEntrarEmSiMesma() throws {
        let a = try store.createFolder(named: "A")
        let b = try store.createFolder(named: "B", in: a)
        let script = try store.createScript(named: "x")

        let moved = try store.move(script, to: b)
        XCTAssertEqual(moved.deletingLastPathComponent().lastPathComponent, "B")
        let back = try store.move(moved, to: nil)
        XCTAssertEqual(back.deletingLastPathComponent().standardizedFileURL.path, root.standardizedFileURL.path)

        XCTAssertThrowsError(try store.move(a, to: b))
        XCTAssertThrowsError(try store.move(a, to: a))
    }

    func testLeScriptEmWindows1252() throws {
        let url = root.appending(path: "legado.sql")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "SELECT 'Ação';".data(using: .windowsCP1252)!.write(to: url)
        XCTAssertEqual(try store.read(url), "SELECT 'Ação';")
    }

    func testConsultasSalvasViramScriptsNumaPasta() throws {
        let urls = try store.importSavedQueries([
            SavedQuery(title: "Vendas do mês", sql: "SELECT 1"),
            SavedQuery(title: "Vendas do mês", sql: "SELECT 2"),
            SavedQuery(title: "", sql: "SELECT 3"),
        ])
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Vendas do mês.sql", "Vendas do mês 2.sql", "Consulta.sql"])
        let folder = store.tree().children?.first
        XCTAssertEqual(folder?.name, "Consultas salvas")
        XCTAssertEqual(try store.read(urls[1]), "SELECT 2")
        XCTAssertEqual(try store.importSavedQueries([]), [])
    }

    func testImportaArquivosDeFora() throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("fora-\(UUID().uuidString).sql")
        try "SELECT 42;".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        let folder = try store.createFolder(named: "DBeaver")
        let imported = try store.importFiles([outside, outside], into: folder)
        XCTAssertEqual(imported.count, 2)
        XCTAssertNotEqual(imported[0], imported[1])
        XCTAssertEqual(try store.read(imported[1]), "SELECT 42;")
    }
}
