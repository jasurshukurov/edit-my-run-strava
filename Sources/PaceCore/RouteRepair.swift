import Foundation
import CoreLocation

public enum RouteChange: Equatable {
    case move(index: Int, latitude: Double, longitude: Double)
    case exclude(ClosedRange<Int>)
}

extension Editing {
    public static func repairRoute(_ source: Revision, changes: [RouteChange]) throws -> Revision {
        guard source.kind != .manual, !changes.isEmpty else {
            throw WorkoutError.invalid("Choose a recorded point to correct.")
        }
        var workout = source.workout
        for change in changes {
            switch change {
            case let .move(i, lat, lon):
                guard workout.samples.indices.contains(i), workout.samples[i].latitude != nil,
                      workout.samples[i].longitude != nil, (-90...90).contains(lat), (-180...180).contains(lon) else {
                    throw WorkoutError.invalid("Select an existing GPS point and a valid location.")
                }
                workout.samples[i].latitude = lat
                workout.samples[i].longitude = lon
                workout.samples[i].positionOrigin = .userEntered
            case let .exclude(range):
                guard range.lowerBound >= 0, range.upperBound < workout.samples.count else {
                    throw WorkoutError.invalid("Choose a section inside the recording.")
                }
                for i in range where workout.samples[i].latitude != nil && workout.samples[i].longitude != nil {
                    workout.samples[i].latitude = nil
                    workout.samples[i].longitude = nil
                    workout.samples[i].positionOrigin = .userEntered
                }
            }
        }
        guard workout.samples != source.workout.samples,
              workout.samples.contains(where: { $0.latitude != nil && $0.longitude != nil }) else {
            throw WorkoutError.invalid("Keep at least one recorded position and make a change.")
        }
        var result = Revision(workout: workout, kind: .correction, parent: source.id)
        result.reconstruction = source.reconstruction
        result.edit = source.edit ?? Correction(basis: source.basis)
        result.basis = source.basis
        result.distanceOrigin = source.distanceOrigin
        result.calorieOrigin = source.calorieOrigin
        result.seriesOrigin = source.seriesOrigin
        result.timelineEdit = source.timelineEdit
        return result
    }

    // Propose only isolated out-and-back jumps inside continuous recorded sections.
    public static func suspectPositions(_ workout: Workout) -> [Int] {
        let threshold: Double = [.walk, .hike, .swim].contains(workout.sport) ? 5 : workout.sport == .run ? 12 : 35
        var result: [Int] = []
        for section in gpsSections(workout) where section.indices.count > 2 {
            let ids = section.indices
            for offset in 1..<(ids.count - 1) {
                let a = workout.samples[ids[offset - 1]], b = workout.samples[ids[offset]], c = workout.samples[ids[offset + 1]]
                guard let ta = a.time, let tb = b.time, let tc = c.time else { continue }
                let ab = geodesic(a,b), bc = geodesic(b,c)
                if ab > max(40, threshold * tb.timeIntervalSince(ta)),
                   bc > max(40, threshold * tc.timeIntervalSince(tb)),
                   geodesic(a,c) < (ab + bc) * 0.25 { result.append(ids[offset]) }
            }
        }
        return result
    }
}

extension Workout {
    public var editedPositions: Int { samples.lazy.filter { $0.positionOrigin == .userEntered }.count }
}

extension FIT {
    public func editedRevision(_ revision: Revision) throws -> ExportArtifact {
        guard let edit = revision.edit, revision.kind == .correction, revision.timelineEdit == nil else {
            throw WorkoutError.unsupported("This version needs a rebuilt file. Use the filtered FIT or JSON export.")
        }
        let base = try edited(edit)
        guard revision.workout.editedPositions > 0 else { return base }
        let records = messages.filter { $0.global == 20 }
        guard records.count == revision.workout.samples.count else { throw WorkoutError.invalid("The GPS timeline changed.") }
        var output = Array(base.data)
        var expected = try FIT(base.data).workout
        for (i, sample) in revision.workout.samples.enumerated() where sample.positionOrigin == .userEntered {
            guard expected.samples[i].time == sample.time, expected.samples[i].latitude != nil,
                  expected.samples[i].longitude != nil else { throw WorkoutError.invalid("The GPS timestamps no longer align.") }
            func patch(_ field: UInt8, degrees: Double?) throws -> Double? {
                guard let target = records[i].fields[field], target.field.type == 0x85, target.field.size == 4 else {
                    throw WorkoutError.unsupported("This GPS field cannot be patched. Use filtered FIT or GPX.")
                }
                var raw = Int32.max
                if let degrees {
                    let scaled = ((degrees == 180 ? -180 : degrees) * 2_147_483_648 / 180).rounded()
                    guard let value = Int32(exactly: scaled), value != Int32.max else {
                        throw WorkoutError.invalid("Coordinate outside the FIT range.")
                    }
                    raw = value
                }
                for byte in 0..<4 {
                    output[target.offset + byte] = UInt8(truncatingIfNeeded: raw >> (8 * (target.bigEndian ? 3 - byte : byte)))
                }
                return raw == Int32.max ? nil : Double(raw) * 180 / 2_147_483_648
            }
            expected.samples[i].latitude = try patch(0, degrees: sample.latitude)
            expected.samples[i].longitude = try patch(1, degrees: sample.longitude)
        }
        let crc = Self.crc(output.prefix(primaryEnd))
        output[primaryEnd] = UInt8(truncatingIfNeeded: crc)
        output[primaryEnd + 1] = UInt8(crc >> 8)
        let data = Data(output)
        guard try FIT(data).workout == expected else { throw WorkoutError.invalid("GPS validation failed.") }
        return ExportArtifact(data: data, disclosures: [Self.positionWarning] + base.disclosures.dropFirst() +
            ["Source summary positions, bounding boxes and vendor fields may retain original locations. Use filtered FIT to omit these fields."])
    }
    public static let positionWarning = "Includes user-edited positions. Removed positions leave gaps. Some services may connect the points or recalculate distance. Timestamps and sensors stay on their original timeline."
}
