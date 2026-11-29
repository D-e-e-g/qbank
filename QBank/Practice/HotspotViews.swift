import QBankDesign
import QBankKit
import SwiftUI

/// A hot spot question's answer: the picture under the ask. A tap places a mark at its exact point;
/// with one place another tap moves it, and with several each tap places the next numbered mark until
/// every place has one, a tap on a mark picks it up, and Clear marks starts over. Zoom in opens the
/// picture full screen to place a mark exactly. After Check answer the right places show in green,
/// dashed when missed, each mark becomes a check or a cross, and the notes name every place and why.
struct HotspotAnswer: View {
    let hotspot: Hotspot
    let draft: AnswerDraft
    let revealed: Bool
    let isLocked: Bool
    let onChange: (AnswerDraft) -> Void
    @State private var drawn: Drawn?
    @State private var isZoomed = false

    /// A picture once drawn: its bitmap, or nil when it could not be drawn.
    private struct Drawn {
        let picture: HotspotPicture
        let image: UIImage?
    }

    init(hotspot: Hotspot, draft: AnswerDraft, revealed: Bool, isLocked: Bool, onChange: @escaping (AnswerDraft) -> Void) {
        self.hotspot = hotspot
        self.draft = draft
        self.revealed = revealed
        self.isLocked = isLocked
        self.onChange = onChange
        // A picture drawn before shows at once, with no moment of drawing.
        _drawn = State(initialValue: HotspotImages.drawn(hotspot.picture).map { Drawn(picture: hotspot.picture, image: $0) })
    }

    private var slots: [HotspotPoint?] {
        if case .hotspot(let slots) = draft { slots } else { [] }
    }

    /// This question's picture, once drawn; never the one before, while this one draws.
    private var picture: HotspotPictureView.Picture {
        guard let drawn, drawn.picture == hotspot.picture else { return .drawing }
        return drawn.image.map(HotspotPictureView.Picture.shown) ?? .failed
    }

    private var image: UIImage? {
        if case .shown(let image) = picture { image } else { nil }
    }

    /// A mark is placed only on the picture she sees.
    private var canMark: Bool { !revealed && !isLocked && image != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: QBankSpacing.space4) {
            VStack(spacing: 6) {
                HotspotPictureView(
                    hotspot: hotspot, picture: picture, slots: slots, revealed: revealed, canMark: canMark,
                    tap: { point, onMark in onChange(draft.tapping(point, onMark: onMark)) },
                    edit: onChange, draft: draft
                )
                if let credit = hotspot.picture.credit {
                    Text(credit)
                        .qbankFont(.footnote)
                        .foregroundStyle(.qbank(.text2))
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("practice.hotspot.credit")
                }
            }
            if revealed {
                HotspotLegend(hotspot: hotspot, slots: slots, canZoom: image != nil) { isZoomed = true }
                HotspotNotes(hotspot: hotspot, slots: slots)
            } else {
                HotspotBar(
                    status: Self.status(slots), canClear: canMark && slots.count > 1 && slots.contains { $0 != nil },
                    canZoom: image != nil
                ) {
                    onChange(draft.clearingMarks())
                } zoom: {
                    isZoomed = true
                }
            }
        }
        .task(id: hotspot.picture) {
            guard drawn?.picture != hotspot.picture else { return }
            let picture = hotspot.picture
            let image = await HotspotImages.image(of: picture)
            drawn = Drawn(picture: picture, image: image)
        }
        .fullScreenCover(isPresented: $isZoomed) {
            HotspotZoomScreen(
                hotspot: hotspot, image: image, slots: slots, revealed: revealed, canMark: canMark,
                status: Self.status(slots)
            ) { point, onMark in
                onChange(draft.tapping(point, onMark: onMark))
            }
        }
    }

    /// The line under the picture: what a tap does now.
    nonisolated static func status(_ slots: [HotspotPoint?]) -> String {
        let placed = slots.count { $0 != nil }
        if slots.count == 1 {
            return placed == 0 ? "Tap the picture to place your mark." : "Mark placed. Tap to move it."
        }
        if placed == 0 { return "Tap the picture to place \(slots.count) marks." }
        if placed < slots.count { return "\(placed) of \(slots.count) marks placed" }
        return "\(placed) of \(slots.count) marks placed. Tap a mark to pick it up."
    }
}

// MARK: The picture

/// The picture at its own size, smaller when the column is narrower or it would stand taller than
/// 420 points, with the areas and marks drawn over it. Marks and areas take the light colors, since
/// every picture sits on white.
private struct HotspotPictureView: View {
    enum Picture {
        case drawing
        case shown(UIImage)
        case failed
    }

    let hotspot: Hotspot
    let picture: Picture
    let slots: [HotspotPoint?]
    let revealed: Bool
    let canMark: Bool
    let tap: (HotspotPoint, Int?) -> Void
    let edit: (AnswerDraft) -> Void
    let draft: AnswerDraft

    var body: some View {
        let size = HotspotImages.size(of: hotspot.picture) ?? CGSize(width: 300, height: 150)
        Color.white
            .overlay {
                switch picture {
                case .drawing:
                    ProgressView()
                        .tint(QBankColor(.text2))
                        .accessibilityIdentifier("practice.hotspot.drawing")
                case .shown(let image):
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .accessibilityHidden(true)
                case .failed:
                    Text("This picture can't be shown.")
                        .qbankFont(.footnote)
                        .foregroundStyle(.qbank(.text2))
                        .multilineTextAlignment(.center)
                        .padding(QBankSpacing.space4)
                        .accessibilityIdentifier("practice.hotspot.failed")
                }
            }
            // The spinner and the note sit on the white, so they take the light colors.
            .environment(\.colorScheme, .light)
            .aspectRatio(size.width / size.height, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    HotspotLayer(hotspot: hotspot, slots: slots, revealed: revealed, canMark: canMark, size: proxy.size, tap: tap, edit: edit, draft: draft)
                }
                .environment(\.colorScheme, .light)
            }
            .clipShape(.rect(cornerRadius: QBankRadius.sm, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: QBankRadius.sm, style: .continuous)
                    .strokeBorder(.qbank(.separatorStrong), lineWidth: QBankBorder.hairline)
            }
            .frame(maxWidth: size.width, maxHeight: 420)
            .frame(maxWidth: .infinity)
    }
}

/// What lies over the picture, at its drawn size: the place a tap lands, the areas once checked,
/// and the marks, each one a VoiceOver element of its own.
private struct HotspotLayer: View {
    let hotspot: Hotspot
    let slots: [HotspotPoint?]
    let revealed: Bool
    let canMark: Bool
    let size: CGSize
    let tap: (HotspotPoint, Int?) -> Void
    let edit: (AnswerDraft) -> Void
    let draft: AnswerDraft

    /// How far from a mark's point a finger still lands on the mark: half of a 44-point target.
    static let reach: CGFloat = 22

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(.rect)
                .onTapGesture(coordinateSpace: .local) { location in
                    guard canMark, size.width > 0, size.height > 0 else { return }
                    tap(HotspotPoint(x: location.x / size.width, y: location.y / size.height), mark(near: location))
                }
                .accessibilityElement()
                .accessibilityLabel(hotspot.picture.alt)
                .accessibilityValue(revealed ? "" : HotspotAnswer.status(slots))
                .accessibilityHint(canMark && slots.contains(nil) ? "Double tap to place a mark in the middle of the picture." : "")
                .accessibilityAddTraits(.isImage)
                .accessibilityAction {
                    if canMark { edit(draft.placingMarkInTheMiddle()) }
                }
                .accessibilityIdentifier("practice.hotspot.picture")
            if revealed {
                let found = HotspotReveal.foundPlaces(hotspot, slots)
                ForEach(Array(hotspot.spots.enumerated()), id: \.offset) { place, spot in
                    let found = found.contains(place)
                    ForEach(Array(spot.areas.enumerated()), id: \.offset) { _, area in
                        HotspotAreaShape(area: area)
                            .fill(.qbank(.correct).opacity(found ? 0.2 : 0.16))
                            .overlay {
                                // Twice the line, cut to the area: the line lies inside its edge, so
                                // everything that looks on the line was graded in.
                                HotspotAreaShape(area: area)
                                    .stroke(.qbank(.correct), style: StrokeStyle(lineWidth: HotspotAreaShape.line * 2, dash: found ? [] : [6, 4]))
                                    .clipShape(HotspotAreaShape(area: area))
                            }
                            .frame(width: size.width, height: size.height)
                    }
                    .accessibilityHidden(true)
                }
                .allowsHitTesting(false)
            }
            let findings = HotspotReveal.findings(hotspot, slots)
            ForEach(slots.indices, id: \.self) { slot in
                if let point = slots[slot] {
                    mark(slot, at: point, finding: findings[slot])
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func mark(_ slot: Int, at point: HotspotPoint, finding: HotspotReveal.Finding?) -> some View {
        let look: HotspotMark.Look = revealed ? (finding?.place == nil ? .wrong : .right) : .placed
        return HotspotMark(look: look, number: slots.count > 1 ? slot + 1 : nil)
            .accessibilityElement()
            .accessibilityLabel(HotspotReveal.markLabel(slot, count: slots.count, finding: revealed ? finding : nil, hotspot: hotspot))
            .accessibilityValue(point.spoken)
            .accessibilityAction(named: "Move up") { move(slot, 0, -Self.step) }
            .accessibilityAction(named: "Move down") { move(slot, 0, Self.step) }
            .accessibilityAction(named: "Move left") { move(slot, -Self.step, 0) }
            .accessibilityAction(named: "Move right") { move(slot, Self.step, 0) }
            .accessibilityIdentifier("practice.hotspot.mark.\(slot)")
            .position(x: point.x * size.width, y: point.y * size.height)
            .allowsHitTesting(false)
    }

    /// A VoiceOver move: 2% of the picture, used by all four move actions. The checker keeps every area
    /// at least 3% across and down, so a rect or an ellipse holds a point of any 2% grid a mark can move
    /// along. A polygon is measured only by its box: a thin diagonal outline may hold no grid point at all,
    /// so a learner who cannot see the picture may not reach it.
    static let step = 0.02

    private func move(_ slot: Int, _ dx: Double, _ dy: Double) {
        guard canMark else { return }
        edit(draft.movingMark(slot, dx: dx, dy: dy))
    }

    /// The mark a finger at `location` lands on: the nearest within reach.
    private func mark(near location: CGPoint) -> Int? {
        let distances = slots.indices.compactMap { slot -> (Int, CGFloat)? in
            guard let point = slots[slot] else { return nil }
            return (slot, hypot(point.x * size.width - location.x, point.y * size.height - location.y))
        }
        return distances.filter { $0.1 <= Self.reach }.min { $0.1 < $1.1 }?.0
    }
}

/// One area of a right place, drawn in the frame of the picture: exactly the area graded, with
/// nothing added around it.
nonisolated struct HotspotAreaShape: Shape {
    let area: HotspotArea

    /// How thick an area's line shows, all of it inside the area's edge.
    static let line: CGFloat = 2.5

    func path(in rect: CGRect) -> Path {
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }
        switch area {
        case .ellipse(let x, let y, let rx, let ry):
            return Path(ellipseIn: CGRect(origin: point(x - rx, y - ry), size: CGSize(width: rx * 2 * rect.width, height: ry * 2 * rect.height)))
        case .rect(let x, let y, let w, let h):
            return Path(CGRect(origin: point(x, y), size: CGSize(width: w * rect.width, height: h * rect.height)))
        case .polygon(let corners):
            return Path { path in
                path.addLines(corners.map { point($0.x, $0.y) })
                path.closeSubpath()
            }
        }
    }
}

/// A mark on the picture: a ring with a dot at its exact point and a white edge, so it shows on any
/// picture; once checked, a green check or a red cross. With several places it carries its number.
struct HotspotMark: View {
    enum Look { case placed, right, wrong }

    static let diameter: CGFloat = 25

    let look: Look
    let number: Int?

    var body: some View {
        ZStack {
            switch look {
            case .placed:
                Circle().stroke(Color.white, lineWidth: 6).frame(width: 24, height: 24)
                Circle().fill(.qbank(.tint).opacity(0.16)).frame(width: 24, height: 24)
                Circle().stroke(.qbank(.tint), lineWidth: 2.5).frame(width: 24, height: 24)
                Circle().fill(.qbank(.tint)).frame(width: 5.2, height: 5.2)
            case .right, .wrong:
                Circle()
                    .fill(.qbank(look == .right ? .correct : .wrong))
                    .overlay { Circle().strokeBorder(Color.white, lineWidth: 2.5) }
                    .frame(width: Self.diameter, height: Self.diameter)
                Image(systemName: look == .right ? "checkmark" : "xmark")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(Color.white)
            }
        }
        .frame(width: Self.diameter, height: Self.diameter)
        .overlay {
            if let number {
                Text("\(number)")
                    .font(.system(size: 10, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(Color.white)
                    .frame(width: 16, height: 16)
                    .background(.qbank(.text1), in: .circle)
                    .overlay { Circle().strokeBorder(Color.white, lineWidth: 1.5) }
                    .offset(x: 13, y: -13)
            }
        }
    }
}

// MARK: Under the picture

/// What a tap does now, with Clear marks for several places and Zoom in.
private struct HotspotBar: View {
    let status: String
    let canClear: Bool
    let canZoom: Bool
    let clear: () -> Void
    let zoom: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: QBankSpacing.space4) {
            Text(status)
                .qbankFont(.footnote, weight: .semibold)
                .foregroundStyle(.qbank(.text2))
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("practice.hotspot.status")
            if canClear {
                Button("Clear marks", action: clear)
                    .buttonStyle(.qbank(.plain, size: .small))
                    .accessibilityIdentifier("practice.hotspot.clear")
            }
            ZoomButton(isEnabled: canZoom, action: zoom)
        }
    }
}

/// Zoom in, there once the picture is drawn.
private struct ZoomButton: View {
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Zoom in", systemImage: "plus.magnifyingglass")
        }
        .buttonStyle(.qbank(.plain, size: .small))
        .disabled(!isEnabled)
        .accessibilityIdentifier("practice.hotspot.zoom")
    }
}

/// What the marks and the areas mean once checked, in shapes as well as color, and Zoom in.
private struct HotspotLegend: View {
    let hotspot: Hotspot
    let slots: [HotspotPoint?]
    let canZoom: Bool
    let zoom: () -> Void

    var body: some View {
        // Centered, as in the bar before checking: a one-line legend sits level with Zoom in.
        HStack(alignment: .center, spacing: QBankSpacing.space4) {
            FlowLayout(spacing: QBankSpacing.space5, lineSpacing: 6) {
                ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
                    HStack(spacing: 6) {
                        entry.icon
                            .frame(width: 18, height: 18)
                            .environment(\.colorScheme, .light)
                        Text(entry.text)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .qbankFont(.footnote, weight: .semibold)
            .foregroundStyle(.qbank(.text2))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("practice.hotspot.legend")
            ZoomButton(isEnabled: canZoom, action: zoom)
        }
    }

    private struct Entry {
        let icon: AnyView
        let text: String
    }

    private var entries: [Entry] {
        let findings = HotspotReveal.findings(hotspot, slots).compactMap(\.self)
        let right = findings.count { $0.place != nil }
        let wrong = findings.count - right
        let missed = HotspotReveal.foundPlaces(hotspot, slots).count < hotspot.spots.count
        let one = hotspot.spots.count == 1
        var entries: [Entry] = []
        if right > 0 { entries.append(Entry(icon: AnyView(Self.mark(.right)), text: one ? "Your mark" : "Your mark, right")) }
        if wrong > 0 { entries.append(Entry(icon: AnyView(Self.mark(.wrong)), text: one ? "Your mark" : "Your mark, not right")) }
        if one {
            entries.append(Entry(icon: AnyView(Self.area(dashed: missed)), text: "The right place"))
        } else if missed {
            entries.append(Entry(icon: AnyView(Self.area(dashed: true)), text: "A right place you missed"))
        }
        return entries
    }

    private static func mark(_ look: HotspotMark.Look) -> some View {
        HotspotMark(look: look, number: nil)
            .scaleEffect(18 / HotspotMark.diameter)
            .accessibilityHidden(true)
    }

    private static func area(dashed: Bool) -> some View {
        Ellipse()
            .fill(.qbank(.correct).opacity(dashed ? 0.16 : 0.2))
            .overlay { Ellipse().stroke(.qbank(.correct), style: StrokeStyle(lineWidth: 2, dash: dashed ? [4, 3] : [])) }
            .frame(width: 18, height: 12)
            .accessibilityHidden(true)
    }
}

/// Every place in words once checked, in the notes style of a highlight question: each mark as she
/// placed it with the place it found, a mark on no right place, then each place she missed, with why.
private struct HotspotNotes: View {
    let hotspot: Hotspot
    let slots: [HotspotPoint?]

    var body: some View {
        VStack(alignment: .leading, spacing: QBankSpacing.space4) {
            ForEach(Array(HotspotReveal.notes(hotspot, slots).enumerated()), id: \.offset) { index, note in
                RevealNote(state: note.state) {
                    Text(note.title)
                        .qbankFont(.body)
                        .foregroundStyle(.qbank(.text1))
                    ChoiceTag(text: note.tag, state: note.state)
                    if let why = note.why {
                        Reason(text: why)
                    }
                }
                .accessibilityIdentifier("practice.hotspot.note.\(index)")
            }
        }
        .padding(.top, QBankSpacing.space2)
    }
}

/// What the notes under a checked picture say.
nonisolated enum HotspotReveal {
    struct Note: Equatable {
        let state: RevealState
        let title: String
        let tag: String
        let why: String?
    }

    /// The notes in order. With one place a mark that missed needs no note of its own: the place's
    /// note says it was missed.
    static func notes(_ hotspot: Hotspot, _ slots: [HotspotPoint?]) -> [Note] {
        let one = hotspot.spots.count == 1
        var notes: [Note] = []
        for (slot, finding) in findings(hotspot, slots).enumerated() {
            let name = one ? "Your mark" : "Mark \(slot + 1)"
            switch finding {
            case .found(let place)?:
                let spot = hotspot.spots[place]
                notes.append(Note(state: .correct, title: spot.label, tag: "\(name) - Correct", why: spot.why))
            case .sameAs(let earlier)?:
                notes.append(Note(state: .wrong, title: name, tag: "Same place as mark \(earlier + 1), no extra point", why: nil))
            case .nothing? where !one:
                notes.append(Note(state: .wrong, title: name, tag: "Not on a right place", why: nil))
            case .nothing?, nil:
                break
            }
        }
        let found = foundPlaces(hotspot, slots)
        for (place, spot) in hotspot.spots.enumerated() where !found.contains(place) {
            notes.append(Note(state: .missed, title: spot.label, tag: "Missed", why: spot.why))
        }
        return notes
    }

    /// What one mark found once checked, the way the score counts it: a place counts once, for the
    /// first mark in it.
    enum Finding: Equatable {
        /// The first mark in this place.
        case found(Int)
        /// In a place an earlier mark, this slot, found already.
        case sameAs(Int)
        /// In no right place.
        case nothing

        /// The place this mark earned, if it earned one.
        var place: Int? {
            if case .found(let place) = self { place } else { nil }
        }
    }

    /// Each slot's finding, nil for an empty slot.
    static func findings(_ hotspot: Hotspot, _ slots: [HotspotPoint?]) -> [Finding?] {
        var firstMark: [Int: Int] = [:]
        return slots.enumerated().map { slot, point in
            guard let point else { return nil }
            guard let place = hotspot.spot(at: point) else { return .nothing }
            if let earlier = firstMark[place] { return .sameAs(earlier) }
            firstMark[place] = slot
            return .found(place)
        }
    }

    /// The places a mark found.
    static func foundPlaces(_ hotspot: Hotspot, _ slots: [HotspotPoint?]) -> Set<Int> {
        Set(findings(hotspot, slots).compactMap { $0?.place })
    }

    /// How VoiceOver names a mark: "Mark 1", and once checked (`finding` given) what it found:
    /// "Your mark, right: Center of the forehead".
    static func markLabel(_ slot: Int, count: Int, finding: Finding?, hotspot: Hotspot) -> String {
        let name = count > 1 ? "Mark \(slot + 1)" : "Your mark"
        switch finding {
        case nil: return name
        case .found(let place): return "\(name), right: \(hotspot.spots[place].label)"
        case .sameAs(let earlier): return "\(name), same place as mark \(earlier + 1), no extra point"
        case .nothing: return "\(name), not on a right place"
        }
    }
}
