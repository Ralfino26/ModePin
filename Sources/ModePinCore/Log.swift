import Foundation

/// Appends a line to ~/Library/Logs/ModePin.log.
public func log(_ message: String) {
    let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ModePin.log")
    let line = Data("\(Date().formatted(.iso8601)) \(message)\n".utf8)
    if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? line.write(to: url)
    }
}
