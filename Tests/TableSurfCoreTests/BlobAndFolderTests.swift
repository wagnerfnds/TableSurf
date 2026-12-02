import Foundation
import XCTest
@testable import TableSurfCore

final class BlobInspectorTests: XCTestCase {
    func testDetectaFormatosDeImagemPelaAssinatura() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D])
        XCTAssertEqual(BlobInspector.kind(of: png), .image(format: "PNG"))
        XCTAssertEqual(BlobInspector.imageFormat(of: Data([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10])), "JPEG")
        XCTAssertEqual(BlobInspector.imageFormat(of: Data("GIF89a\u{1}\u{0}".utf8)), "GIF")
        XCTAssertEqual(BlobInspector.imageFormat(of: Data("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ".utf8)), "WebP")
        XCTAssertEqual(BlobInspector.imageFormat(of: Data([0, 0, 0, 0x18] + Array("ftypheic".utf8))), "HEIC")
        XCTAssertNil(BlobInspector.imageFormat(of: Data([0x89, 0x50])))
    }

    func testClassificaPDFTextoEBinario() {
        XCTAssertEqual(BlobInspector.kind(of: Data("%PDF-1.7\n".utf8)), .pdf)
        XCTAssertEqual(BlobInspector.kind(of: Data("{\"a\": 1}\n".utf8)), .text)
        XCTAssertEqual(BlobInspector.kind(of: Data("olá, açúcar".utf8)), .text)
        XCTAssertEqual(BlobInspector.kind(of: Data([0x00, 0x01, 0x02, 0xFE])), .binary)
        XCTAssertEqual(BlobInspector.kind(of: Data()), .binary)
    }

    func testRotuloTrazFormatoETamanho() {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + Array(repeating: 0, count: 2040))
        XCTAssertTrue(BlobInspector.label(for: png).hasPrefix("PNG · "))
        XCTAssertTrue(BlobInspector.label(for: Data([0x00, 0xFF])).hasPrefix("BLOB · "))
    }

    func testHexDumpMostraOffsetHexEASCII() {
        let dump = BlobInspector.hexDump(Data("ABC".utf8) + Data([0x00]))
        XCTAssertEqual(dump, "00000000  41 42 43 00" + String(repeating: " ", count: 38) + " |ABC.|\n")
        let cut = BlobInspector.hexDump(Data(repeating: 0x41, count: 40), limit: 16)
        XCTAssertTrue(cut.hasSuffix("… 24 bytes restantes não mostrados\n"))
    }
}

final class ConnectionFolderTests: XCTestCase {
    /// JSON gravado antes das pastas existirem: sem `folders` nem `folderID`.
    func testWorkspaceAntigoDecodificaSemPastas() throws {
        let workspaceID = UUID()
        let connection = ConnectionConfig(name: "pg")
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(connection)) as! [String: Any]
        legacy.removeValue(forKey: "folderID")
        let json: [String: Any] = ["id": workspaceID.uuidString, "name": "Cliente", "connections": [legacy]]
        let data = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(Workspace.self, from: data)
        XCTAssertEqual(decoded.id, workspaceID)
        XCTAssertEqual(decoded.folders, [])
        XCTAssertNil(decoded.connections.first?.folderID)
        XCTAssertEqual(decoded.looseConnections.map(\.name), ["pg"])
    }

    func testPastasSobrevivemAoJSONEConexoesOrfasFicamSoltas() throws {
        let folder = ConnectionFolder(name: "Produção", isCollapsed: true)
        let inFolder = ConnectionConfig(name: "prod", folderID: folder.id)
        let orphan = ConnectionConfig(name: "orfã", folderID: UUID())
        let loose = ConnectionConfig(name: "solta")
        let workspace = Workspace(name: "Cliente", connections: [inFolder, orphan, loose], folders: [folder])

        let decoded = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
        XCTAssertEqual(decoded, workspace)
        XCTAssertEqual(decoded.connections(in: folder.id).map(\.name), ["prod"])
        XCTAssertEqual(decoded.looseConnections.map(\.name), ["orfã", "solta"])
    }
}

final class ColumnTypeTests: XCTestCase {
    func testSQLiteInformaTiposDeclaradosEDeExpressoes() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tablesurf-types-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let driver = SQLiteDriver(config: ConnectionConfig(engine: .sqlite, sqlitePath: url.path))
        try await driver.connect()
        _ = try await driver.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, nome VARCHAR(40), foto BLOB)")
        _ = try await driver.execute("INSERT INTO t (nome, foto) VALUES ('a', X'89504E47')")

        let result = try await driver.query("SELECT id, nome, foto, length(nome) AS n FROM t")
        XCTAssertEqual(result.columnTypes, ["integer", "varchar(40)", "blob", "integer"])
        XCTAssertEqual(result.type(ofColumn: 1), "varchar(40)")

        // Sem linhas: colunas e tipos declarados continuam vindo.
        let empty = try await driver.query("SELECT id, nome FROM t WHERE 0")
        XCTAssertEqual(empty.columns, ["id", "nome"])
        XCTAssertEqual(empty.columnTypes, ["integer", "varchar(40)"])
        await driver.disconnect()
    }
}
