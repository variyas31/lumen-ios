import Foundation
import MetricKit

/// Receives crash, hang, CPU and disk-write diagnostics from iOS (MetricKit) and keeps the newest
/// few on this iPhone. No third-party crash reporter and nothing uploaded: the user shares them
/// from Settings > Diagnostics if they choose. Payloads arrive at most daily (or on next launch
/// for crashes) and on any queue, so all state is behind a lock.
final class DiagnosticsCollector: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = DiagnosticsCollector()

    private let lock = NSLock()
    private var started = false
    private let maxReports = 10

    private var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Lumen/Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !started else { return }
        started = true
        MXMetricManager.shared.add(self)
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        lock.lock()
        defer { lock.unlock() }
        for payload in payloads {
            let crashes = payload.crashDiagnostics?.count ?? 0
            let hangs = payload.hangDiagnostics?.count ?? 0
            let kind = crashes > 0 ? "crash" : hangs > 0 ? "hang" : "diagnostic"
            let name = "\(kind)-\(Int(payload.timeStampEnd.timeIntervalSince1970)).json"
            try? payload.jsonRepresentation().write(to: directory.appendingPathComponent(name), options: .atomic)
        }
        pruneLocked()
    }

    func reportCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return files().count
    }

    func combinedReports(maxBytes: Int) -> String {
        lock.lock()
        defer { lock.unlock() }
        var out = ""
        for url in files() {
            guard let data = try? Data(contentsOf: url) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            if out.utf8.count + text.utf8.count > maxBytes { break }
            out += "\n=== \(url.lastPathComponent) ===\n" + text
        }
        return out.isEmpty ? "No crash or hang reports." : out
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        for url in files() { try? FileManager.default.removeItem(at: url) }
    }

    private func files() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func pruneLocked() {
        for url in files().dropFirst(maxReports) { try? FileManager.default.removeItem(at: url) }
    }
}
