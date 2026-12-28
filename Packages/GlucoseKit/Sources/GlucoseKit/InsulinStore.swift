import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The insulin log as one file. App and widget are separate processes that both write it, so a change
/// reads, edits and writes under a file lock.
public struct InsulinStore: Sendable {
    public let url: URL

    public init(folder: URL) {
        url = folder.appendingPathComponent("insulin.json")
    }

    /// A missing file is an empty log. An unreadable one is an error, never an empty log: that would show
    /// no active insulin, and the next change would overwrite every dose.
    public func load() throws -> InsulinLog {
        do {
            return try JSONDecoder().decode(InsulinLog.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return InsulinLog()
        }
    }

    @discardableResult
    public func update(_ change: (inout InsulinLog) -> Void) throws -> InsulinLog {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let lock = open(folder.appendingPathComponent("insulin.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { flock(lock, LOCK_UN) }
        var log = try load()
        let before = log
        change(&log)
        if log != before {
            try JSONEncoder().encode(log).write(to: url, options: .atomic)
        }
        return log
    }
}
