import Foundation
import os

/// Signposts for Instruments (Points of Interest + "Lumen" subsystem): refresh, clustering, summaries,
/// image decode. Free when Instruments isn't recording. Pair with MetricKit (Diagnostics.swift) for
/// field data: hangs, memory peaks, battery.
///
/// To profile on your iPhone: Xcode > Product > Profile > "Time Profiler" or "Animation Hitches",
/// add the "os_signpost" instrument, filter by subsystem "app.lumen".
enum Perf {
    nonisolated(unsafe) static let signposter = OSSignposter(subsystem: "app.lumen", category: .pointsOfInterest)

    struct Interval: @unchecked Sendable {
        let name: StaticString
        let state: OSSignpostIntervalState
    }

    static func begin(_ name: StaticString) -> Interval {
        Interval(name: name, state: signposter.beginInterval(name, id: signposter.makeSignpostID()))
    }

    static func end(_ interval: Interval) {
        signposter.endInterval(interval.name, interval.state)
    }

    static func event(_ name: StaticString) { signposter.emitEvent(name) }
}
