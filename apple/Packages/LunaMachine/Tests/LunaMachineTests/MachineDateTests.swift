import Foundation
import Testing
@testable import LunaMachine

struct MachineDateTests {
    @Test func datesWithAndWithoutFractions() {
        #expect(MachineDate.read("2026-12-01T10:00:00Z") == MachineDate.read("2026-12-01T10:00:00.000Z"))
        #expect(MachineDate.read("2026-12-01T10:00:00.500Z")?.timeIntervalSince1970 == 1_796_119_200.5)
        #expect(MachineDate.read("soon") == nil)
        #expect(MachineDate.read(MachineDate.text(Date(timeIntervalSince1970: 1_796_119_200))) == Date(timeIntervalSince1970: 1_796_119_200))
    }
}
