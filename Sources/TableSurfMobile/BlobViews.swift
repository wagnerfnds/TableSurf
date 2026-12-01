import SwiftUI
import UIKit
import ImageIO
import Photos
import TableSurfCore

// MARK: - Miniaturas

/// Miniaturas de BLOBs de imagem, geradas fora da main thread com o ImageIO (decodifica
/// direto no tamanho pedido — uma foto de 12 MP não vira 48 MB de bitmap para uma célula
/// de 26 px) e guardadas num cache que o sistema esvazia sob pressão de memória.
enum BlobThumbnails {
    /// `NSCache` é thread-safe por contrato; o Swift só não tem como saber.
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 400
        return cache
    }()

    /// Chave barata e estável: tamanho + hash do começo e do fim dos bytes. Hashear o
    /// BLOB inteiro a cada célula exibida custaria mais que decodificar a miniatura.
    private static func key(for data: Data, maxPixel: Int) -> NSString {
        var hasher = Hasher()
        hasher.combine(data.count)
        hasher.combine(data.prefix(512))
        hasher.combine(data.suffix(512))
        return "\(hasher.finalize())-\(maxPixel)" as NSString
    }

    static func cached(_ data: Data, maxPixel: Int) -> UIImage? {
        cache.object(forKey: key(for: data, maxPixel: maxPixel))
    }

    static func thumbnail(_ data: Data, maxPixel: Int) async -> UIImage? {
        let key = key(for: data, maxPixel: maxPixel)
        if let hit = cache.object(forKey: key) { return hit }
        let image = await Task.detached(priority: .userInitiated) {
            render(data, maxPixel: maxPixel)
        }.value
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    nonisolated static func render(_ data: Data, maxPixel: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Dimensões em pixels, lidas do cabeçalho (sem decodificar a imagem).
    static func pixelSize(_ data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        // Orientações 5–8 giram 90°: largura e altura trocam na exibição.
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }
}

extension BlobKind {
    var systemImage: String {
        switch self {
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .text: "doc.plaintext"
        case .binary: "shippingbox"
        }
    }
}

// MARK: - Apresentação

/// Conteúdo de um BLOB aberto em tela cheia: imagem com zoom, ou texto/hex.
struct BlobPreviewTarget: Identifiable {
    let id = UUID()
    var title: String
    var data: Data
    var kind: BlobKind { BlobInspector.kind(of: data) }
}

extension View {
    /// Imagem em tela cheia (fundo preto, zoom); o resto numa folha com texto ou hex.
    func blobPreview(_ target: Binding<BlobPreviewTarget?>) -> some View {
        fullScreenCover(item: Binding(
            get: { target.wrappedValue?.kind.isImage == true ? target.wrappedValue : nil },
            set: { if $0 == nil { target.wrappedValue = nil } }
        )) { item in
            BlobImageViewer(title: item.title, data: item.data)
        }
        .sheet(item: Binding(
            get: { target.wrappedValue?.kind.isImage == false ? target.wrappedValue : nil },
            set: { if $0 == nil { target.wrappedValue = nil } }
        )) { item in
            NavigationStack {
                BlobBytesViewer(title: item.title, data: item.data)
            }
        }
    }
}

// MARK: - Campo no detalhe da linha

/// BLOB num formulário de linha: imagem vira prévia tocável, o resto vira um selo com
/// formato e tamanho e um botão para ver o conteúdo.
struct BlobFieldView: View {
    let title: String
    let data: Data
    @State private var preview: BlobPreviewTarget?
    @State private var thumbnail: UIImage?
    @State private var dimensions: CGSize?

    var body: some View {
        let kind = BlobInspector.kind(of: data)
        Group {
            if kind.isImage {
                Button {
                    preview = BlobPreviewTarget(title: title, data: data)
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        ZStack {
                            if let thumbnail {
                                Image(uiImage: thumbnail)
                                    .resizable()
                                    .scaledToFit()
                            } else {
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color(uiColor: .tertiarySystemFill))
                                    .frame(height: 120)
                                    .overlay { ProgressView() }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: 220, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        Chip(text: caption, systemImage: kind.systemImage)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Imagem \(caption). Toque para ampliar")
                .task(id: data.count) {
                    dimensions = BlobThumbnails.pixelSize(data)
                    thumbnail = await BlobThumbnails.thumbnail(data, maxPixel: 720)
                }
            } else {
                HStack {
                    Chip(text: BlobInspector.label(for: data), systemImage: kind.systemImage)
                    Spacer(minLength: 8)
                    Button {
                        preview = BlobPreviewTarget(title: title, data: data)
                    } label: {
                        Label(kind == .text ? "Ver texto" : "Ver bytes", systemImage: "eye")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .blobPreview($preview)
    }

    private var caption: String {
        guard let dimensions else { return BlobInspector.label(for: data) }
        return "\(BlobInspector.label(for: data)) · \(Int(dimensions.width))×\(Int(dimensions.height))"
    }
}

// MARK: - Imagem em tela cheia

struct BlobImageViewer: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let data: Data

    @State private var image: UIImage?
    @State private var failed = false
    @State private var saveState: SaveState = .idle

    private enum SaveState: Equatable { case idle, saving, saved, failed(String) }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    ZoomableImageView(image: image).ignoresSafeArea()
                } else if failed {
                    ContentUnavailableView(
                        "Não foi possível abrir a imagem",
                        systemImage: "photo.badge.exclamationmark",
                        description: Text(BlobInspector.label(for: data))
                    )
                    .foregroundStyle(.white)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
            .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let image {
                        ShareLink(
                            item: Image(uiImage: image),
                            preview: SharePreview(title, image: Image(uiImage: image))
                        ) {
                            Label("Compartilhar", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            UIPasteboard.general.image = image
                            Haptics.success()
                        } label: { Label("Copiar", systemImage: "doc.on.doc") }
                    }
                    Spacer()
                    Text(saveMessage ?? caption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        Task { await saveToPhotos() }
                    } label: {
                        Label("Salvar em Fotos", systemImage: saveState == .saved ? "checkmark" : "square.and.arrow.down")
                    }
                    .disabled(image == nil || saveState == .saving || saveState == .saved)
                }
            }
        }
        .task {
            // Limite de 4096 px no lado maior: dá zoom de sobra no iPad sem alocar o
            // bitmap inteiro de uma foto enorme.
            let loaded = await Task.detached(priority: .userInitiated) { [data] in
                BlobThumbnails.render(data, maxPixel: 4096)
            }.value
            image = loaded
            failed = loaded == nil
        }
    }

    private var caption: String {
        guard let image else { return BlobInspector.label(for: data) }
        let size = BlobThumbnails.pixelSize(data) ?? CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return "\(BlobInspector.label(for: data)) · \(Int(size.width))×\(Int(size.height))"
    }

    private var saveMessage: String? {
        switch saveState {
        case .saved: "Salva em Fotos"
        case .failed(let message): message
        default: nil
        }
    }

    /// Salva os bytes originais (mantém formato e metadados), não o bitmap redesenhado.
    private func saveToPhotos() async {
        saveState = .saving
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            saveState = .failed("Sem permissão para Fotos")
            Haptics.error()
            return
        }
        do {
            let bytes = data
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: bytes, options: nil)
            }
            saveState = .saved
            Haptics.success()
        } catch {
            saveState = .failed("Fotos recusou este formato")
            Haptics.error()
        }
    }
}

/// UIScrollView com zoom de pinça e toque duplo — o `ScrollView` do SwiftUI não faz zoom.
private struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingScrollView {
        let view = ZoomingScrollView()
        view.imageView.image = image
        return view
    }

    func updateUIView(_ view: ZoomingScrollView, context: Context) {
        if view.imageView.image !== image {
            view.imageView.image = image
            view.setNeedsLayout()
        }
    }
}

final class ZoomingScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()
    private var lastBounds: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .clear
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
        if bounds.size != lastBounds {
            lastBounds = bounds.size
            // Escala 1 = imagem inteira na tela; zoom até 1 px da imagem por pixel da tela, no mínimo 4×.
            let fit = min(bounds.width / image.size.width, bounds.height / image.size.height)
            zoomScale = 1
            imageView.frame = CGRect(x: 0, y: 0, width: image.size.width * fit, height: image.size.height * fit)
            contentSize = imageView.frame.size
            minimumZoomScale = 1
            maximumZoomScale = max(4, 1 / fit / max(window?.screen.scale ?? 2, 1))
        }
        centerImage()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }

    private func centerImage() {
        let horizontal = max(0, (bounds.width - imageView.frame.width) / 2)
        let vertical = max(0, (bounds.height - imageView.frame.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let scale = min(maximumZoomScale, 3)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

// MARK: - Bytes / texto

/// BLOB que não é imagem: texto quando é UTF-8 legível, senão hex dump.
struct BlobBytesViewer: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let data: Data
    @State private var mode: Mode = .hex

    private enum Mode: Hashable { case text, hex }

    var body: some View {
        let text = BlobInspector.text(of: data)
        ScrollView([.vertical, .horizontal]) {
            Text(mode == .text ? (text ?? "") : BlobInspector.hexDump(data))
                .font(.system(size: 12, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: mode == .hex, vertical: false)
                .frame(maxWidth: mode == .hex ? nil : .infinity, alignment: .leading)
                .padding()
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if text != nil { mode = .text } }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Fechar") { dismiss() }
            }
            if text != nil {
                ToolbarItem(placement: .principal) {
                    Picker("Modo", selection: $mode) {
                        Text("Texto").tag(Mode.text)
                        Text("Hex").tag(Mode.hex)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 160)
                }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Spacer()
                Text(BlobInspector.label(for: data)).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    UIPasteboard.general.string = mode == .text ? text : BlobInspector.hexDump(data, limit: .max)
                    Haptics.success()
                } label: { Label("Copiar", systemImage: "doc.on.doc") }
            }
        }
    }
}
