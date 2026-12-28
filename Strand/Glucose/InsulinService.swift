import Combine
import Foundation
import GlucoseKit
#if os(iOS)
import UIKit
#endif

/// Fork only: the insulin log for the app's screens. The widget writes the same file.
@MainActor
final class InsulinService: ObservableObject {
    static let shared = InsulinService()

    @Published private(set) var log = InsulinLog()
    /// The file exists but cannot be read or written.
    @Published private(set) var failed = false
    /// Set by a tap on the widget; the tab shell opens the entry sheet and clears it.
    @Published var entryRequested = false

    private let store: InsulinStore
    private var foreground: AnyCancellable?

    private init() {
        #if os(iOS)
        let shared = InsulinShared.store
        #else
        let shared: InsulinStore? = nil
        #endif
        let own = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        store = shared ?? InsulinStore(folder: own.appendingPathComponent("Insulin", isDirectory: true))
        reload()
        #if os(iOS)
        foreground = NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.reload() }
        #endif
    }

    func reload() {
        do {
            let stored = try store.load()
            if stored != log { log = stored }
            if failed { failed = false }
        } catch {
            if !failed { failed = true }
        }
    }

    /// Returns false when nothing could be saved.
    @discardableResult
    func change(_ change: (inout InsulinLog) -> Void) -> Bool {
        do {
            log = try store.update(change)
            failed = false
        } catch {
            failed = true
            return false
        }
        #if os(iOS)
        InsulinShared.reloadWidget()
        #endif
        return true
    }
}
