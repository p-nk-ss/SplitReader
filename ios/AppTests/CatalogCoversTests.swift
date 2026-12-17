import Foundation
import Testing
import UIKit
@testable import Mirrolit

/// The catalog rows' covers: fetched through the catalog's transport, kept once fetched, a failure
/// silent and asked again.
@MainActor
struct CatalogCoversTests {
    private let url = URL(string: "https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg")!

    /// A 3 × 5 pixel PNG.
    private static let png: Data = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 3, height: 5), format: format).pngData { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 3, height: 5))
        }
    }()

    @Test("a cover is the picture of the bytes the transport answered")
    func decodesTheAnswer() async throws {
        let transport = FakeCatalogTransport()
        transport.answer(url, with: .success(Self.png))
        let covers = CatalogCovers(transport: transport)

        let image = try #require(await covers.image(url))

        #expect(image.size == CGSize(width: 3, height: 5))
        #expect(transport.requested == [url])
    }

    @Test("the same cover twice asks the transport once")
    func keepsWhatItFetched() async throws {
        let transport = FakeCatalogTransport()
        transport.answer(url, with: .success(Self.png))
        let covers = CatalogCovers(transport: transport)

        let first = await covers.image(url)
        let second = await covers.image(url)

        #expect(first != nil)
        #expect(second === first)
        #expect(transport.requested == [url])
    }

    @Test("a failed cover is nil and is asked again next time")
    func failureIsNilAndNotKept() async throws {
        let transport = FakeCatalogTransport()
        transport.answer(url, with: .failure(URLError(.timedOut)))
        let covers = CatalogCovers(transport: transport)

        #expect(await covers.image(url) == nil)
        transport.answer(url, with: .success(Self.png))
        #expect(await covers.image(url) != nil)
        #expect(transport.requested == [url, url])
    }

    @Test("an answer that is not a picture is nil and is asked again next time")
    func notAPictureIsNil() async throws {
        let transport = FakeCatalogTransport()
        transport.answer(url, with: .success(Data("<html>captive portal</html>".utf8)))
        let covers = CatalogCovers(transport: transport)

        #expect(await covers.image(url) == nil)
        #expect(await covers.image(url) == nil)
        #expect(transport.requested == [url, url])
    }
}
