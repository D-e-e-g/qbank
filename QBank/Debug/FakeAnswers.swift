#if DEBUG
import QBankKit

/// Answers to the invented questions, made from each question's own key: the right one, a wrong
/// one, and a partly right one where the format allows it.
nonisolated enum FakeAnswers {
    static func right(_ body: QuestionBody) -> AnswerResponse? {
        switch body {
        case .single(let options): options.firstIndex(where: \.isCorrect).map { .single(choice: $0) }
        case .priority(let options): options.firstIndex(where: \.isCorrect).map { .priority(choice: $0) }
        case .sata(let options): .sata(picks: options.indices.filter { options[$0].isCorrect })
        case .highlight(let segments): .highlight(picks: segments.indices.filter { segments[$0].isCorrect })
        case .order(let items): .order(positions: Array(items.indices))
        case .match(let pairs, _): .match(choices: pairs.map(\.right))
        case .matrix(_, let rows): .matrix(choices: rows.map(\.answer))
        case .matrixmulti(_, let rows): .matrixmulti(choices: rows.map(\.answers))
        case .cloze(let cloze): .cloze(choices: cloze.blanks.map(\.answer))
        case .hotspot(let hotspot): .hotspot(marks: hotspot.spots.compactMap { $0.areas.first.map(Self.inside) })
        case .unsupported: nil
        }
    }

    static func wrong(_ body: QuestionBody) -> AnswerResponse? {
        switch body {
        case .single(let options): options.firstIndex { !$0.isCorrect }.map { .single(choice: $0) }
        case .priority(let options): options.firstIndex { !$0.isCorrect }.map { .priority(choice: $0) }
        case .sata(let options): options.firstIndex { !$0.isCorrect }.map { .sata(picks: [$0]) }
        case .highlight(let segments): segments.firstIndex { !$0.isCorrect }.map { .highlight(picks: [$0]) }
        case .order(let items): .order(positions: Array(items.indices.reversed()))
        case .match(let pairs, _): .match(choices: pairs.indices.map { pairs[(($0 + 1) % pairs.count)].right })
        case .matrix(let columns, let rows): .matrix(choices: rows.map { row in columns.first { $0 != row.answer } ?? row.answer })
        case .matrixmulti(let columns, let rows):
            .matrixmulti(choices: rows.map { row in columns.first { !row.answers.contains($0) }.map { [$0] } ?? [] })
        case .cloze(let cloze): .cloze(choices: cloze.blanks.map { ($0.answer + 1) % max(1, $0.options.count) })
        case .hotspot(let hotspot): Self.outside(hotspot).map { point in .hotspot(marks: hotspot.spots.map { _ in point }) }
        case .unsupported: nil
        }
    }

    /// Partly right where the format gives points per part; a wrong answer otherwise.
    static func partly(_ body: QuestionBody) -> AnswerResponse? {
        switch body {
        case .sata(let options):
            let right = options.indices.filter { options[$0].isCorrect }
            return .sata(picks: Array(right.dropLast()))
        case .matrix(let columns, let rows):
            return .matrix(choices: rows.enumerated().map { index, row in index == 0 ? (columns.first { $0 != row.answer } ?? row.answer) : row.answer })
        case .hotspot(let hotspot) where hotspot.spots.count > 1:
            guard case .hotspot(let marks)? = right(body), let miss = outside(hotspot) else { return wrong(body) }
            return .hotspot(marks: [miss] + marks.dropFirst())
        default:
            return wrong(body)
        }
    }

    /// The middle of an area's box, which is inside every shape the fake questions use.
    private static func inside(_ area: HotspotArea) -> HotspotPoint {
        let box = area.bounds
        return HotspotPoint(x: box.x + box.w / 2, y: box.y + box.h / 2)
    }

    /// A point on the picture in none of its places, from a grid across it.
    private static func outside(_ hotspot: Hotspot) -> HotspotPoint? {
        let grid = stride(from: 0.05, through: 0.95, by: 0.05)
        return grid.lazy.flatMap { y in grid.lazy.map { x in HotspotPoint(x: x, y: y) } }.first { hotspot.spot(at: $0) == nil }
    }
}
#endif
