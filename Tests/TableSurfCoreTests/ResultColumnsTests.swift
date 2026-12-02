import Foundation
import XCTest
@testable import TableSurfCore

/// Origem das colunas de um resultado e as chaves descobertas a partir dela (SQLite real),
/// mais a classificação de tipos usada para colorir o grid.
final class ResultColumnsTests: XCTestCase {
    private func makeDriver() async throws -> SQLiteDriver {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("tablesurf-result-\(UUID().uuidString).sqlite")
        let driver = SQLiteDriver(config: ConnectionConfig(engine: .sqlite, sqlitePath: url.path))
        try await driver.connect()
        for sql in [
            "CREATE TABLE filial (cd_filial INTEGER PRIMARY KEY, nome TEXT)",
            "CREATE TABLE pedido (nr_pedido INTEGER PRIMARY KEY, cd_filial INTEGER REFERENCES filial(cd_filial), criado_em DATETIME)",
            "INSERT INTO filial VALUES (1, 'Matriz')",
            "INSERT INTO pedido VALUES (516542, 1, '2026-12-01 10:00:00')",
        ] {
            _ = try await driver.execute(sql)
        }
        return driver
    }

    func testOrigemSobreviveAoAliasEExpressaoNaoTemOrigem() async throws {
        let driver = try await makeDriver()
        let result = try await driver.query("SELECT p.cd_filial AS filial, p.nr_pedido + 1 AS proximo FROM pedido p")
        XCTAssertEqual(result.columns, ["filial", "proximo"])
        XCTAssertEqual(result.columnOrigins?[0], .named(schema: nil, table: "pedido", column: "cd_filial"))
        XCTAssertNil(result.columnOrigins?[1] ?? nil)
        await driver.disconnect()
    }

    func testChavesDoResultadoComJoin() async throws {
        let driver = try await makeDriver()
        let result = try await driver.query("""
            SELECT p.nr_pedido, p.cd_filial, f.nome, count(*) AS n
            FROM pedido p JOIN filial f ON f.cd_filial = p.cd_filial GROUP BY 1, 2, 3
            """)
        let keys = try await SchemaMetadata.resultKeys(driver: driver, origins: try XCTUnwrap(result.columnOrigins))
        XCTAssertEqual(keys[0]?.isPrimaryKey, true)
        XCTAssertNil(keys[0]?.foreignKey)
        XCTAssertEqual(keys[1]?.foreignKey?.referencedTable, "filial")
        XCTAssertEqual(keys[1]?.foreignKey?.referencedColumns, ["cd_filial"])
        XCTAssertNil(keys[2])
        XCTAssertNil(keys[3])
        await driver.disconnect()
    }

    func testStreamingTambemTrazOrigens() async throws {
        let driver = try await makeDriver()
        final class Box: @unchecked Sendable { var origins: [ColumnOrigin?]? }
        let box = Box()
        try await driver.streamQuery("SELECT cd_filial FROM pedido", batchSize: 10) { batch in
            box.origins = batch.columnOrigins
        }
        XCTAssertEqual(box.origins, [.named(schema: nil, table: "pedido", column: "cd_filial")])
        await driver.disconnect()
    }

    func testCategoriaDosTipos() {
        let cases: [(String?, ColumnTypeCategory?)] = [
            ("int8", .number), ("integer", .number), ("bigint unsigned", .number), ("numeric(10,2)", .number),
            ("decimal", .number), ("double precision", .number), ("float4", .number), ("smallint", .number),
            ("bigserial", .number), ("tinyint", .number),
            ("timestamptz", .temporal), ("DATETIME", .temporal), ("date", .temporal), ("time", .temporal),
            ("interval", .temporal),
            ("varchar(80)", .text), ("character varying", .text), ("text", .text), ("char(1)", .text),
            ("uuid", .text), ("enum", .text),
            ("bool", .boolean), ("boolean", .boolean),
            ("bytea", .binary), ("longblob", .binary), ("varbinary", .binary),
            ("jsonb", .json), ("json", .json),
            ("point", .other), ("oid 16385", .number),
            (nil, nil), ("", nil),
        ]
        for (type, expected) in cases {
            XCTAssertEqual(ColumnTypeCategory(typeName: type), expected, "tipo \(type ?? "nil")")
        }
    }
}
