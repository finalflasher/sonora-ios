import Foundation
import SwiftUI

enum LogLevel: String {
    case info = "INFO"
    case net = "NET"
    case stream = "STREAM"
    case auth = "AUTH"
    case warn = "WARN"
    case error = "ERR"

    var color: Color {
        switch self {
        case .info: return .white.opacity(0.85)
        case .net: return .cyan
        case .stream: return .green
        case .auth: return .purple
        case .warn: return .yellow
        case .error: return .red
        }
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let timestamp: String
    let level: LogLevel
    let message: String

    var formatted: String {
        "[\(timestamp)] [\(level.rawValue)] \(message)"
    }
}

@MainActor
final class AppLogger: ObservableObject {
    static let shared = AppLogger()
    @Published private(set) var entries: [LogEntry] = []

    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private init() {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "3.2.5"; let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "28"; log(.info, "Sonora v\(v) (Build \(b)) initialized")
    }

    func log(_ level: LogLevel, _ message: String) {
        let ts = formatter.string(from: Date())
        let entry = LogEntry(timestamp: ts, level: level, message: message)
        entries.append(entry)
        if entries.count > 400 {
            entries.removeFirst(entries.count - 400)
        }
    }

    nonisolated static func record(_ level: LogLevel, _ message: String) {
        Task { @MainActor in
            AppLogger.shared.log(level, message)
        }
    }

    func clear() {
        entries.removeAll()
        log(.info, "Logs cleared")
    }

    var fullText: String {
        entries.map(\.formatted).joined(separator: "\n")
    }
}
