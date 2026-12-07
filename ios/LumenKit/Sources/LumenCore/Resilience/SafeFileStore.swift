import Foundation

/// Crash-safe JSON persistence with a last-known-good backup.
///
/// Save: encode -> write `name.tmp` -> verify it decodes -> current file becomes `name.bak` ->
/// tmp moves into place. A crash or power loss at any step leaves a complete file behind.
/// Load: primary -> (if corrupt) quarantine it and try the backup -> (if that fails) defaults.
/// Never throws at the caller and never crash-loops on a bad file; it reports what happened.
public struct SafeFileStore: Sendable {
    public enum LoadOutcome: Sendable, Equatable {
        case loaded
        case missing                         // first launch
        case recoveredFromBackup(String)     // primary was corrupt; reason
        case reset(String)                   // both unusable; started from defaults
    }
    public enum SaveError: Error, Sendable, Equatable {
        case encodingFailed(String)
        case verificationFailed
        case diskFull
        case writeFailed(String)
    }

    public let directory: URL
    public var maxQuarantined = 3

    public init(directory: URL) {
        self.directory = directory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func url(_ name: String) -> URL { directory.appendingPathComponent(name) }

    public func load<T: Codable>(_ type: T.Type, name: String) -> (value: T?, outcome: LoadOutcome) {
        let fm = FileManager.default
        let primary = url(name), backup = url(name + ".bak")
        let primaryExists = fm.fileExists(atPath: primary.path)
        if primaryExists {
            switch decode(T.self, at: primary) {
            case .success(let v): return (v, .loaded)
            case .failure(let error):
                quarantine(primary, name: name)
                if let v = try? decode(T.self, at: backup).get() {
                    _ = try? save(v, name: name)               // restore so the next launch is clean
                    return (v, .recoveredFromBackup(Self.describe(error)))
                }
                return (nil, .reset(Self.describe(error)))
            }
        }
        // Primary missing but a backup exists: the crash happened mid-save.
        if let v = try? decode(T.self, at: backup).get() {
            _ = try? save(v, name: name)
            return (v, .recoveredFromBackup("primary file missing"))
        }
        return (nil, .missing)
    }

    @discardableResult
    public func save<T: Codable>(_ value: T, name: String) throws -> Int {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data: Data
        do { data = try encoder.encode(value) } catch { throw SaveError.encodingFailed(Self.describe(error)) }
        // Verify before replacing anything: a file we can't read back must never overwrite a good one.
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard (try? decoder.decode(T.self, from: data)) != nil else { throw SaveError.verificationFailed }

        let fm = FileManager.default
        let primary = url(name), backup = url(name + ".bak"), tmp = url(name + ".tmp")
        do {
            try data.write(to: tmp, options: Self.writeOptions)
        } catch {
            try? fm.removeItem(at: tmp)
            throw Self.isDiskFull(error) ? SaveError.diskFull : SaveError.writeFailed(Self.describe(error))
        }
        do {
            if fm.fileExists(atPath: primary.path) {
                try? fm.removeItem(at: backup)
                try fm.moveItem(at: primary, to: backup)
            }
            try fm.moveItem(at: tmp, to: primary)
        } catch {
            // Put the backup back if the swap failed half-way.
            if !fm.fileExists(atPath: primary.path), fm.fileExists(atPath: backup.path) { try? fm.copyItem(at: backup, to: primary) }
            try? fm.removeItem(at: tmp)
            throw SaveError.writeFailed(Self.describe(error))
        }
        return data.count
    }

    public func remove(name: String) {
        for suffix in ["", ".bak", ".tmp"] { try? FileManager.default.removeItem(at: url(name + suffix)) }
    }

    /// Moves a corrupt file aside for diagnosis, keeping only the newest few.
    func quarantine(_ file: URL, name: String) {
        let fm = FileManager.default
        let dest = url("\(name).corrupt-\(Int(Date().timeIntervalSince1970))")
        try? fm.removeItem(at: dest)
        try? fm.moveItem(at: file, to: dest)
        let prefix = "\(name).corrupt-"
        let old = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }
            .sorted(by: >)
        for stale in old.dropFirst(maxQuarantined) { try? fm.removeItem(at: url(stale)) }
    }

    private func decode<T: Decodable>(_ type: T.Type, at file: URL) -> Result<T, any Error> {
        Result {
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(T.self, from: data)
        }
    }

    static var writeOptions: Data.WritingOptions {
        #if os(iOS)
        // Readable after first unlock so background refresh can use it; encrypted at rest otherwise.
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }

    static func isDiskFull(_ error: any Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteOutOfSpaceError { return true }
        if ns.domain == NSPOSIXErrorDomain && ns.code == 28 { return true }   // ENOSPC
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError { return isDiskFull(underlying) }
        return false
    }

    static func describe(_ error: any Error) -> String {
        if let d = error as? DecodingError {
            switch d {
            case .dataCorrupted(let c): return "corrupted: \(c.debugDescription)"
            case .keyNotFound(let k, _): return "missing field \(k.stringValue)"
            case .typeMismatch(_, let c): return "type mismatch at \(c.codingPath.map(\.stringValue).joined(separator: "."))"
            case .valueNotFound(_, let c): return "missing value at \(c.codingPath.map(\.stringValue).joined(separator: "."))"
            @unknown default: return "decoding error"
            }
        }
        return String(describing: error).prefix(200).description
    }
}
