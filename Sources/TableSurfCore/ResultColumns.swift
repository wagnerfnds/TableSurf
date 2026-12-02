import Foundation

/// O que se sabe de uma coluna de resultado que veio direto de uma tabela: se é chave
/// primária lá e, se for FK de coluna única, para onde aponta.
public struct ResultColumnKey: Sendable, Equatable {
    public var isPrimaryKey: Bool
    public var foreignKey: ForeignKey?

    public init(isPrimaryKey: Bool = false, foreignKey: ForeignKey? = nil) {
        self.isPrimaryKey = isPrimaryKey
        self.foreignKey = foreignKey
    }
}

extension SchemaMetadata {
    /// Chaves das colunas de um resultado, pelo índice da coluna. Uma consulta de
    /// catálogo para o resultado inteiro (no SQLite, duas por tabela envolvida).
    /// Só entram FKs de coluna única para tabelas do banco atual — as que dá para abrir.
    public static func resultKeys(driver: any DatabaseDriver, origins: [ColumnOrigin?]) async throws -> [Int: ResultColumnKey] {
        guard origins.contains(where: { $0 != nil }) else { return [:] }
        switch driver.engine {
        case .postgres: return try await postgresResultKeys(driver: driver, origins: origins)
        case .mysql: return try await mysqlResultKeys(driver: driver, origins: origins)
        case .sqlite: return try await sqliteResultKeys(driver: driver, origins: origins)
        }
    }

    // MARK: Postgres

    private static func postgresResultKeys(driver: any DatabaseDriver, origins: [ColumnOrigin?]) async throws -> [Int: ResultColumnKey] {
        var wanted: [Int: (oid: UInt32, attribute: Int16)] = [:]
        for (index, origin) in origins.enumerated() {
            if case .postgres(let oid, let attribute) = origin { wanted[index] = (oid, attribute) }
        }
        let oids = Set(wanted.values.map(\.oid))
        guard !oids.isEmpty else { return [:] }
        // PKs e FKs das tabelas de origem, uma linha por coluna da constraint. Para PK
        // `confkey` é nulo e o unnest devolve NULL na coluna referenciada.
        let result = try await driver.query("""
            SELECT c.conrelid::int8, k.attnum, c.contype::text, cardinality(c.conkey),
                   c.conname, c.conrelid::regclass::text, a.attname,
                   CASE WHEN c.contype = 'f' THEN c.confrelid::regclass::text END, ra.attname
            FROM pg_catalog.pg_constraint c
            CROSS JOIN LATERAL unnest(c.conkey, c.confkey) AS k(attnum, refattnum)
            JOIN pg_catalog.pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.attnum
            LEFT JOIN pg_catalog.pg_attribute ra ON ra.attrelid = c.confrelid AND ra.attnum = k.refattnum
            WHERE c.contype IN ('p', 'f') AND c.conrelid IN (\(oids.sorted().map(String.init).joined(separator: ", ")))
            """)
        var keys: [String: ResultColumnKey] = [:]
        for row in result.rows {
            let id = "\(text(row, 0))/\(text(row, 1))"
            var key = keys[id] ?? ResultColumnKey()
            if text(row, 2) == "p" {
                key.isPrimaryKey = true
            } else if text(row, 3) == "1", key.foreignKey == nil, !text(row, 7).isEmpty {
                key.foreignKey = ForeignKey(
                    name: text(row, 4), table: unquoteRegclass(text(row, 5)), columns: [text(row, 6)],
                    referencedTable: unquoteRegclass(text(row, 7)), referencedColumns: [text(row, 8)],
                    onUpdate: "", onDelete: ""
                )
            }
            keys[id] = key
        }
        return wanted.compactMapValues { keys["\($0.oid)/\($0.attribute)"] }
    }

    // MARK: MySQL

    private static func mysqlResultKeys(driver: any DatabaseDriver, origins: [ColumnOrigin?]) async throws -> [Int: ResultColumnKey] {
        let tables = Set(origins.compactMap { origin -> String? in
            if case .named(_, let table, _) = origin { return table }
            return nil
        })
        guard !tables.isEmpty else { return [:] }
        let list = tables.sorted().map { "'\(escape($0))'" }.joined(separator: ", ")
        let result = try await driver.query("""
            SELECT k.TABLE_SCHEMA, k.TABLE_NAME, k.COLUMN_NAME, k.CONSTRAINT_NAME,
                   k.REFERENCED_TABLE_SCHEMA, k.REFERENCED_TABLE_NAME, k.REFERENCED_COLUMN_NAME
            FROM information_schema.KEY_COLUMN_USAGE k
            WHERE k.TABLE_SCHEMA = DATABASE() AND k.TABLE_NAME IN (\(list))
              AND (k.CONSTRAINT_NAME = 'PRIMARY' OR k.REFERENCED_TABLE_NAME IS NOT NULL)
            """)
        // Quantas colunas cada constraint tem: FK composta não vira link.
        var sizes: [String: Int] = [:]
        for row in result.rows { sizes["\(text(row, 1))/\(text(row, 3))", default: 0] += 1 }
        var keys: [String: ResultColumnKey] = [:]
        var schema = ""
        for row in result.rows {
            schema = text(row, 0)
            let id = "\(text(row, 1))/\(text(row, 2))"
            var key = keys[id] ?? ResultColumnKey()
            if text(row, 3) == "PRIMARY" {
                key.isPrimaryKey = true
            } else if sizes["\(text(row, 1))/\(text(row, 3))"] == 1, key.foreignKey == nil, text(row, 4) == text(row, 0) {
                key.foreignKey = ForeignKey(
                    name: text(row, 3), table: text(row, 1), columns: [text(row, 2)],
                    referencedTable: text(row, 5), referencedColumns: [text(row, 6)],
                    onUpdate: "", onDelete: ""
                )
            }
            keys[id] = key
        }
        var found: [Int: ResultColumnKey] = [:]
        for (index, origin) in origins.enumerated() {
            guard case .named(let originSchema, let table, let column) = origin else { continue }
            // Coluna de outro banco (`outro_db.tabela`) tem o mesmo nome de tabela mas não é esta.
            if let originSchema, !schema.isEmpty, originSchema != schema { continue }
            if let key = keys["\(table)/\(column)"] { found[index] = key }
        }
        return found
    }

    // MARK: SQLite

    private static func sqliteResultKeys(driver: any DatabaseDriver, origins: [ColumnOrigin?]) async throws -> [Int: ResultColumnKey] {
        var byTable: [String: [String: ResultColumnKey]] = [:]
        var found: [Int: ResultColumnKey] = [:]
        for (index, origin) in origins.enumerated() {
            guard case .named(_, let table, let column) = origin else { continue }
            let tableKey = table.lowercased()
            if byTable[tableKey] == nil {
                var keys: [String: ResultColumnKey] = [:]
                for column in try await driver.columns(table: table) where column.isPrimaryKey {
                    keys[column.name.lowercased(), default: ResultColumnKey()].isPrimaryKey = true
                }
                for key in try await foreignKeys(driver: driver, table: table) where key.isSingleColumn {
                    keys[key.columns[0].lowercased(), default: ResultColumnKey()].foreignKey = key
                }
                byTable[tableKey] = keys
            }
            if let key = byTable[tableKey]?[column.lowercased()] { found[index] = key }
        }
        return found
    }

    // MARK: Utilidades

    private static func unquoteRegclass(_ name: String) -> String {
        let bare = name.split(separator: ".").last.map(String.init) ?? name
        guard bare.hasPrefix("\""), bare.hasSuffix("\""), bare.count >= 2 else { return bare }
        return String(bare.dropFirst().dropLast()).replacingOccurrences(of: "\"\"", with: "\"")
    }
}

/// Família de um tipo de coluna, para colorir valores como o DBeaver: números de uma
/// cor, datas de outra, texto neutro.
public enum ColumnTypeCategory: Sendable, Equatable {
    case number
    case text
    case temporal
    case boolean
    case binary
    case json
    case other

    /// Classifica o nome do tipo como os drivers o descrevem ("int8", "varchar(80)",
    /// "decimal unsigned", "timestamptz", "DATETIME" no SQLite…). `nil` sem tipo.
    public init?(typeName: String?) {
        guard let typeName else { return nil }
        let lowered = typeName.lowercased().trimmingCharacters(in: .whitespaces)
        guard !lowered.isEmpty else { return nil }
        let base = lowered.split(separator: "(").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? lowered
        let word = base.split(separator: " ").first.map(String.init) ?? base
        // Ordem importa: "interval" começa com "int", "point" contém "int".
        if word.hasPrefix("date") || word.hasPrefix("time") || word.hasPrefix("interval") || word == "smalldatetime" {
            self = .temporal
        } else if word == "bool" || word == "boolean" || lowered == "bit(1)" {
            self = .boolean
        } else if base.contains("blob") || word == "bytea" || word.hasSuffix("binary") || word == "image" {
            self = .binary
        } else if word.hasPrefix("json") {
            self = .json
        } else if word == "year" || word == "oid" || word == "money" || word == "bit"
                    || word.hasPrefix("int") || (word.hasSuffix("int") && !word.hasSuffix("point")) || word.hasSuffix("serial")
                    || ["integer", "decimal", "dec", "numeric", "number", "real", "float", "double"].contains(where: { word.hasPrefix($0) }) {
            self = .number
        } else if base.contains("char") || base.contains("text") || base.contains("clob") || base.contains("string")
                    || ["uuid", "enum", "set", "name", "xml", "citext"].contains(word) {
            self = .text
        } else {
            self = .other
        }
    }
}
