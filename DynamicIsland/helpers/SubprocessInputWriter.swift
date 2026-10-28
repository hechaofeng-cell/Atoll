import Foundation
import Darwin

enum SubprocessInputWriter {
    /// Closes stdin after writing, including when the child has already exited.
    /// Suppress SIGPIPE only on this descriptor so EPIPE becomes a write error.
    static func write(_ input: Data, to handle: FileHandle) -> Bool {
        defer { try? handle.close() }
        guard fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { return false }
        do {
            try handle.write(contentsOf: input)
            return true
        } catch {
            return false
        }
    }
}
