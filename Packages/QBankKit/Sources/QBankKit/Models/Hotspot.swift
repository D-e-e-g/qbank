import Foundation

/// A hot spot question: a picture, and the places on it she marks. Every position is a fraction of
/// the picture's width (x) and height (y), from 0 at the top left to 1 at the bottom right, so it
/// holds at any size the picture is drawn.
public struct Hotspot: Sendable, Equatable {
    public let picture: HotspotPicture
    /// One to six places, in the order the notes list them. Each earns one point when she finds it.
    public let spots: [HotspotSpot]

    public init(picture: HotspotPicture, spots: [HotspotSpot]) {
        self.picture = picture
        self.spots = spots
    }

    /// Reads `{ picture, spots }`. Nil when this version cannot draw or grade it: a picture that fails
    /// the picture checks, or an area of a shape it does not know. Throws when a part every hot spot
    /// question has is missing.
    init?(json: JSONValue) throws {
        guard let pictureJSON = json["picture"] else { throw HotspotMissing(field: "picture") }
        guard let spotsJSON = json["spots"]?.arrayValue, !spotsJSON.isEmpty else { throw HotspotMissing(field: "spots") }
        var spots: [HotspotSpot] = []
        for spot in spotsJSON {
            guard let read = try HotspotSpot(json: spot) else { return nil }
            spots.append(read)
        }
        guard let picture = HotspotPicture(json: pictureJSON) else { return nil }
        self.picture = picture
        self.spots = spots
    }

    /// The place a point is in, or nil when it is in none.
    public func spot(at point: HotspotPoint) -> Int? {
        spots.firstIndex { $0.contains(point) }
    }
}

struct HotspotMissing: Error, CustomStringConvertible {
    let field: String
    var description: String { "missing \"\(field)\"" }
}

/// The picture of a hot spot question, checked as a question's images are.
public struct HotspotPicture: Sendable, Equatable {
    public let source: QuestionImage.Source
    /// What the picture shows, read aloud by VoiceOver.
    public let alt: String
    /// Where the picture comes from, shown under it. Nil when the file gives none.
    public let credit: String?

    public init(source: QuestionImage.Source, alt: String, credit: String? = nil) {
        self.source = source
        self.alt = alt
        self.credit = credit
    }

    /// Reads `{ src | svg, alt, credit? }` with the checks a question's images pass. Nil when it fails them.
    init?(json: JSONValue) {
        guard case .object(let object) = json else { return nil }
        guard let alt = object["alt"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !alt.isEmpty else { return nil }
        let credit = object["credit"] ?? .null
        if !credit.isNull, credit.stringValue == nil { return nil }
        guard let source = QuestionImage.Source(src: object["src"] ?? .null, svg: object["svg"] ?? .null) else { return nil }
        self.source = source
        self.alt = alt
        let trimmedCredit = credit.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.credit = trimmedCredit?.isEmpty == false ? trimmedCredit : nil
    }

    /// The picture file's bytes and media type. SVG markup returns its UTF-8 bytes.
    public var file: (mediaType: String, data: Data)? { source.file }
}

/// One right place: its name, the areas that count as it, and why it is right.
public struct HotspotSpot: Sendable, Equatable {
    public let label: String
    /// A mark in any one of them finds the place.
    public let areas: [HotspotArea]
    public let why: String?

    public init(label: String, areas: [HotspotArea], why: String? = nil) {
        self.label = label
        self.areas = areas
        self.why = why
    }

    /// Nil when an area has a shape this version does not know.
    init?(json: JSONValue) throws {
        guard case .object(let object) = json else { throw HotspotMissing(field: "spots") }
        guard let label = object["label"]?.stringValue else { throw HotspotMissing(field: "label") }
        guard let areasJSON = object["areas"]?.arrayValue, !areasJSON.isEmpty else { throw HotspotMissing(field: "areas") }
        var areas: [HotspotArea] = []
        for area in areasJSON {
            guard let read = try HotspotArea(json: area) else { return nil }
            areas.append(read)
        }
        let why = object["why"] ?? .null
        self.label = label
        self.areas = areas
        self.why = why.stringValue
    }

    /// Whether a point is inside one of the place's areas or on its line.
    public func contains(_ point: HotspotPoint) -> Bool {
        areas.contains { $0.contains(point) }
    }
}

/// An area of a right place, in fractions of the picture's width and height.
public enum HotspotArea: Sendable, Equatable {
    /// An oval, or a circle on the picture: its center and its two radii.
    case ellipse(x: Double, y: Double, rx: Double, ry: Double)
    /// A box: its top-left corner, its width and its height.
    case rect(x: Double, y: Double, w: Double, h: Double)
    /// A free outline through its corners, in order.
    case polygon([HotspotPoint])

    /// Nil for a shape this version does not know.
    init?(json: JSONValue) throws {
        guard case .object(let object) = json, let shape = object["shape"]?.stringValue else { throw HotspotMissing(field: "shape") }
        func number(_ field: String) throws -> Double {
            guard case .number(let value)? = object[field] else { throw HotspotMissing(field: field) }
            return value
        }
        switch shape {
        case "ellipse": self = .ellipse(x: try number("x"), y: try number("y"), rx: try number("rx"), ry: try number("ry"))
        case "rect": self = .rect(x: try number("x"), y: try number("y"), w: try number("w"), h: try number("h"))
        case "polygon":
            guard let points = object["points"]?.arrayValue else { throw HotspotMissing(field: "points") }
            self = .polygon(try points.map { try HotspotPoint(json: $0) })
        default: return nil
        }
    }

    /// The smallest box that holds the area, as fractions: for drawing and for VoiceOver.
    public var bounds: (x: Double, y: Double, w: Double, h: Double) {
        switch self {
        case .ellipse(let x, let y, let rx, let ry): (x - rx, y - ry, rx * 2, ry * 2)
        case .rect(let x, let y, let w, let h): (x, y, w, h)
        case .polygon(let corners):
            Self.box(around: corners)
        }
    }

    private static func box(around corners: [HotspotPoint]) -> (x: Double, y: Double, w: Double, h: Double) {
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return (0, 0, 0, 0) }
        return (minX, minY, maxX - minX, maxY - minY)
    }
}

/// A point on the picture: a fraction of its width across and of its height down.
public struct HotspotPoint: Codable, Sendable, Equatable, Hashable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Reads `[x, y]`.
    init(json: JSONValue) throws {
        guard case .array(let pair) = json, pair.count == 2, case .number(let x) = pair[0], case .number(let y) = pair[1] else {
            throw HotspotMissing(field: "points")
        }
        self.x = x
        self.y = y
    }

    /// Written as `[x, y]`, the way the file and the saved answer write a point.
    public init(from decoder: any Decoder) throws {
        var container = try decoder.unkeyedContainer()
        x = try container.decode(Double.self)
        y = try container.decode(Double.self)
        guard container.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "A point is [x, y].")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.unkeyedContainer()
        try container.encode(x)
        try container.encode(y)
    }
}
