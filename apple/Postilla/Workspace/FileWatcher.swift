#if os(macOS)
import Foundation

/// Calls `onChange` (on the main queue) shortly after a file is written, replaced or
/// removed by anyone, including us: the caller tells its own saves apart.
///
/// Apps often save by writing a new file and renaming it over the old one, which ends a
/// watch on the old file, so the watch then moves to whatever is at the path, waiting a
/// while for it to appear.
final class FileWatcher {
    private let url: URL
    private let onChange: () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var pendingCheck: DispatchWorkItem?
    /// How long a change has to settle (an app saving may write in steps).
    private static let settleDelay: TimeInterval = 0.12

    init(url: URL, onChange: @escaping () -> Void) {
        self.url = url
        self.onChange = onChange
        watch(retries: 0)
    }

    deinit {
        pendingCheck?.cancel()
        source?.cancel()
    }

    private func watch(retries: Int) {
        source?.cancel()
        source = nil
        let descriptor = open(url.path, O_EVTONLY)
        guard descriptor >= 0 else {
            // Being replaced, or gone: look again for a while.
            guard retries < 60 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
                self?.watch(retries: retries + 1)
            }
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .attrib], queue: .main)
        source.setEventHandler { [weak self, unowned source] in
            guard let self else { return }
            let replaced = !source.data.isDisjoint(with: [.delete, .rename])
            self.scheduleCheck()
            if replaced {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
                    self?.watch(retries: 0)
                }
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        // A file that appeared after a replacement is a change too.
        if retries > 0 { scheduleCheck() }
    }

    private func scheduleCheck() {
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange() }
        pendingCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay * 2, execute: work)
    }
}

/// When and how large a file is: a change to either means someone wrote it.
struct FileStamp: Equatable {
    let modified: Date?
    let size: Int?

    init?(_ url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        else { return nil }
        modified = values.contentModificationDate
        size = values.fileSize
    }
}
#endif
