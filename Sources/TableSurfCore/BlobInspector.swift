import Foundation

/// O que um BLOB contém, decidido pelos primeiros bytes (assinatura do formato) — o tipo
/// da coluna não diz nada útil: `bytea`/`blob` guardam de foto a protobuf.
public enum BlobKind: Equatable, Sendable {
    /// Imagem que o sistema sabe decodificar. `format` é o nome curto ("PNG", "JPEG"…).
    case image(format: String)
    case pdf
    /// Bytes que são UTF-8 válido e legível (JSON gravado como blob, texto…).
    case text
    case binary

    public var isImage: Bool {
        if case .image = self { return true }
        return false
    }
}

public enum BlobInspector {
    public static func kind(of data: Data) -> BlobKind {
        if let format = imageFormat(of: data) { return .image(format: format) }
        if data.starts(with: [0x25, 0x50, 0x44, 0x46]) { return .pdf } // %PDF
        if looksLikeText(data) { return .text }
        return .binary
    }

    /// Nome do formato de imagem, ou `nil` se os bytes não começam com uma assinatura
    /// de imagem conhecida.
    public static func imageFormat(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        func has(_ signature: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + signature.count
                && Array(bytes[offset..<offset + signature.count]) == signature
        }
        if has([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "PNG" }
        if has([0xFF, 0xD8, 0xFF]) { return "JPEG" }
        if has(Array("GIF87a".utf8)) || has(Array("GIF89a".utf8)) { return "GIF" }
        if has(Array("RIFF".utf8)), has(Array("WEBP".utf8), at: 8) { return "WebP" }
        if has(Array("ftyp".utf8), at: 4), bytes.count >= 12 {
            let brand = String(decoding: bytes[8..<12], as: UTF8.self)
            if ["heic", "heix", "hevc", "hevx", "heim", "heis", "mif1", "msf1"].contains(brand) { return "HEIC" }
            if ["avif", "avis"].contains(brand) { return "AVIF" }
        }
        if has([0x49, 0x49, 0x2A, 0x00]) || has([0x4D, 0x4D, 0x00, 0x2A]) { return "TIFF" }
        if has([0x42, 0x4D]), data.count > 26 { return "BMP" }
        if has([0x00, 0x00, 0x01, 0x00]), data.count > 22 { return "ICO" }
        return nil
    }

    /// Rótulo curto para célula/detalhe: "PNG · 24 KB", "PDF · 1,2 MB", "BLOB · 16 B".
    public static func label(for data: Data) -> String {
        let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        switch kind(of: data) {
        case .image(let format): return "\(format) · \(size)"
        case .pdf: return "PDF · \(size)"
        case .text: return "Texto · \(size)"
        case .binary: return "BLOB · \(size)"
        }
    }

    /// Conteúdo como texto, quando os bytes são UTF-8 legível.
    public static func text(of data: Data) -> String? {
        guard looksLikeText(data) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Hex dump clássico (offset, 16 bytes em hex, ASCII), cortado em `limit` bytes.
    public static func hexDump(_ data: Data, limit: Int = 64 * 1024) -> String {
        let digits = Array("0123456789abcdef")
        let slice = data.prefix(limit)
        var out = ""
        out.reserveCapacity((slice.count / 16 + 1) * 78)
        var offset = 0
        let bytes = [UInt8](slice)
        while offset < bytes.count {
            let line = bytes[offset..<min(offset + 16, bytes.count)]
            out += String(format: "%08x  ", offset)
            for index in 0..<16 {
                if index < line.count {
                    let byte = line[line.startIndex + index]
                    out.append(digits[Int(byte >> 4)])
                    out.append(digits[Int(byte & 0x0F)])
                    out += " "
                } else {
                    out += "   "
                }
                if index == 7 { out += " " }
            }
            out += " |"
            for byte in line {
                out.append((0x20..<0x7F).contains(byte) ? Character(UnicodeScalar(byte)) : ".")
            }
            out += "|\n"
            offset += 16
        }
        if data.count > limit {
            out += "… \(data.count - limit) bytes restantes não mostrados\n"
        }
        return out
    }

    /// UTF-8 válido e sem caracteres de controle (fora tab/quebras) nos primeiros 4 KB.
    private static func looksLikeText(_ data: Data) -> Bool {
        guard !data.isEmpty else { return false }
        let head = data.prefix(4096)
        // Um caractere multibyte pode ter sido cortado no fim da amostra: tolera até 3 bytes.
        var decoded: String?
        for trim in 0...min(3, head.count - 1) {
            if let string = String(data: head.dropLast(trim), encoding: .utf8) {
                decoded = string
                break
            }
        }
        guard let decoded else { return false }
        return !decoded.unicodeScalars.contains { scalar in
            scalar.value < 0x20 && scalar != "\n" && scalar != "\r" && scalar != "\t"
        }
    }
}
