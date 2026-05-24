import AppKit
import ApplicationServices
import Foundation

final class MediaKeyMonitor {
    private let systemDefinedEventType = CGEventType(rawValue: 14)!
    private var eventTaps: [CFMachPort] = []
    private var runLoopSources: [CFRunLoopSource] = []
    private let debug: Bool
    private let onPlayPause: () -> Void

    init(debug: Bool, onPlayPause: @escaping () -> Void) {
        self.debug = debug
        self.onPlayPause = onPlayPause
    }

    func start() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let mask = CGEventMask(1 << systemDefinedEventType.rawValue)

        for location in [CGEventTapLocation.cghidEventTap, .cgSessionEventTap] {
            guard let tap = CGEvent.tapCreate(
                tap: location,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: mediaKeyCallback,
                userInfo: refcon
            ) else {
                continue
            }

            guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                continue
            }
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            eventTaps.append(tap)
            runLoopSources.append(source)
        }
        return !eventTaps.isEmpty
    }

    func stop() {
        for tap in eventTaps {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        for source in runLoopSources {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTaps.removeAll()
        runLoopSources.removeAll()
    }

    fileprivate func handle(_ event: CGEvent) -> Bool {
        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return false
        }

        let data = nsEvent.data1
        let keyCode = (data & 0xFFFF0000) >> 16
        let keyState = (data & 0x0000FF00) >> 8
        let isKeyDown = keyState == 0x0A
        let isKeyUp = keyState == 0x0B
        let mediaControlKeyCodes = Set<Int>([16, 17, 18, 19, 20])

        if debug {
            print("Media event: keyCode=\(keyCode) keyState=\(keyState) down=\(isKeyDown) up=\(isKeyUp) data1=\(data)")
        }

        if isKeyDown && mediaControlKeyCodes.contains(keyCode) {
            onPlayPause()
            return true
        }
        return false
    }
}

private let mediaKeyCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard type.rawValue == 14, let refcon else {
        return Unmanaged.passUnretained(event)
    }

    let monitor = Unmanaged<MediaKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
    if monitor.handle(event) {
        return nil
    }
    return Unmanaged.passUnretained(event)
}
