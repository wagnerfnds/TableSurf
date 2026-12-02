import UIKit
import TableSurfCore

/// Base das células do grid: linhas finas de grade à direita e embaixo, desenhadas
/// como camadas — sem subviews extras por célula e sem `draw(_:)`; o compositor pinta,
/// a CPU não. `CGColor` não acompanha claro/escuro sozinho, daí a re-resolução no
/// layout e na troca de aparência.
class GridLinedCell: UICollectionViewCell {
    private let right = CALayer()
    private let bottom = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for line in [right, bottom] {
            line.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull(), "backgroundColor": NSNull()]
            contentView.layer.addSublayer(line)
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (cell: GridLinedCell, _) in
            cell.setNeedsLayout()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let scale = 1 / max(traitCollection.displayScale, 1)
        let color = UIColor.separator.resolvedColor(with: traitCollection).cgColor
        right.backgroundColor = color
        bottom.backgroundColor = color
        right.frame = CGRect(x: bounds.maxX - scale, y: 0, width: scale, height: bounds.height)
        bottom.frame = CGRect(x: 0, y: bounds.maxY - scale, width: bounds.width, height: scale)
    }
}

/// Célula de dados: um `UILabel` de uma linha só.
final class GridDataCell: GridLinedCell {
    static let reuseID = "data"

    let label = UILabel()
    /// Botão de seguir a FK, à direita (como o do DBeaver). Toque nele abre a tabela
    /// referenciada já filtrada; toque no resto da célula continua selecionando.
    private let linkButton = UIButton(type: .system)
    private var showsLink = false
    private var onLink: (() -> Void)?
    /// Miniatura de BLOB de imagem, à esquerda do rótulo.
    private let thumbnail = UIImageView()
    private var showsThumbnail = false
    /// Identifica o pedido de miniatura em curso: a célula pode ser reusada para outro
    /// valor antes da miniatura anterior ficar pronta.
    private var thumbnailRequest = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.adjustsFontForContentSizeCategory = false
        contentView.addSubview(label)
        var buttonConfig = UIButton.Configuration.plain()
        buttonConfig.image = UIImage(systemName: "arrow.up.forward.square")
        buttonConfig.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        buttonConfig.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 6)
        linkButton.configuration = buttonConfig
        linkButton.contentHorizontalAlignment = .trailing
        linkButton.tintColor = .tintColor
        linkButton.isHidden = true
        linkButton.accessibilityLabel = "Abrir registro referenciado"
        linkButton.addAction(UIAction { [weak self] _ in self?.onLink?() }, for: .touchUpInside)
        contentView.addSubview(linkButton)
        thumbnail.contentMode = .scaleAspectFill
        thumbnail.clipsToBounds = true
        thumbnail.layer.cornerRadius = 3
        thumbnail.layer.cornerCurve = .continuous
        thumbnail.backgroundColor = .tertiarySystemFill
        thumbnail.tintColor = .tertiaryLabel
        thumbnail.isHidden = true
        contentView.addSubview(thumbnail)
        isAccessibilityElement = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailRequest += 1
        thumbnail.image = nil
        onLink = nil
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let iconSize: CGFloat = showsLink ? 16 : 0
        let thumbSize = showsThumbnail ? max(16, bounds.height - 8) : 0
        thumbnail.frame = CGRect(x: 6, y: (bounds.height - thumbSize) / 2, width: thumbSize, height: thumbSize)
        label.frame = bounds.insetBy(dx: 8, dy: 0).inset(by: UIEdgeInsets(
            top: 0, left: showsThumbnail ? thumbSize + 4 : 0, bottom: 0, right: showsLink ? iconSize + 4 : 0
        ))
        // Área de toque maior que o desenho: o ícone é pequeno, o dedo não.
        let hitWidth: CGFloat = showsLink ? min(32, bounds.width / 2) : 0
        linkButton.frame = CGRect(x: bounds.maxX - hitWidth, y: 0, width: hitWidth, height: bounds.height)
    }

    func configure(
        value: SQLValue?,
        deferred: Bool,
        isLink: Bool,
        category: ColumnTypeCategory?,
        colorize: Bool,
        font: UIFont,
        italicFont: UIFont,
        background: UIColor,
        columnName: String,
        onLink: (() -> Void)? = nil
    ) {
        contentView.backgroundColor = background
        showsLink = isLink && onLink != nil && value != nil && value != .null && !deferred
        linkButton.isHidden = !showsLink
        self.onLink = showsLink ? onLink : nil
        showsThumbnail = false
        thumbnail.isHidden = true
        guard let value, !deferred else {
            label.text = "‹carregar›"
            label.font = italicFont
            label.textColor = .tertiaryLabel
            label.textAlignment = .left
            accessibilityLabel = "\(columnName): não carregado"
            setNeedsLayout()
            return
        }
        switch value {
        case .null:
            label.text = "NULL"
            label.font = italicFont
            label.textColor = .tertiaryLabel
            label.textAlignment = .left
        case .blob(let data):
            label.text = BlobInspector.label(for: data)
            label.font = italicFont
            label.textColor = .secondaryLabel
            label.textAlignment = .left
            if BlobInspector.imageFormat(of: data) != nil { showThumbnail(for: data) }
        case .truncated(_, _, true):
            label.text = value.display
            label.font = italicFont
            label.textColor = .secondaryLabel
            label.textAlignment = .left
        case .bool(let flag):
            label.text = flag ? "true" : "false"
            label.font = font
            label.textColor = flag ? .systemGreen : .systemOrange
            label.textAlignment = .left
        default:
            // Quebras de linha viram espaço: a célula tem uma linha só, e um "\n" no
            // começo deixaria a célula aparentemente vazia.
            let text = value.cellDisplay
            label.text = text.contains("\n") ? text.replacingOccurrences(of: "\n", with: " ⏎ ") : text
            label.font = font
            label.textColor = colorize
                ? GridPalette.valueColor(category ?? (value.isNumeric ? .number : nil)) ?? .label
                : .label
            label.textAlignment = value.isNumeric ? .right : .left
        }
        accessibilityLabel = "\(columnName): \(value == .null ? "nulo" : value.display)"
        if case .blob(let data) = value {
            accessibilityLabel = "\(columnName): \(BlobInspector.label(for: data))"
        }
        setNeedsLayout()
    }

    private static let thumbnailPixels = 96
    private static let placeholder = UIImage(systemName: "photo")

    private func showThumbnail(for data: Data) {
        showsThumbnail = true
        thumbnail.isHidden = false
        thumbnailRequest += 1
        let request = thumbnailRequest
        if let cached = BlobThumbnails.cached(data, maxPixel: Self.thumbnailPixels) {
            thumbnail.image = cached
            thumbnail.contentMode = .scaleAspectFill
            return
        }
        thumbnail.image = Self.placeholder
        thumbnail.contentMode = .center
        Task { @MainActor [weak self] in
            let image = await BlobThumbnails.thumbnail(data, maxPixel: Self.thumbnailPixels)
            guard let self, self.thumbnailRequest == request, let image else { return }
            self.thumbnail.image = image
            self.thumbnail.contentMode = .scaleAspectFill
        }
    }
}

/// Numeração das linhas (coluna pinada à esquerda).
final class GridIndexCell: GridLinedCell {
    static let reuseID = "index"

    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        label.textColor = .tertiaryLabel
        contentView.addSubview(label)
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        label.frame = bounds.insetBy(dx: 6, dy: 0)
    }

    func configure(number: Int, selected: Bool) {
        label.text = String(number)
        label.textColor = selected ? .tintColor : .tertiaryLabel
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: selected ? .semibold : .regular)
        contentView.backgroundColor = selected ? UIColor.tintColor.withAlphaComponent(0.12) : .secondarySystemBackground
    }
}

/// Cabeçalho de coluna: nome, tipo e indicador de ordenação.
final class GridHeaderCell: GridLinedCell {
    static let reuseID = "header"

    private let name = UILabel()
    private let type = UILabel()
    private let sortIcon = UIImageView()
    private let typeIcon = UIImageView()
    private let keyIcon = UIImageView(image: UIImage(systemName: "key.fill"))
    private let foreignKeyIcon = UIImageView(image: UIImage(systemName: "arrow.up.forward.square.fill"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = .secondarySystemBackground
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.lineBreakMode = .byTruncatingMiddle
        type.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        type.textColor = .tertiaryLabel
        type.lineBreakMode = .byTruncatingTail
        sortIcon.tintColor = .tintColor
        sortIcon.contentMode = .scaleAspectFit
        keyIcon.tintColor = .systemYellow
        foreignKeyIcon.tintColor = .systemOrange
        for icon in [typeIcon, keyIcon, foreignKeyIcon] {
            icon.contentMode = .scaleAspectFit
            icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
        }
        [name, type, sortIcon, typeIcon, keyIcon, foreignKeyIcon].forEach(contentView.addSubview)
        isAccessibilityElement = true
        accessibilityTraits = [.header, .button]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let bounds = contentView.bounds
        let sortWidth: CGFloat = sortIcon.image == nil ? 0 : 12
        // Ícones à esquerda do nome, na ordem do DBeaver: tipo, PK, FK.
        var left: CGFloat = 8
        for icon in [typeIcon, keyIcon, foreignKeyIcon] where !icon.isHidden {
            icon.frame = CGRect(x: left, y: 9, width: 13, height: 12)
            left += 16
        }
        let available = bounds.width - left - 8 - (sortWidth > 0 ? sortWidth + 4 : 0)
        name.frame = CGRect(x: left, y: 5, width: max(0, available), height: 20)
        type.frame = CGRect(x: 8, y: 24, width: max(0, bounds.width - 16), height: 14)
        sortIcon.frame = CGRect(x: bounds.maxX - 8 - sortWidth, y: 9, width: sortWidth, height: 12)
    }

    func configure(column: GridColumn, sort: Bool?, colorize: Bool) {
        name.text = column.name
        type.text = column.type
        type.isHidden = column.type == nil
        keyIcon.isHidden = !column.isPrimaryKey
        foreignKeyIcon.isHidden = column.foreignTable == nil
        let category = column.category
        typeIcon.image = category.flatMap(GridPalette.symbol).flatMap { UIImage(systemName: $0) }
        typeIcon.isHidden = typeIcon.image == nil
        typeIcon.tintColor = (colorize ? GridPalette.valueColor(category) : nil) ?? .secondaryLabel
        switch sort {
        case .some(true): sortIcon.image = UIImage(systemName: "chevron.up")
        case .some(false): sortIcon.image = UIImage(systemName: "chevron.down")
        case .none: sortIcon.image = nil
        }
        name.textColor = sort == nil ? .label : .tintColor
        var spoken = [column.name]
        if column.isPrimaryKey { spoken.append("chave primária") }
        if let target = column.foreignTable { spoken.append("chave estrangeira para \(target)") }
        accessibilityLabel = spoken.joined(separator: ", ")
        accessibilityValue = sort.map { $0 ? "ordem crescente" : "ordem decrescente" }
        accessibilityHint = "Toque para ordenar"
        setNeedsLayout()
    }

    func configureCorner(rowCount: Int) {
        name.text = nil
        type.text = nil
        sortIcon.image = nil
        typeIcon.isHidden = true
        keyIcon.isHidden = true
        foreignKeyIcon.isHidden = true
        isAccessibilityElement = false
    }
}

/// Cores e ícones por família de tipo, próximos do tema do DBeaver: números em azul
/// lavanda, datas em verde, JSON em âmbar; texto fica na cor normal.
enum GridPalette {
    static func valueColor(_ category: ColumnTypeCategory?) -> UIColor? {
        switch category {
        case .number: number
        case .temporal: temporal
        case .json: json
        default: nil
        }
    }

    /// Ícone de tipo no cabeçalho ("123", "A-Z", relógio…).
    static func symbol(_ category: ColumnTypeCategory) -> String? {
        switch category {
        case .number: "number"
        case .text: "textformat"
        case .temporal: "clock"
        case .boolean: "checkmark.square"
        case .binary: "doc"
        case .json: "curlybraces"
        case .other: nil
        }
    }

    private static let number = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.66, green: 0.66, blue: 1.0, alpha: 1)
            : UIColor(red: 0.16, green: 0.22, blue: 0.78, alpha: 1)
    }
    private static let temporal = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.45, green: 0.78, blue: 0.36, alpha: 1)
            : UIColor(red: 0.10, green: 0.50, blue: 0.14, alpha: 1)
    }
    private static let json = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.90, green: 0.70, blue: 0.40, alpha: 1)
            : UIColor(red: 0.62, green: 0.38, blue: 0.04, alpha: 1)
    }
}
