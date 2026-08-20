import Foundation
import os.log

/// Thin wrapper around os.Logger so call sites don't need to know the subsystem string.
enum Log {
    private static let subsystem = "com.wolfejmichael.transcripter"

    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let transcription = Logger(subsystem: subsystem, category: "transcription")
    static let app = Logger(subsystem: subsystem, category: "app")
}
