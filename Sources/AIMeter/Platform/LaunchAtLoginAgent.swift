import Foundation
import ServiceManagement

/// High-level status of the Launch at Login setting.
enum LoginItemStatus: Equatable {
    case enabled
    case disabled
    case requiresApproval
}

/// Manages the macOS Login Item (`System Events` / System Settings → General → Login Items)
/// so it appears under "Open at Login" and tracks the app bundle path across ad-hoc rebuilds.
/// Also cleans up any legacy `launchd` LaunchAgent plist or `SMAppService` registration.
final class LaunchAtLoginAgent {
    enum AgentError: LocalizedError {
        case osascriptFailed(String)

        var errorDescription: String? {
            switch self {
            case .osascriptFailed(let detail):
                return detail.isEmpty ? "Could not update Login Items." : detail
            }
        }
    }

    private let itemName: String
    private let label: String
    private let launchAgentsDirectory: URL
    private let appBundlePath: () -> String
    private let fileManager: FileManager
    private let isItemEnabled: (String) -> Bool
    private let setItemEnabled: (String, String, Bool) throws -> Void
    private let legacyCleanup: () -> Void

    init(
        itemName: String = "AI Meter",
        label: String = Bundle.main.bundleIdentifier ?? "local.ai-meter.app",
        launchAgentsDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true),
        appBundlePath: @escaping () -> String = { Bundle.main.bundlePath },
        fileManager: FileManager = .default,
        isItemEnabled: ((String) -> Bool)? = nil,
        setItemEnabled: ((String, String, Bool) throws -> Void)? = nil,
        legacyCleanup: (() -> Void)? = nil
    ) {
        self.itemName = itemName
        self.label = label
        self.launchAgentsDirectory = launchAgentsDirectory
        self.appBundlePath = appBundlePath
        self.fileManager = fileManager
        self.isItemEnabled = isItemEnabled ?? Self.systemLoginItemExists(name:)
        self.setItemEnabled = setItemEnabled ?? Self.setSystemLoginItem(name:path:enabled:)
        self.legacyCleanup = legacyCleanup ?? {
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try? SMAppService.mainApp.unregister()
            }
        }
    }

    var plistURL: URL {
        launchAgentsDirectory.appendingPathComponent("\(label).plist")
    }

    func status() -> LoginItemStatus {
        isItemEnabled(itemName) ? .enabled : .disabled
    }

    func setEnabled(_ enabled: Bool) throws -> LoginItemStatus {
        legacyCleanup()
        if fileManager.fileExists(atPath: plistURL.path) {
            try? fileManager.removeItem(at: plistURL)
        }
        try setItemEnabled(itemName, appBundlePath(), enabled)
        return enabled ? .enabled : .disabled
    }

    // MARK: - System Events Login Items

    private static func systemLoginItemExists(name: String) -> Bool {
        let script = """
        on run argv
            set targetName to item 1 of argv
            tell application "System Events"
                return exists login item targetName
            end tell
        end run
        """
        guard let output = try? runOSAScript(script, arguments: [name]) else {
            return false
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    private static func setSystemLoginItem(name: String, path: String, enabled: Bool) throws {
        if enabled {
            let script = """
            on run argv
                set targetName to item 1 of argv
                set targetPath to item 2 of argv
                tell application "System Events"
                    if exists login item targetName then
                        delete login item targetName
                    end if
                    make login item at end with properties {name:targetName, path:targetPath, hidden:false}
                end tell
            end run
            """
            _ = try runOSAScript(script, arguments: [name, path])
        } else {
            let script = """
            on run argv
                set targetName to item 1 of argv
                tell application "System Events"
                    if exists login item targetName then
                        delete login item targetName
                    end if
                end tell
            end run
            """
            _ = try runOSAScript(script, arguments: [name])
        }
    }

    private static func runOSAScript(_ script: String, arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script] + arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        process.waitUntilExit()

        let out = String(decoding: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if process.terminationStatus != 0 {
            let err = String(decoding: stderrPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw AgentError.osascriptFailed(err)
        }
        return out
    }
}
