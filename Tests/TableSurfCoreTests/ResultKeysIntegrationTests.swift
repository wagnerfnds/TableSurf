import Foundation
import XCTest
@testable import TableSurfCore

/// Chaves (PK/FK) das colunas de um resultado contra servidores reais. Desligado por
/// padrão; ligue com, por exemplo:
///
///     TABLESURF_PG_HOST=localhost TABLESURF_PG_PASSWORD=… \
///     TABLESURF_MYSQL_HOST=localhost TABLESURF_MYSQL_PASSWORD=… TABLESURF_MYSQL_DATABASE=tsit \
///     swift test --filter ResultKeysIntegration
final class ResultKeysIntegrationTests: XCTestCase {
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    func testPostgresSegueAliasEJoin() async throws {
        let host = env["TABLESURF_PG_HOST"]
        try XCTSkipIf(host == nil, "defina TABLESURF_PG_HOST para rodar o teste de integração")
        let driver = PostgresDriver(config: ConnectionConfig(
            engine: .postgres, host: host ?? "localhost", port: Int(env["TABLESURF_PG_PORT"] ?? "") ?? 5432,
            username: env["TABLESURF_PG_USER"] ?? "postgres", password: env["TABLESURF_PG_PASSWORD"] ?? "",
            database: env["TABLESURF_PG_DATABASE"] ?? "postgres"
        ))
        try await driver.connect()
        for sql in [
            "DROP TABLE IF EXISTS rk_pedido, rk_filial",
            "CREATE TABLE rk_filial (cd_filial int PRIMARY KEY, nome text)",
            "CREATE TABLE rk_pedido (nr_pedido int PRIMARY KEY, cd_filial int REFERENCES rk_filial(cd_filial), criado_em timestamptz DEFAULT now())",
            "INSERT INTO rk_filial VALUES (1, 'Matriz')",
            "INSERT INTO rk_pedido (nr_pedido, cd_filial) VALUES (516542, 1)",
        ] {
            _ = try await driver.execute(sql)
        }
        let result = try await driver.query("""
            SELECT p.nr_pedido, p.cd_filial AS filial, f.nome, now() AS agora
            FROM rk_pedido p JOIN rk_filial f USING (cd_filial)
            """)
        XCTAssertNil(result.columnOrigins?[3] ?? nil)
        let keys = try await SchemaMetadata.resultKeys(driver: driver, origins: try XCTUnwrap(result.columnOrigins))
        XCTAssertEqual(keys[0]?.isPrimaryKey, true)
        XCTAssertEqual(keys[1]?.foreignKey?.referencedTable, "rk_filial")
        XCTAssertEqual(keys[1]?.foreignKey?.referencedColumns, ["cd_filial"])
        XCTAssertNil(keys[2])
        XCTAssertNil(keys[3])
        XCTAssertEqual(ColumnTypeCategory(typeName: result.type(ofColumn: 0)), .number)
        _ = try await driver.execute("DROP TABLE rk_pedido, rk_filial")
        await driver.disconnect()
    }

    func testMySQLSegueAliasEJoin() async throws {
        let host = env["TABLESURF_MYSQL_HOST"]
        try XCTSkipIf(host == nil, "defina TABLESURF_MYSQL_HOST para rodar o teste de integração")
        let driver = MySQLDriver(config: ConnectionConfig(
            engine: .mysql, host: host ?? "localhost", port: Int(env["TABLESURF_MYSQL_PORT"] ?? "") ?? 3306,
            username: env["TABLESURF_MYSQL_USER"] ?? "root", password: env["TABLESURF_MYSQL_PASSWORD"] ?? "",
            database: env["TABLESURF_MYSQL_DATABASE"] ?? "test"
        ))
        try await driver.connect()
        for sql in [
            "DROP TABLE IF EXISTS rk_pedido",
            "DROP TABLE IF EXISTS rk_filial",
            "CREATE TABLE rk_filial (cd_filial int PRIMARY KEY, nome varchar(40))",
            "CREATE TABLE rk_pedido (nr_pedido int PRIMARY KEY, cd_filial int, criado_em datetime, FOREIGN KEY (cd_filial) REFERENCES rk_filial(cd_filial))",
            "INSERT INTO rk_filial VALUES (1, 'Matriz')",
            "INSERT INTO rk_pedido VALUES (516542, 1, NOW())",
        ] {
            _ = try await driver.execute(sql)
        }
        let result = try await driver.query("""
            SELECT p.nr_pedido, p.cd_filial AS filial, f.nome, p.criado_em, NOW() AS agora
            FROM rk_pedido p JOIN rk_filial f ON f.cd_filial = p.cd_filial
            """)
        let keys = try await SchemaMetadata.resultKeys(driver: driver, origins: try XCTUnwrap(result.columnOrigins))
        XCTAssertEqual(keys[0]?.isPrimaryKey, true)
        XCTAssertEqual(keys[1]?.foreignKey?.referencedTable, "rk_filial")
        XCTAssertEqual(keys[1]?.foreignKey?.referencedColumns, ["cd_filial"])
        XCTAssertNil(keys[2])
        XCTAssertNil(keys[4])
        XCTAssertEqual(ColumnTypeCategory(typeName: result.type(ofColumn: 3)), .temporal)
        _ = try await driver.execute("DROP TABLE rk_pedido")
        _ = try await driver.execute("DROP TABLE rk_filial")
        await driver.disconnect()
    }
}
