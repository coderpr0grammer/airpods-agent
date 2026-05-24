import AppKit
import ApplicationServices
import Foundation

struct TranscriptInjector {
    static func frontmostBundleIdentifier() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    static func frontmostApplicationDescription() -> String {
        let app = NSWorkspace.shared.frontmostApplication
        return [app?.localizedName, app?.bundleIdentifier]
            .compactMap { $0 }
            .joined(separator: " ")
    }

    static func inject(_ text: String, submit: Bool = true, targetBundleID: String?) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let targetBundleID,
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier != targetBundleID {
            throw AirPodsAgentError.runtime("Skipped transcript injection because the frontmost app is \(frontmostApplicationDescription()), not \(targetBundleID).")
        }

        let pasteboard = NSPasteboard.general
        let previous = pasteboard.string(forType: .string)
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)

        try postKey(keyCode: 9, flags: .maskCommand)
        if submit {
            Thread.sleep(forTimeInterval: 0.08)
            try postKey(keyCode: 36, flags: [])
        }

        if let previous {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(previous, forType: .string)
            }
        }
    }

    private static func postKey(keyCode: CGKeyCode, flags: CGEventFlags) throws {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: false) else {
            throw AirPodsAgentError.runtime("Could not create keyboard event for transcript injection.")
        }

        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }
}
