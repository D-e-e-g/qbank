#if canImport(SwiftUI)
import SwiftUI
import Testing
@testable import QBankDesign

@Suite("Component logic")
struct ComponentTests {
    @Test("Timer clock text", arguments: [(758, "12:38"), (300, "5:00"), (59, "0:59"), (5, "0:05"), (0, "0:00"), (-12, "0:00"), (3600, "60:00")])
    func clockText(seconds: Int, text: String) {
        #expect(QBankTimerPill.clockText(seconds) == text)
    }

    @Test("Progress is clamped and rounded", arguments: [(0.41, "41%"), (0.125, "13%"), (0.005, "1%"), (0, "0%"), (1, "100%"), (1.7, "100%"), (-0.3, "0%"), (Double.nan, "0%")])
    func percentText(value: Double, text: String) {
        #expect(QBankProgressPill.percentText(value) == text)
        #expect((0...1).contains(QBankProgressBar.clamped(value)))
    }

    @Test("Every answer status has an icon and a word")
    func statusesNeverRelyOnColor() {
        #expect(QBankAnswerStatus.allCases.map(\.word) == ["Correct", "Partly right", "Missed", "Guessed", "Not answered"])
        #expect(Set(QBankAnswerStatus.allCases.map(\.systemImage)).count == QBankAnswerStatus.allCases.count)
    }

    @Test("VoiceOver hears whether time is running low")
    func timerSpokenText() {
        #expect(QBankTimerPill.spokenText(245, isLow: true).hasSuffix(", running low"))
        #expect(!QBankTimerPill.spokenText(758, isLow: false).contains("low"))
    }

    @Test("Each style scales with its matching Dynamic Type style")
    func dynamicTypeMapping() {
        let expected: [QBankTextStyle: Font.TextStyle] = [
            .largeTitle: .largeTitle, .title1: .title, .title2: .title2, .title3: .title3,
            .headline: .headline, .body: .body, .callout: .callout, .subheadline: .subheadline,
            .footnote: .footnote, .caption1: .caption, .caption2: .caption2,
            .reading: .body, .readingLarge: .body, .readingSmall: .body,
        ]
        for style in QBankTextStyle.allCases {
            #expect(style.textStyle == expected[style], "\(style)")
        }
    }

    @Test("The mark draws the app icon's Q where the icon has it")
    func markGeometry() {
        let icon = QBankMarkShape().path(in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
        let bounds = icon.boundingRect
        // The bowl's left and top, and the tail's far corners: (808.38, 833.93) pushed 73 to each
        // side of the line.
        #expect(abs(bounds.minX - 164.52) < 0.5 && abs(bounds.minY - 138.97) < 0.5, "\(bounds)")
        #expect(abs(bounds.maxX - (808.38 + 73 / 2.squareRoot())) < 0.5, "\(bounds)")
        #expect(abs(bounds.maxY - (833.93 + 73 / 2.squareRoot())) < 0.5, "\(bounds)")
        #expect(icon.contains(CGPoint(x: 201, y: 511)), "the bowl's left side")
        #expect(!icon.contains(CGPoint(x: 507.62, y: 511.27)), "the counter is open")
        #expect(icon.contains(CGPoint(x: 770, y: 796)), "the tail")
        #expect(!icon.contains(CGPoint(x: 100, y: 100)), "the field around it")

        // A 64 point tile scales the same drawing.
        let tile = QBankMarkShape().path(in: CGRect(x: 0, y: 0, width: 64, height: 64)).boundingRect
        #expect(abs(tile.minX - 164.52 / 16) < 0.05 && abs(tile.minY - 138.97 / 16) < 0.05, "\(tile)")
    }

    @Test("Button sizes keep the web heights")
    func buttonSizes() {
        #expect(QBankButtonStyle.Size.large.minHeight == 50)
        #expect(QBankButtonStyle.Size.medium.minHeight == QBankSpacing.rowMin)
        #expect(QBankButtonStyle.Size.small.minHeight == 32)
        #expect(QBankButtonStyle.Size.large.cornerRadius == QBankRadius.sm)
        for size in QBankButtonStyle.Size.allCases {
            #expect(size.minHeight + 2 * size.tapSlop >= QBankSpacing.rowMin, "\(size) tap target")
        }
    }
}
#endif
