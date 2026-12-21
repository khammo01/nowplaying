import AppKit
import Foundation

// NSWorkspace screen-power notifications, not CoreGraphics topology callbacks.
let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("NowPlaying")
let testing = CommandLine.arguments.contains("--self-test")
var child: Process? = nil
func log(_ s: String) { print("\(Date().timeIntervalSince1970) \(s)"); fflush(stdout) }
let center = NSWorkspace.shared.notificationCenter
let observer = center.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in
    log("screensDidWake received")
    if testing { return }
    if child?.isRunning == true { log("dispatch already running"); return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/python3")
    p.arguments = [root.appendingPathComponent("scripts/dock_display_pause.py").path, "notify-wake"]
    do { try p.run(); child = p } catch { log("dispatch failed: \(error)") }
}
log("registered NSWorkspace screensDidWake; no startup pause")
if testing {
    center.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
    log("synthetic callback test only; no playback commands")
} else { RunLoop.main.run() }
