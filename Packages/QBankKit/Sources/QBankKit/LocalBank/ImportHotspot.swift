import Foundation

/// The import check of a hot spot question: its picture (`ImportMedia` holds it to every check an
/// image gets) and its places. A port of the server's `hotspotCheck` (`packages/questions/src/hotspot.ts`),
/// with the same words, codes, places and order. A file passes only when every screen can draw the
/// picture, every area lies inside it and is large enough to tap, no outline crosses itself, and no
/// two places share ground, so a mark finds at most one place and the area drawn after the answer is
/// the area graded. The geometry is `HotspotGeometry`, the port of `area.ts`.
enum ImportHotspot {
    static let spotsMin = 1
    static let spotsMax = 6
    static let polygonPointsMin = 3
    static let polygonPointsMax = 40
    /// An area narrower or shorter than this part of the picture is refused: too small to tap.
    static let areaMin = 0.03
    /// An area narrower or shorter than this part of the picture is a warning: hard to tap on a phone.
    static let areaWarn = 0.1

    /// What an ask with several places says, by how many: one of these words, as a whole word in any case.
    private static let countWords: [Int: [String]] = [2: ["2", "two", "both"], 3: ["3", "three"], 4: ["4", "four"], 5: ["5", "five"], 6: ["6", "six"]]

    /// Every problem with a hot spot question's picture, places and ask, in the order the file has
    /// them, each below the question; and whether any of them is an error.
    static func check(_ record: JSObject) -> (findings: [ImportFinding], refused: Bool) {
        var found: [ImportFinding] = []
        func result() -> (findings: [ImportFinding], refused: Bool) { (found, found.contains { $0.rule.severity == .error }) }

        if let picture = ImportMedia.pictureFinding(record["picture"]) { found.append(picture.below(["picture"])) }

        guard let spots = record["spots"]?.list, spots.count >= spotsMin, spots.count <= spotsMax else {
            found.append(ImportFinding(.hotspotSpots, "needs \(spotsMin) to \(spotsMax) \"spots\", each with a \"label\" and its \"areas\"", at: ["spots"]))
            return result()
        }

        // Each place's areas, once every one of them can be drawn: what the overlap check compares.
        var placed: [[HotspotArea]] = []
        var drawable = true
        for (index, spot) in spots.enumerated() {
            let name = "spot \(index + 1)"
            let at = ["spots", String(index)]
            let shape = "\(name) needs a \"label\" as text and its \"areas\" as a list"
            guard let object = spot.record else {
                found.append(ImportFinding(.hotspotSpot, shape, at: at))
                drawable = false
                continue
            }
            if object["label"]?.filledText == nil { found.append(ImportFinding(.hotspotSpot, shape, at: at + ["label"])) }
            let areas = object["areas"] ?? .null
            if areas == .null || areas.list?.isEmpty == true {
                found.append(ImportFinding(.hotspotSpotUnmarked, "\(name) has no area yet: mark where it is on the picture", at: at + ["areas"]))
                drawable = false
                continue
            }
            guard let list = areas.list else {
                found.append(ImportFinding(.hotspotSpot, shape, at: at + ["areas"]))
                drawable = false
                continue
            }
            var own: [HotspotArea] = []
            for (place, value) in list.enumerated() {
                let read = readArea(value, "\(name) area \(place + 1)")
                found += read.findings.map { $0.below(at + ["areas", String(place)]) }
                if let area = read.area {
                    own.append(area)
                } else {
                    drawable = false
                }
            }
            placed.append(own)
        }

        if drawable {
            for first in placed.indices {
                for second in placed.indices where second > first {
                    guard placed[first].contains(where: { a in placed[second].contains { b in HotspotArea.meet(a, b) } }) else { continue }
                    let words = "spot \(first + 1) and spot \(second + 1) share ground, so one mark could find both"
                    found.append(ImportFinding(.hotspotSpotsOverlap, words, at: ["spots", String(second)]))
                }
            }
        }

        if spots.count > 1, let ask = record["ask"]?.filledText, !says(ask, count: spots.count) {
            found.append(ImportFinding(.hotspotAskCount, "the ask does not say how many places to mark (\(spots.count))", at: ["ask"]))
        }
        return result()
    }

    /// Whether an ask names this many places in one of the format's words for the number:
    /// `/\b(?:words)\b/i`, whose case folding and word edges are ASCII only.
    static func says(_ ask: String, count: Int) -> Bool {
        let text = Array(ask.unicodeScalars)
        func folded(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
            (0x41...0x5A).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x20) ?? scalar : scalar
        }
        for word in countWords[count] ?? [String(count)] {
            let letters = Array(word.unicodeScalars)
            guard letters.count <= text.count else { continue }
            for start in 0...(text.count - letters.count) {
                guard zip(text[start...], letters).allSatisfy({ folded($0) == $1 }) else { continue }
                let end = start + letters.count
                let opens = start == 0 || !JS.isWordCharacter(text[start - 1])
                let closes = end == text.count || !JS.isWordCharacter(text[end])
                if opens && closes { return true }
            }
        }
        return false
    }

    /// An area as the file writes it, when it can be drawn (its own problems may still hold a warning),
    /// with why not or what to watch, below the area. `name` is "spot 1 area 2".
    private static func readArea(_ value: JSNode, _ name: String) -> (area: HotspotArea?, findings: [ImportFinding]) {
        func refuse(_ rule: FormatRule, _ words: String, at place: [String] = []) -> (area: HotspotArea?, findings: [ImportFinding]) {
            (nil, [ImportFinding(rule, "\(name) \(words)", at: place)])
        }
        let shapes = "needs \"shape\": \"ellipse\" or \"rect\" or \"polygon\""
        guard let object = value.record else { return refuse(.hotspotAreaShape, shapes) }
        guard case .string(let shape)? = object["shape"], ["ellipse", "rect", "polygon"].contains(shape) else {
            return refuse(.hotspotAreaShape, shapes, at: ["shape"])
        }

        let area: HotspotArea
        switch shape {
        case "ellipse":
            let words = "ellipse needs \"x\", \"y\", \"rx\" and \"ry\" as numbers, with \"rx\" and \"ry\" above 0"
            if let bad = firstNotNumber(object, ["x", "y", "rx", "ry"]) ?? firstNotAbove0(object, ["rx", "ry"]) { return refuse(.hotspotEllipse, words, at: [bad]) }
            area = .ellipse(x: number(object, "x"), y: number(object, "y"), rx: number(object, "rx"), ry: number(object, "ry"))
        case "rect":
            let words = "rect needs \"x\", \"y\", \"w\" and \"h\" as numbers, with \"w\" and \"h\" above 0"
            if let bad = firstNotNumber(object, ["x", "y", "w", "h"]) ?? firstNotAbove0(object, ["w", "h"]) { return refuse(.hotspotRect, words, at: [bad]) }
            area = .rect(x: number(object, "x"), y: number(object, "y"), w: number(object, "w"), h: number(object, "h"))
        default:
            let words = "polygon needs \"points\": \(polygonPointsMin) to \(polygonPointsMax) corners, each [x, y] as numbers"
            guard let points = object["points"]?.list, points.count >= polygonPointsMin, points.count <= polygonPointsMax else {
                return refuse(.hotspotPolygon, words, at: ["points"])
            }
            if let corner = points.firstIndex(where: { point(of: $0) == nil }) { return refuse(.hotspotPolygon, words, at: ["points", String(corner)]) }
            area = .polygon(points.compactMap(point(of:)))
        }

        if area.isOutside { return refuse(.hotspotAreaOutside, "must lie inside the picture, from 0 to 1 across and down") }
        if case .polygon(let points) = area, HotspotGeometry.outlineCrosses(points) {
            return refuse(.hotspotPolygonCrosses, "polygon outline crosses or touches itself", at: ["points"])
        }
        let extent = area.extent
        if extent.width < areaMin || extent.height < areaMin {
            return refuse(.hotspotAreaTooSmall, "is narrower or shorter than \(Int((areaMin * 100).rounded()))% of the picture, too small to tap")
        }
        if extent.width < areaWarn || extent.height < areaWarn {
            let words = "\(name) is narrower or shorter than \(Int((areaWarn * 100).rounded()))% of the picture, hard to tap on a phone"
            return (area, [ImportFinding(.hotspotAreaSmall, words)])
        }
        return (area, [])
    }

    /// The first of these fields that is not a finite number, or nil when they all are.
    private static func firstNotNumber(_ object: JSObject, _ fields: [String]) -> String? {
        fields.first { field in
            guard case .number(let value)? = object[field] else { return true }
            return !value.isFinite
        }
    }

    /// The first of these fields, each already a number, that is not above 0, or nil when they all are.
    private static func firstNotAbove0(_ object: JSObject, _ fields: [String]) -> String? {
        fields.first { !(number(object, $0) > 0) }
    }

    private static func number(_ object: JSObject, _ field: String) -> Double {
        if case .number(let value)? = object[field] { value } else { .nan }
    }

    /// `[x, y]`, both finite numbers.
    private static func point(of value: JSNode) -> HotspotPoint? {
        guard let pair = value.list, pair.count == 2, case .number(let x) = pair[0], case .number(let y) = pair[1], x.isFinite, y.isFinite else { return nil }
        return HotspotPoint(x: x, y: y)
    }
}
