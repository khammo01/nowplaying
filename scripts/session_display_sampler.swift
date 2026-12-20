import AppKit
import CoreGraphics
import Foundation

// Reuse one WindowServer client instead of creating an AppKit osascript
// process for every activity heartbeat. This is read-only and never wakes or
// changes a display. The supervising activity agent owns the child lifetime.
let args = CommandLine.arguments
guard args.count == 2 || (args.count == 3 && args[2] == "--once") else { exit(64) }
let output = URL(fileURLWithPath: args[1])
let parent = getppid()
func sample() {
    if getppid() != parent { exit(0) }
    let screens = NSScreen.screens
    let main = CGMainDisplayID()
    let values: [String: Any] = [
        "valid": main != 0 && !screens.isEmpty,
        "asleep": main != 0 && CGDisplayIsAsleep(main) != 0,
        "lg_connected": screens.contains { $0.localizedName.uppercased().contains("LG TV") },
        "sampled_at": Int(Date().timeIntervalSince1970),
    ]
    do { try JSONSerialization.data(withJSONObject: values).write(to: output, options: .atomic) }
    catch { fputs("Display sampler write failed: \(error)\n", stderr) }
}
sample()
if args.count == 2 {
    let timer = Timer(timeInterval: 1, repeats: true) { _ in sample() }
    RunLoop.main.add(timer, forMode: .default)
    RunLoop.main.run()
}
