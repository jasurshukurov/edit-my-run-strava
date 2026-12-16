import Foundation

public enum Demo {
    public enum Scenario: String, CaseIterable, Identifiable {
        case full = "Full recording"
        case partial = "Partial recording"
        public var id: Self { self }
        public var filename: String { self == .full ? "Bay Loop.fit" : "Ridge Run.fit" }
        public var summary: String {
            self == .full ? "1.10 mi recorded over the full 31:12." : "1.10 mi recorded before the watch stopped."
        }
    }

    public static func data(_ scenario: Scenario) -> Data {
        var payload: [UInt8] = []
        func bytes(_ value: UInt64, size: Int) -> [UInt8] {
            (0..<size).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }
        func define(_ local: UInt8, _ global: UInt64, _ fields: [(UInt8, UInt8, UInt8)], developer: Bool = false) {
            payload += [(developer ? 0x60 : 0x40) | local, 0, 0] + bytes(global, size: 2) + [UInt8(fields.count)]
            payload += fields.flatMap { [$0.0, $0.1, $0.2] }
            if developer { payload += [1, 0, 2, 0] }
        }
        func add(_ local: UInt8, _ values: [(UInt64, Int)]) {
            payload.append(local)
            for (value, size) in values { payload += bytes(value, size: size) }
        }
        func coordinate(_ degrees: Double) -> UInt64 {
            UInt64(UInt32(bitPattern: Int32((degrees / 180 * 2_147_483_648).rounded())))
        }

        let full = scenario == .full
        let start: UInt64 = full ? 1_147_333_200 : 1_147_160_400
        let elapsed: UInt64 = full ? 1872 : 652
        let timer: UInt64 = full ? 1830 : 652
        let total: UInt64 = 177_028
        let count: UInt64 = full ? 105 : 40
        let calories: UInt64 = full ? 305 : 104
        define(0, 0, [(0,1,0), (1,2,0x84), (2,2,0x84), (4,4,0x86)])
        add(0, [(4,1), (255,2), (0,2), (start,4)])
        if full {
            define(6, 207, [(1,16,0x0D), (3,1,2)])
            payload += [6] + Array("PacefolioDemoApp".utf8) + [0]
            define(7, 206, [(0,1,2), (1,1,2), (2,1,2), (3,12,7), (8,6,7)])
            payload += [7, 0, 0, 0x84] + Array("demo_metric".utf8) + [0] + Array("units".utf8) + [0]
        }
        define(1, 21, [(253,4,0x86), (0,1,0), (1,1,0)])
        add(1, [(start,4),(0,1),(0,1)])
        define(2, 20, [(253,4,0x86), (0,4,0x85), (1,4,0x85), (2,2,0x84), (3,1,2),
                       (4,1,2), (5,4,0x86), (6,2,0x84), (73,4,0x86)], developer: full)
        for index in 0...count {
            let fraction = Double(index) / Double(count)
            let angle = fraction * Double.pi * (full ? 1.83 : 0.70)
            let time = start + elapsed * index / count
            if full && index == 52 { add(1, [(start + elapsed / 2 - 21,4), (0,1), (1,1)]) }
            if full && index == 54 { add(1, [(start + elapsed / 2 + 21,4), (0,1), (0,1)]) }
            let latitude = 37.803 + sin(angle) * 0.0026
            let longitude = -122.451 + cos(angle) * 0.0047 + sin(angle * 3) * 0.00055
            let speed = UInt64(2330 + Int(sin(angle * 6) * 310))
            let altitude = UInt64(2590 + Int(sin(angle * 1.9) * 76))
            let heartRate = UInt64(108 + Int(fraction * 41) + Int(sin(angle * 4) * 6))
            add(2, [(time,4), (coordinate(latitude),4), (coordinate(longitude),4), (altitude,2),
                    (full ? heartRate : 255,1), (full ? 83 : 255,1), (total * index / count,4), (speed,2), (speed,4)])
            if full { payload += bytes(index + 200, size: 2) }
        }
        add(1, [(start + elapsed,4), (0,1), (4,1)])
        define(3, 19, [(253,4,0x86), (2,4,0x86), (7,4,0x86), (8,4,0x86), (9,4,0x86),
                       (11,2,0x84), (13,2,0x84), (25,1,0), (110,4,0x86)])
        let lapCount: UInt64 = full ? 2 : 1
        for index in 0..<lapCount {
            let lapStart = start + elapsed * index / lapCount
            let lapEnd = start + elapsed * (index + 1) / lapCount
            add(3, [(lapEnd,4), (lapStart,4), ((lapEnd-lapStart)*1000,4), (timer*1000/lapCount,4),
                    (total/lapCount,4), (calories * (index + 1) / lapCount - calories * index / lapCount,2),
                    (2400,2), (1,1), (2400,4)])
        }
        define(4, 18, [(253,4,0x86), (2,4,0x86), (5,1,0), (6,1,0), (7,4,0x86), (8,4,0x86), (9,4,0x86),
                       (11,2,0x84), (14,2,0x84), (15,2,0x84), (26,2,0x84), (124,4,0x86)])
        add(4, [(start+elapsed,4), (start,4), (1,1), (0,1), (elapsed*1000,4), (timer*1000,4),
                (total,4), (calories,2), (2400,2), (2640,2), (lapCount,2), (2400,4)])
        define(5, 34, [(253,4,0x86), (0,4,0x86), (1,2,0x84), (2,1,0), (5,4,0x86)])
        add(5, [(start+elapsed,4), (timer*1000,4), (1,2), (0,1), (start+elapsed-28_800,4)])
        var file: [UInt8] = [14, 32, 0x64, 0x08]
        file += bytes(UInt64(payload.count), size: 4)
        file += Array(".FIT".utf8)
        file += bytes(UInt64(FIT.crc(file)), size: 2)
        file += payload
        file += bytes(UInt64(FIT.crc(file)), size: 2)
        return Data(file)
    }
}
