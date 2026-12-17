#if !APPSTORE
import Foundation
import CoreGraphics
import Testing
import LunaMachine
@testable import Luna

@Suite struct ChartHoverTests {
    private func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0) -> Date { OpsSeries.date(String(format: "%04d-%02d-%02d", y, m, d))!.addingTimeInterval(Double(h) * 3600) }
    private var week: [Date] { (1...7).map { utc(2026, 3, $0) } }

    // MARK: One definition of a day

    @Test func aDayIsTheUTCDayInAnyTimeZone() {
        let late = utc(2026, 3, 5, 23), early = utc(2026, 3, 5, 1)
        #expect(ChartHover.start(of: late) == utc(2026, 3, 5) && ChartHover.start(of: early) == utc(2026, 3, 5))
        for zone in ["America/Sao_Paulo", "Pacific/Auckland", "UTC"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(identifier: zone)!
            // What a Chart bins by when it is not told: it moves with the zone, ours doesn't.
            if zone != "UTC" { #expect(calendar.startOfDay(for: early) != utc(2026, 3, 5), "the fault this replaces, in \(zone)") }
        }
        #expect(ChartHover.middle(of: utc(2026, 3, 5)) == utc(2026, 3, 5, 12))
    }

    // MARK: The fixed scales

    @Test func theXDomainIsTheDaysFromTheFirstStartToTheLastEnd() {
        let domain = ChartHover.xDomain(days: week.shuffled())
        #expect(domain.lowerBound == utc(2026, 3, 1) && domain.upperBound == utc(2026, 3, 8))
        #expect(ChartHover.xDomain(days: week) == domain, "it takes the days and nothing else: no hovered day can move it")
        #expect(ChartHover.xDomain(days: []).upperBound > ChartHover.xDomain(days: []).lowerBound)
    }

    @Test func theLastDaysBandStaysInsideTheDomain() {
        let domain = ChartHover.xDomain(days: week)
        let band = ChartHover.band(of: week[6], width: 700, domain: domain)
        #expect(band.upperBound == 700 && band.lowerBound == 600)
        let first = ChartHover.band(of: week[0], width: 700, domain: domain)
        #expect(first.lowerBound == 0 && first.upperBound == 100)
        #expect(abs(ChartHover.x(of: ChartHover.middle(of: week[3]), width: 700, domain: domain) - 350) < 0.001)
    }

    @Test func theYTopIsANiceNumberAboveEverythingDrawn() {
        #expect(ChartHover.yTop([]) == 1 && ChartHover.yTop([0]) == 1)
        #expect(ChartHover.yTop([14]) == 15 && ChartHover.yTop([3, 7.2]) == 8 && ChartHover.yTop([100]) == 100)
        let stacked = OpsCharts.Stacked(rows: [
            .init(date: week[0], day: "a", series: "x", value: 4), .init(date: week[0], day: "a", series: "y", value: 3),
            .init(date: week[1], day: "b", series: "x", value: 5),
        ], names: ["x", "y"])
        #expect(ChartHover.stackedTop(stacked, rules: []) == 8, "the day's columns are summed")
        #expect(ChartHover.stackedTop(stacked, rules: [20, nil]) == 20, "a limit above the columns is inside the scale")
        #expect(ChartHover.stackedTop(stacked, rules: [nil, 2]) == 8)
    }

    // MARK: The pointer

    @Test func aPointerInTheGapBetweenTwoColumnsGivesTheNearerDay() {
        let days = [week[0], week[2], week[6]]
        let domain = ChartHover.xDomain(days: days)
        let width: CGFloat = 700, per = width / 7
        #expect(ChartHover.day(atX: per * 0.5, width: width, domain: domain, days: days) == week[0])
        #expect(ChartHover.day(atX: per * 1.4, width: width, domain: domain, days: days) == week[0], "the gap day before the third")
        #expect(ChartHover.day(atX: per * 1.9, width: width, domain: domain, days: days) == week[2])
        #expect(ChartHover.day(atX: per * 4.4, width: width, domain: domain, days: days) == week[2])
        #expect(ChartHover.day(atX: per * 5.1, width: width, domain: domain, days: days) == week[6])
    }

    @Test func aPointerOutsideThePlotGivesNone() {
        let domain = ChartHover.xDomain(days: week)
        #expect(ChartHover.day(atX: -1, width: 700, domain: domain, days: week) == nil)
        #expect(ChartHover.day(atX: 701, width: 700, domain: domain, days: week) == nil)
        #expect(ChartHover.day(atX: 0, width: 700, domain: domain, days: week) == week[0] && ChartHover.day(atX: 700, width: 700, domain: domain, days: week) == week[6])
        #expect(ChartHover.day(atX: 10, width: 0, domain: domain, days: week) == nil && ChartHover.day(atX: 10, width: 700, domain: domain, days: []) == nil)
    }

    @Test func theSameDayIsFoundInAnyTimeZone() {
        let domain = ChartHover.xDomain(days: week)
        let before = ChartHover.day(atX: 350, width: 700, domain: domain, days: week)
        for zone in ["America/Sao_Paulo", "Asia/Tokyo"] {
            let saved = NSTimeZone.default
            NSTimeZone.default = TimeZone(identifier: zone)!
            defer { NSTimeZone.default = saved }
            #expect(ChartHover.day(atX: 350, width: 700, domain: domain, days: week) == before && before == week[3])
            #expect(ChartHover.band(of: week[3], width: 700, domain: domain) == 300...400)
        }
    }

    // MARK: The card

    @Test func theCardSitsBesideTheBandInsideTheChartAndNotUnderThePointer() {
        let bounds = CGRect(x: 0, y: 0, width: 700, height: 150), card = CGSize(width: 180, height: 80)
        let middle = ChartHover.cardOrigin(beside: CGRect(x: 300, y: 0, width: 100, height: 150), card: card, in: bounds, pointer: CGPoint(x: 350, y: 60))
        #expect(middle == CGPoint(x: 410, y: 0), "to the right of the band, at the top")
        let last = ChartHover.cardOrigin(beside: CGRect(x: 600, y: 0, width: 100, height: 150), card: card, in: bounds, pointer: CGPoint(x: 650, y: 60))
        #expect(last.x + card.width <= 700 && last.x + card.width <= 590, "left of the last band")
        let first = ChartHover.cardOrigin(beside: CGRect(x: 0, y: 0, width: 100, height: 150), card: card, in: bounds, pointer: CGPoint(x: 50, y: 60))
        #expect(first.x >= 100)
        let far = ChartHover.cardOrigin(beside: CGRect(x: 300, y: 0, width: 100, height: 150), card: card, in: bounds, pointer: CGPoint(x: 450, y: 40))
        #expect(!CGRect(origin: far, size: card).insetBy(dx: -4, dy: -4).contains(CGPoint(x: 450, y: 40)), "a pointer snapped from far away is not covered")
        let tall = ChartHover.cardOrigin(beside: CGRect(x: 300, y: 0, width: 100, height: 60), card: CGSize(width: 180, height: 200), in: bounds, pointer: .zero)
        #expect(tall.y == 0, "a card taller than the chart starts at its top")
    }

    // MARK: Rows, points and cells

    @Test func aPointerBetweenTwoRowsGivesTheNearerRow() {
        let rows: [(id: String, minY: CGFloat, maxY: CGFloat)] = [("a", 0, 20), ("b", 27, 47), ("c", 54, 74)]
        #expect(ChartHover.row(atY: 10, in: rows) == "a" && ChartHover.row(atY: 40, in: rows) == "b")
        #expect(ChartHover.row(atY: 22, in: rows) == "a" && ChartHover.row(atY: 25, in: rows) == "b", "the gap goes to the nearer row, never to none")
        #expect(ChartHover.row(atY: -1, in: rows) == nil && ChartHover.row(atY: 75, in: rows) == nil && ChartHover.row(atY: 5, in: []) == nil)
    }

    @Test func theNearestPointWinsAnywhereInsideTheList() {
        let points: [(id: String, point: CGPoint)] = [("a", CGPoint(x: 10, y: 10)), ("b", CGPoint(x: 200, y: 10)), ("c", CGPoint(x: 100, y: 40))]
        #expect(ChartHover.nearest(to: CGPoint(x: 20, y: 12), in: points) == "a")
        #expect(ChartHover.nearest(to: CGPoint(x: 150, y: 20), in: points) == "b")
        #expect(ChartHover.nearest(to: CGPoint(x: 100, y: 100), in: points) == "c")
        #expect(ChartHover.nearest(to: .zero, in: []) == nil)
    }

    @Test func aGridCellIsFoundByPitchSoGapsBelongToACell() {
        let cell = ChartHover.cell(at: CGPoint(x: 31, y: 7), origin: CGPoint(x: 28, y: 0), pitch: CGSize(width: 20, height: 15), rows: 7, columns: 24)
        #expect(cell?.row == 0 && cell?.column == 0)
        let gap = ChartHover.cell(at: CGPoint(x: 28 + 19.5, y: 14.5), origin: CGPoint(x: 28, y: 0), pitch: CGSize(width: 20, height: 15), rows: 7, columns: 24)
        #expect(gap?.row == 0 && gap?.column == 0)
        let last = ChartHover.cell(at: CGPoint(x: 28 + 24 * 20 - 1, y: 7 * 15 - 1), origin: CGPoint(x: 28, y: 0), pitch: CGSize(width: 20, height: 15), rows: 7, columns: 24)
        #expect(last?.row == 6 && last?.column == 23)
        #expect(ChartHover.cell(at: CGPoint(x: 10, y: 5), origin: CGPoint(x: 28, y: 0), pitch: CGSize(width: 20, height: 15), rows: 7, columns: 24) == nil, "the day names are not a cell")
        #expect(ChartHover.cell(at: CGPoint(x: 100, y: 7 * 15), origin: CGPoint(x: 28, y: 0), pitch: CGSize(width: 20, height: 15), rows: 7, columns: 24) == nil)
    }

    // MARK: A row's card

    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    private let card = CGSize(width: 150, height: 50)

    @Test func aRowAtTheTopOfAListGetsItsCardBelowItInsideTheList() {
        let list = CGRect(x: 0, y: 0, width: 400, height: 100)
        let origin = ChartHover.rowCardOrigin(row: CGRect(x: 0, y: 0, width: 400, height: 20), card: card, list: list, bounds: bounds, pointerX: 50)
        #expect(origin == CGPoint(x: 30, y: 24))
    }

    @Test func aRowAtTheBottomGetsItAboveIt() {
        let list = CGRect(x: 0, y: 0, width: 400, height: 100)
        let origin = ChartHover.rowCardOrigin(row: CGRect(x: 0, y: 80, width: 400, height: 20), card: card, list: list, bounds: bounds, pointerX: 50)
        #expect(origin == CGPoint(x: 30, y: 26))
    }

    @Test func aListOfOneRowGetsItAboveInsideTheBoundsAndNeverOverTheRow() {
        let row = CGRect(x: 0, y: 100, width: 400, height: 20)
        let origin = ChartHover.rowCardOrigin(row: row, card: card, list: row, bounds: bounds, pointerX: 380)
        #expect(origin == CGPoint(x: 250, y: 46), "x is held inside the bounds")
        #expect(!CGRect(origin: origin, size: card).intersects(row))
        let top = CGRect(x: 0, y: 0, width: 400, height: 20)
        let first = ChartHover.rowCardOrigin(row: top, card: card, list: top, bounds: bounds, pointerX: 10)
        #expect(first == CGPoint(x: 0, y: 24), "no room above: below, outside its own card")
    }

    @Test func aCardTallerThanTheRoomBelowGoesWhereThereIsRoom() {
        let tall = CGSize(width: 150, height: 250), list = CGRect(x: 0, y: 0, width: 400, height: 220), row = CGRect(x: 0, y: 200, width: 400, height: 20)
        let roomy = CGRect(x: 0, y: 0, width: 400, height: 600)
        #expect(ChartHover.rowCardOrigin(row: row, card: tall, list: list, bounds: roomy, pointerX: 100).y == 224, "below, past the bottom of its own card")
        let cramped = ChartHover.rowCardOrigin(row: row, card: tall, list: list, bounds: bounds, pointerX: 100)
        #expect(cramped.y >= 0 && cramped.y + 250 <= 300, "inside the bounds even when it must cover the row")
    }
}
#endif
