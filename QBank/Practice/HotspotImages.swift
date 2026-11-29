import ImageIO
import QBankKit
import UIKit
import WebKit

/// The picture of a hot spot question as one bitmap, so the screen draws the marks and the areas over
/// exactly the pixels she taps, inline and zoomed. PNG, JPEG and WebP decode directly. An SVG is drawn
/// by WebKit through an image tag from the data URL the server builds for it, as the web draws it, with
/// page scripts and the network off, into a bitmap large enough to stay sharp when zoomed.
enum HotspotImages {
    /// The longest side of a drawn SVG, in pixels: as sharp as a 2,048-pixel photo, and 16 MB at most.
    static let svgPixels: CGFloat = 2048

    private static let cache = NSCache<NSString, UIImage>()

    /// The picture's own size in points, as the web sizes it: a raster's pixels, turned as its
    /// orientation says, or an SVG's `width` and `height` (or its `viewBox`). Read without drawing
    /// the picture, so its place on screen is kept while it draws. Nil when the file cannot be read.
    static func size(of picture: HotspotPicture) -> CGSize? {
        guard let file = picture.file else { return nil }
        if file.mediaType == "image/svg+xml" {
            return SVGSize.natural(of: String(decoding: file.data, as: UTF8.self))
        }
        guard let source = CGImageSourceCreateWithData(file.data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue, width > 0, height > 0
        else { return nil }
        // EXIF orientations 5 to 8 turn the picture a quarter, as a browser shows it.
        let turned = ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The picture as `image(of:)` drew it before, if it is still kept.
    static func drawn(_ picture: HotspotPicture) -> UIImage? {
        cache.object(forKey: key(picture))
    }

    /// The picture as a bitmap whose size in points is `size(of:)`, or nil when it cannot be drawn.
    static func image(of picture: HotspotPicture) async -> UIImage? {
        let key = key(picture)
        if let image = cache.object(forKey: key) { return image }
        guard let file = picture.file else { return nil }
        let image: UIImage?
        if file.mediaType == "image/svg+xml" {
            let size = SVGSize.natural(of: String(decoding: file.data, as: UTF8.self))
            image = await SVGRenderer().image(from: picture.source.url, size: size, longestSide: svgPixels)
        } else {
            image = UIImage(data: file.data)
        }
        if let image { cache.setObject(image, forKey: key) }
        return image
    }

    private static func key(_ picture: HotspotPicture) -> NSString {
        switch picture.source {
        case .dataURL(let url): url as NSString
        case .svg(let markup): markup as NSString
        }
    }
}

/// Draws an SVG data URL through an image tag in a web view that is never on screen, as a vector PDF,
/// then draws that page into a bitmap of the size asked for.
private final class SVGRenderer: NSObject, WKNavigationDelegate {
    private var loaded: CheckedContinuation<Bool, Never>?

    func image(from url: String, size: CGSize, longestSide: CGFloat) async -> UIImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: configuration)
        view.navigationDelegate = self
        // Written into an attribute, so a quote or a bracket in the URL stays part of it.
        let source = url.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        let html = """
            <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
            <style>html,body{margin:0;padding:0;background:#fff}img{display:block;width:\(size.width)px;height:\(size.height)px}</style>
            </head><body><img src="\(source)" alt=""></body></html>
            """
        let finished = await withCheckedContinuation { continuation in
            loaded = continuation
            view.loadHTMLString(html, baseURL: nil)
        }
        let pdfConfiguration = WKPDFConfiguration()
        pdfConfiguration.rect = CGRect(origin: .zero, size: size)
        guard finished, let data = try? await view.pdf(configuration: pdfConfiguration), let provider = CGDataProvider(data: data as CFData),
            let page = CGPDFDocument(provider)?.page(at: 1)
        else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = longestSide / max(size.width, size.height)
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let box = page.getBoxRect(.mediaBox)
            guard box.width > 0, box.height > 0 else { return }
            let drawing = context.cgContext
            // A PDF page draws upward from its bottom left.
            drawing.translateBy(x: 0, y: size.height)
            drawing.scaleBy(x: size.width / box.width, y: -size.height / box.height)
            drawing.translateBy(x: -box.minX, y: -box.minY)
            drawing.drawPDFPage(page)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        finish(false)
    }

    // A web content process that ends mid-load sends none of the calls above.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(false)
    }

    // Nothing inside the picture may open another page.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        navigationAction.navigationType == .other && navigationAction.request.url?.scheme == "about" ? .allow : .cancel
    }

    private func finish(_ succeeded: Bool) {
        loaded?.resume(returning: succeeded)
        loaded = nil
    }
}
