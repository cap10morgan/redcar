#if os(macOS)
import Foundation

/// Keeps a second copy of Redcar away from a folder. Each loads everything once and writes its own version
/// back, so two would undo each other's work, and both would act on every trigger.
final class FolderLock: Sendable {
    private let file: Int32

    /// Nil if another copy has the folder. macOS lets go of it when that one ends, however it does.
    init?(_ storage: Storage) {
        try? FileManager.default.createDirectory(at: storage.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Not for the programs Redcar starts, which may outlive it.
        file = open(storage.url("lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        // Some disks can't lock. Then nobody knows, and refusing would mean never opening.
        if file >= 0, flock(file, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            close(file)
            return nil
        }
    }

    deinit {
        guard file >= 0 else { return }
        // Closing alone isn't enough while a program that is just being started still has a copy.
        flock(file, LOCK_UN)
        close(file)
    }
}
#endif
