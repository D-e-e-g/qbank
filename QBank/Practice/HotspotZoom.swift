import QBankDesign
import QBankKit
import SwiftUI
import UIKit

/// A hot spot picture full screen, as a picture under a stem opens: pinch up to five times larger,
/// drag to move around, and tap to place a mark exactly. A mark keeps its size while the picture
/// grows. While she marks, a double tap does not zoom, since every tap places a mark. Done goes back
/// to the question with the marks where she left them.
struct HotspotZoomScreen: View {
    let hotspot: Hotspot
    let image: UIImage?
    let slots: [HotspotPoint?]
    let revealed: Bool
    let canMark: Bool
    let status: String
    let tap: (HotspotPoint, Int?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.qbankPalette) private var palette

    private var title: String {
        let one = hotspot.spots.count == 1
        if revealed { return one ? "Your mark and the right place" : "Your marks and the right places" }
        return one ? "Place your mark" : "Place your marks"
    }

    var body: some View {
        VStack(spacing: QBankSpacing.space4) {
            HStack(spacing: QBankSpacing.space4) {
                Text(title)
                    .qbankFont(.headline)
                    .foregroundStyle(.qbank(.text1))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button {
                    dismiss()
                } label: {
                    Label("Done", systemImage: "checkmark")
                }
                .buttonStyle(.qbank(.plain))
                .accessibilityIdentifier("hotspotZoom.done")
            }
            .padding(.leading, QBankSpacing.gutterPhone)
            .padding(.trailing, QBankSpacing.space3)
            .frame(minHeight: QBankLayout.navBarHeight)
            Group {
                if let image {
                    HotspotZoomView(
                        image: image, hotspot: hotspot, slots: slots, revealed: revealed, canMark: canMark,
                        palette: palette, tap: tap
                    )
                    .accessibilityIdentifier("hotspotZoom.picture")
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(revealed ? "Pinch to zoom." : "\(status) Pinch to zoom.")
                .qbankFont(.footnote)
                .foregroundStyle(.qbank(.text2))
                .multilineTextAlignment(.center)
                .padding(.horizontal, QBankSpacing.gutterPhone)
                .accessibilityIdentifier("hotspotZoom.status")
        }
        .padding(.bottom, QBankSpacing.space5)
        .qbankScreenBackground()
    }
}

/// The zooming picture, with the marks and areas drawn over it at screen size.
private struct HotspotZoomView: UIViewRepresentable {
    let image: UIImage
    let hotspot: Hotspot
    let slots: [HotspotPoint?]
    let revealed: Bool
    let canMark: Bool
    let palette: QBankPalette
    let tap: (HotspotPoint, Int?) -> Void

    func makeUIView(context: Context) -> HotspotZoomingView {
        HotspotZoomingView(image: image)
    }

    func updateUIView(_ view: HotspotZoomingView, context: Context) {
        view.update(
            HotspotZoomingView.State(hotspot: hotspot, slots: slots, revealed: revealed, canMark: canMark, colors: .init(palette: palette)),
            tap: tap
        )
    }
}

/// A scroll view that zooms the picture, under a layer that draws the areas and marks where the
/// picture now is, so they keep their size at every zoom.
final class HotspotZoomingView: UIView, UIScrollViewDelegate {
    struct State {
        let hotspot: Hotspot
        let slots: [HotspotPoint?]
        let revealed: Bool
        let canMark: Bool
        let colors: HotspotColors
    }

    private let scrollView = UIScrollView()
    private let imageView: UIImageView
    private let marks = HotspotMarksLayerView()
    private let doubleTap = UITapGestureRecognizer()
    private var state: State?
    private var tap: ((HotspotPoint, Int?) -> Void)?

    init(image: UIImage) {
        imageView = UIImageView(image: image)
        super.init(frame: .zero)
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 5
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        imageView.contentMode = .scaleAspectFit
        imageView.backgroundColor = .white
        scrollView.addSubview(imageView)
        addSubview(scrollView)
        marks.isUserInteractionEnabled = false
        marks.isOpaque = false
        marks.backgroundColor = .clear
        marks.contentMode = .redraw
        addSubview(marks)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        scrollView.addGestureRecognizer(singleTap)
        doubleTap.addTarget(self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    func update(_ state: State, tap: @escaping (HotspotPoint, Int?) -> Void) {
        self.state = state
        self.tap = tap
        // While she marks, every tap places a mark, so a double tap does not zoom.
        doubleTap.isEnabled = !state.canMark
        redraw()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        scrollView.frame = bounds
        marks.frame = bounds
        guard scrollView.zoomScale == 1, let size = imageView.image?.size, size.width > 0, size.height > 0, bounds.width > 0 else {
            redraw()
            return
        }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        imageView.frame = CGRect(x: (bounds.width - fitted.width) / 2, y: (bounds.height - fitted.height) / 2, width: fitted.width, height: fitted.height)
        scrollView.contentSize = bounds.size
        redraw()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        // Keep a picture smaller than the screen centered while it zooms.
        let x = max(0, (bounds.width - scrollView.contentSize.width) / 2)
        let y = max(0, (bounds.height - scrollView.contentSize.height) / 2)
        scrollView.contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        redraw()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        redraw()
    }

    /// Where the picture is on screen now.
    private var pictureFrame: CGRect {
        imageView.convert(imageView.bounds, to: self)
    }

    private func redraw() {
        marks.picture = pictureFrame
        marks.state = state
        marks.setNeedsDisplay()
        updateAccessibility()
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard let state, state.canMark else { return }
        let picture = pictureFrame
        let location = recognizer.location(in: self)
        guard picture.width > 0, picture.height > 0, picture.insetBy(dx: -1, dy: -1).contains(location) else { return }
        let point = HotspotPoint(x: (location.x - picture.minX) / picture.width, y: (location.y - picture.minY) / picture.height)
        let near = state.slots.indices.compactMap { slot -> (Int, CGFloat)? in
            guard let mark = state.slots[slot] else { return nil }
            let at = CGPoint(x: picture.minX + mark.x * picture.width, y: picture.minY + mark.y * picture.height)
            return (slot, hypot(at.x - location.x, at.y - location.y))
        }
        tap?(point, near.filter { $0.1 <= 22 }.min { $0.1 < $1.1 }?.0)
    }

    @objc private func toggleZoom(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > scrollView.minimumZoomScale {
            scrollView.setZoomScale(scrollView.minimumZoomScale, animated: true)
        } else {
            let point = recognizer.location(in: imageView)
            let size = CGSize(width: imageView.bounds.width / 2.5, height: imageView.bounds.height / 2.5)
            scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }

    // MARK: VoiceOver

    /// The picture, read by its description, then each mark with where it is.
    private func updateAccessibility() {
        guard let state else { return }
        let picture = UIAccessibilityElement(accessibilityContainer: self)
        picture.accessibilityLabel = state.hotspot.picture.alt
        picture.accessibilityTraits = .image
        picture.accessibilityFrameInContainerSpace = pictureFrame.intersection(bounds)
        var elements: [Any] = [picture]
        let findings = HotspotReveal.findings(state.hotspot, state.slots)
        for (slot, point) in state.slots.enumerated() {
            guard let point else { continue }
            let element = UIAccessibilityElement(accessibilityContainer: self)
            element.accessibilityLabel = HotspotReveal.markLabel(
                slot, count: state.slots.count, finding: state.revealed ? findings[slot] : nil, hotspot: state.hotspot)
            element.accessibilityValue = point.spoken
            let frame = pictureFrame
            let center = CGPoint(x: frame.minX + point.x * frame.width, y: frame.minY + point.y * frame.height)
            element.accessibilityFrameInContainerSpace = CGRect(x: center.x - 22, y: center.y - 22, width: 44, height: 44)
            elements.append(element)
        }
        accessibilityElements = elements
    }
}

/// The colors the zoomed picture draws with: the light values, since every picture sits on white.
struct HotspotColors {
    let tint: UIColor
    let correct: UIColor
    let wrong: UIColor
    let badge: UIColor

    init(palette: QBankPalette) {
        func color(_ token: QBankColorToken) -> UIColor {
            let value = token.value(palette: palette, appearance: .light)
            return UIColor(red: CGFloat(value.red) / 255, green: CGFloat(value.green) / 255, blue: CGFloat(value.blue) / 255, alpha: value.alpha)
        }
        tint = color(.tint)
        correct = color(.correct)
        wrong = color(.wrong)
        badge = color(.text1)
    }
}

/// Draws the areas and the marks over the picture's frame on screen, the way the question draws them.
private final class HotspotMarksLayerView: UIView {
    var picture: CGRect = .zero
    var state: HotspotZoomingView.State?

    override func draw(_ rect: CGRect) {
        guard let state, picture.width > 0 else { return }
        let colors = state.colors
        func point(_ mark: HotspotPoint) -> CGPoint {
            CGPoint(x: picture.minX + mark.x * picture.width, y: picture.minY + mark.y * picture.height)
        }
        let findings = HotspotReveal.findings(state.hotspot, state.slots)
        if state.revealed {
            let foundPlaces = Set(findings.compactMap { $0?.place })
            for (place, spot) in state.hotspot.spots.enumerated() {
                let found = foundPlaces.contains(place)
                for area in spot.areas {
                    let path = UIBezierPath(cgPath: HotspotAreaShape(area: area).path(in: picture).cgPath)
                    colors.correct.withAlphaComponent(found ? 0.2 : 0.16).setFill()
                    path.fill()
                    // Twice the line, cut to the area: the line lies inside its edge, as inline.
                    let context = UIGraphicsGetCurrentContext()
                    context?.saveGState()
                    path.addClip()
                    path.lineWidth = HotspotAreaShape.line * 2
                    path.setLineDash(found ? nil : [6, 4], count: found ? 0 : 2, phase: 0)
                    colors.correct.setStroke()
                    path.stroke()
                    context?.restoreGState()
                }
            }
        }
        for (slot, mark) in state.slots.enumerated() {
            guard let mark else { continue }
            let center = point(mark)
            let right = findings[slot]?.place != nil
            if state.revealed {
                drawChecked(at: center, right: right, colors: colors)
            } else {
                drawPlaced(at: center, colors: colors)
            }
            if state.slots.count > 1 {
                drawNumber(slot + 1, at: CGPoint(x: center.x + 13, y: center.y - 13), colors: colors)
            }
        }
    }

    private func drawPlaced(at center: CGPoint, colors: HotspotColors) {
        let ring = UIBezierPath(arcCenter: center, radius: 12, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        ring.lineWidth = 6
        UIColor.white.setStroke()
        ring.stroke()
        colors.tint.withAlphaComponent(0.16).setFill()
        ring.fill()
        ring.lineWidth = 2.5
        colors.tint.setStroke()
        ring.stroke()
        colors.tint.setFill()
        UIBezierPath(arcCenter: center, radius: 2.6, startAngle: 0, endAngle: .pi * 2, clockwise: true).fill()
    }

    private func drawChecked(at center: CGPoint, right: Bool, colors: HotspotColors) {
        let disc = UIBezierPath(arcCenter: center, radius: 12.5, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        (right ? colors.correct : colors.wrong).setFill()
        disc.fill()
        disc.lineWidth = 2.5
        UIColor.white.setStroke()
        disc.stroke()
        let sign = UIBezierPath()
        if right {
            sign.move(to: CGPoint(x: center.x - 5.5, y: center.y + 0.5))
            sign.addLine(to: CGPoint(x: center.x - 2, y: center.y + 4))
            sign.addLine(to: CGPoint(x: center.x + 5.5, y: center.y - 4))
        } else {
            sign.move(to: CGPoint(x: center.x - 4.5, y: center.y - 4.5))
            sign.addLine(to: CGPoint(x: center.x + 4.5, y: center.y + 4.5))
            sign.move(to: CGPoint(x: center.x + 4.5, y: center.y - 4.5))
            sign.addLine(to: CGPoint(x: center.x - 4.5, y: center.y + 4.5))
        }
        sign.lineWidth = 2.6
        sign.lineCapStyle = .round
        sign.lineJoinStyle = .round
        sign.stroke()
    }

    private func drawNumber(_ number: Int, at center: CGPoint, colors: HotspotColors) {
        let disc = UIBezierPath(arcCenter: center, radius: 8, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        colors.badge.setFill()
        disc.fill()
        disc.lineWidth = 1.5
        UIColor.white.setStroke()
        disc.stroke()
        let text = NSAttributedString(
            string: "\(number)",
            attributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold), .foregroundColor: UIColor.white]
        )
        let size = text.size()
        text.draw(at: CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }
}
