import MirrolitCore
import UIKit

/// A book picture (Android `Illustration`, Illustration.kt): the page margins on each side, 16 pt
/// above and below, the picture box centred, rounded 4 pt, the bitmap fitted in it. The box comes
/// from the picture's pixel size read at load (`ReaderContent.pictureSizes`), so the row's height
/// is final at its first layout; the bitmap is decoded later, downsampled to the box. A cell reused
/// for another picture drops a bitmap that arrives for the one before. Hidden from accessibility.
final class IllustrationCell: ReaderRowCell {
    static let reuseIdentifier = "illustration"
    static let verticalPadding: CGFloat = 16
    static let cornerRadius: CGFloat = 4

    /// Decodes a picture at most at a box's size in pixels (`PictureSizes.image`).
    typealias Loader = @MainActor (_ path: String, _ box: CGSize, _ scale: CGFloat) async -> UIImage?

    let imageView = UIImageView()
    private var path = ""
    private var pixels = PixelSize(width: 0, height: 0)
    private var margin: CGFloat = 0
    private var maxHeight: CGFloat = .infinity
    private var load: Loader?
    /// The picture and box the bitmap was asked for; a bitmap for any other request is dropped.
    private var requested: Request?
    private var loading: Task<Void, Never>?

    private struct Request: Equatable {
        let path: String
        let box: CGSize
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.layer.cornerRadius = Self.cornerRadius
        imageView.clipsToBounds = true
        imageView.accessibilityIdentifier = "illustration"
        imageView.isAccessibilityElement = false
        contentView.addSubview(imageView)
        accessibilityElementsHidden = true
    }

    func configure(path: String, pixels: PixelSize, margin: CGFloat, maxHeight: CGFloat, load: @escaping Loader) {
        if path != self.path { dropImage() }
        self.path = path
        self.pixels = pixels
        self.margin = margin
        self.maxHeight = maxHeight
        self.load = load
        setNeedsLayout()
    }

    /// The picture box at a row `width`.
    func box(width: CGFloat) -> CGSize {
        let size = illustrationSize(
            pixels: pixels, maxWidth: Double(max(1, width - 2 * margin)), maxHeight: Double(maxHeight))
        return CGSize(width: size.width, height: size.height)
    }

    override func measure(width: CGFloat) -> CGFloat {
        box(width: width).height + 2 * Self.verticalPadding
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let box = box(width: bounds.width)
        imageView.frame = CGRect(
            x: (bounds.width - box.width) / 2, y: Self.verticalPadding, width: box.width, height: box.height)
        requestImage(box: box)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        dropImage()
        path = ""
    }

    private func dropImage() {
        loading?.cancel()
        loading = nil
        requested = nil
        imageView.image = nil
    }

    private func requestImage(box: CGSize) {
        let request = Request(path: path, box: box)
        guard request != requested, box.width > 0, box.height > 0, let load else { return }
        loading?.cancel()
        requested = request
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 1
        loading = Task { [weak self] in
            let image = await load(request.path, request.box, scale)
            guard let self, !Task.isCancelled, self.requested == request else { return }
            self.imageView.image = image
        }
    }
}
