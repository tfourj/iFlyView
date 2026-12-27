import Foundation
import os
import UIKit

/// Writes events to a text file that can be shared from About. Safe to call from any thread.
enum AppLog {
    private static let queue = DispatchQueue(label: "log", qos: .utility)
    private static let system = Logger(subsystem: "iFlyView", category: "app")
    private static let sizeLimit = 1_000_000
    private static let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("iFlyView.log")

    // Only used on the queue.
    private static var file: FileHandle?
    private static let time = formatter("yyyy-MM-dd HH:mm:ss.SSS")

    /// Call once at launch, from the main thread.
    static func start() {
        let device = UIDevice.current
        let system = "\(device.systemName) \(device.systemVersion)"
        write("--- iFlyView \(AppVersion.full), \(system), \(model) ---")
    }

    static func write(_ text: String) {
        system.info("\(text, privacy: .public)")
        let now = Date()
        queue.async {
            if file == nil { open() }
            try? file?.write(contentsOf: Data("\(time.string(from: now))  \(text)\n".utf8))
        }
    }

    /// A copy of the log with a dated name.
    static func export() throws -> URL {
        try queue.sync {
            let name = "iFlyView logs \(formatter("yyyy-MM-dd HH.mm.ss").string(from: Date())).txt"
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try Data(contentsOf: url).write(to: copy)
            return copy
        }
    }

    /// Hex bytes with longer runs of letters and digits hidden, because they can be serial numbers.
    static func hex(_ bytes: some Sequence<UInt8>) -> String {
        var parts: [String] = []
        var run: [String] = []
        func endRun() {
            parts += run.count >= 6 ? ["<\(run.count) hidden>"] : run
            run = []
        }
        for byte in bytes {
            let text = String(format: "%02x", byte)
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: run.append(text)
            default:
                endRun()
                parts.append(text)
            }
        }
        endRun()
        return parts.joined(separator: " ")
    }

    /// Opens the file and drops its older half when it has grown too large.
    private static func open() {
        if let old = try? Data(contentsOf: url) {
            if old.count > sizeLimit { try? old.suffix(sizeLimit / 2).write(to: url) }
        } else {
            try? Data().write(to: url)
        }
        file = try? FileHandle(forWritingTo: url)
        _ = try? file?.seekToEnd()
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = format
        return formatter
    }

    /// For example "iPhone18,1".
    private static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
