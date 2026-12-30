//
//  TapProbe.swift
//  Throwaway instrumentation for a UI-test probe. Never merged.
//
//  Writes one line per touch to the file named by TAPPROBE_LOG: the window and view that took
//  it, and its gesture states. `note` is also called where the Confirm step handles a word tile,
//  so a lost tap shows whether the touch reached the app and whether the tile's action ran.
//  Changes nothing the app does, except in the control (`--tapprobe-cover`), which lays a clear
//  window over everything after the first word tile so that the next tap must be lost.
//

import UIKit
import ObjectiveC

enum TapProbe {
    static func install() {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["TAPPROBE_LOG"] != nil,
              let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let probe = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.tapProbe_sendEvent(_:)))
        else { return }
        method_exchangeImplementations(original, probe)
        note("installed")
        #endif
    }

    static func note(_ line: String) {
        #if DEBUG
        guard let path = ProcessInfo.processInfo.environment["TAPPROBE_LOG"] else { return }
        let text = String(format: "%.3f ", ProcessInfo.processInfo.systemUptime) + line + "\n"
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
        #endif
    }

    /// The Confirm step ran a word tile's action. `placed` is false when the step ignored it.
    static func tile(placed: Bool) {
        #if DEBUG
        note("tile-action placed=\(placed)")
        guard placed, coverArmed else { return }
        coverArmed = false
        DispatchQueue.main.async { layCover() }
        #endif
    }

    #if DEBUG
    private static var cover: UIWindow?
    private static var coverArmed = ProcessInfo.processInfo.arguments.contains("--tapprobe-cover")

    fileprivate static func record(_ event: UIEvent, in window: UIWindow, when: String) {
        guard event.type == .touches, let touches = event.allTouches else { return }
        for touch in touches where touch.window === window {
            let phase: String
            switch touch.phase {
            case .began: phase = "began"
            case .ended: phase = "ended"
            case .cancelled: phase = "cancelled"
            default: continue
            }
            let point = touch.location(in: nil)
            var chain: [String] = []
            var view = touch.view
            while let current = view, chain.count < 8 {
                chain.append(String(String(describing: type(of: current)).prefix(50)))
                view = current.superview
            }
            let gestures = (touch.gestureRecognizers ?? [])
                .map { "\(String(describing: type(of: $0)).prefix(50)):\($0.state.rawValue)" }
                .joined(separator: ",")
            note("touch phase=\(phase) \(when) window=\(String(describing: type(of: window))) "
                 + "point=\(Int(point.x)),\(Int(point.y)) "
                 + "views=\(chain.joined(separator: "<")) gestures=\(gestures)")
        }
    }

    private static func layCover() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let made = TapProbeCoverWindow(windowScene: scene)
        made.windowLevel = UIWindow.Level(rawValue: 20_000_000)
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        made.rootViewController = controller
        made.isHidden = false
        cover = made
        note("cover laid")
    }
    #endif
}

#if DEBUG
final class TapProbeCoverWindow: UIWindow {}

extension UIWindow {
    @objc func tapProbe_sendEvent(_ event: UIEvent) {
        TapProbe.record(event, in: self, when: "before")
        // Exchanged, so this calls the original `sendEvent(_:)`.
        tapProbe_sendEvent(event)
        TapProbe.record(event, in: self, when: "after")
    }
}
#endif
