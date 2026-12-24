//
//  MenuProbe.swift
//  Throwaway instrumentation for a UI-test probe. Never merged.
//
//  Writes one line per touch to the file named by MENUPROBE_LOG: the window and view
//  that took it, and what else was on screen. Changes nothing the app does, except in the
//  control (`--menuprobe-cover`), which lays a clear window over the app after the first
//  tap so that the next tap must be lost.
//

import UIKit
import ObjectiveC

enum MenuProbe {
    static func install() {
        #if DEBUG
        guard ProcessInfo.processInfo.environment["MENUPROBE_LOG"] != nil,
              let original = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.sendEvent(_:))),
              let probe = class_getInstanceMethod(UIWindow.self, #selector(UIWindow.menuProbe_sendEvent(_:)))
        else { return }
        method_exchangeImplementations(original, probe)
        note("installed")
        #endif
    }

    static func note(_ line: String) {
        #if DEBUG
        guard let path = ProcessInfo.processInfo.environment["MENUPROBE_LOG"] else { return }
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

    #if DEBUG
    private static var cover: UIWindow?
    private static var coverArmed = ProcessInfo.processInfo.arguments.contains("--menuprobe-cover")
    /// The control covers the screen after this many finished touches: the swipe that opens
    /// Settings, then the tap on the Scene row.
    private static var endedTouches = 0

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
            var cell = "-"
            var view = touch.view
            while let current = view {
                let name = String(describing: type(of: current))
                if chain.count < 12 { chain.append(name) }
                if cell == "-", name.contains("Cell") {
                    cell = describe(current.convert(current.bounds, to: nil))
                }
                view = current.superview
            }
            let gestures = (touch.gestureRecognizers ?? [])
                .map { "\(String(describing: type(of: $0))):\($0.state.rawValue)" }
                .joined(separator: ",")
            note("touch phase=\(phase) \(when) window=\(name(of: window)) "
                 + "point=\(Int(point.x)),\(Int(point.y)) cell=\(cell) "
                 + "views=\(chain.joined(separator: "<")) gestures=\(gestures)")
            if phase == "began", when == "before" {
                note("screen \(screen(of: window))")
            }
            if phase == "ended", when == "after" {
                endedTouches += 1
                if coverArmed, endedTouches == 2 { layCover(over: window) }
            }
        }
    }

    private static func describe(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)),\(Int(rect.width))x\(Int(rect.height))"
    }

    private static func name(of window: UIWindow) -> String {
        "\(String(describing: type(of: window)))@\(window.windowLevel.rawValue)"
    }

    /// Every window of the scene, and the presented controllers of each.
    private static func screen(of window: UIWindow) -> String {
        let windows = window.windowScene?.windows ?? [window]
        return windows.map { each in
            var controllers: [String] = []
            var controller = each.rootViewController
            while let current = controller {
                controllers.append(String(describing: type(of: current)).prefix(60).description)
                controller = current.presentedViewController
            }
            return "\(name(of: each)) hidden=\(each.isHidden) controllers=\(controllers.joined(separator: ">"))"
        }.joined(separator: " | ")
    }

    private static func layCover(over window: UIWindow) {
        coverArmed = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            guard let scene = window.windowScene else { return }
            let made = ProbeCoverWindow(windowScene: scene)
            made.windowLevel = .alert + 1
            let controller = UIViewController()
            controller.view.backgroundColor = .clear
            made.rootViewController = controller
            made.isHidden = false
            cover = made
            note("cover laid")
        }
    }
    #endif
}

#if DEBUG
final class ProbeCoverWindow: UIWindow {}

extension UIWindow {
    @objc func menuProbe_sendEvent(_ event: UIEvent) {
        MenuProbe.record(event, in: self, when: "before")
        // Exchanged, so this calls the original `sendEvent(_:)`.
        menuProbe_sendEvent(event)
        MenuProbe.record(event, in: self, when: "after")
    }
}
#endif
