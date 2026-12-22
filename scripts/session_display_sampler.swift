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
// NSScreen.screens can retain its initial inventory in a long-lived command
// line process across KVM changes. Query the live CoreGraphics inventory for
// the known office OLED, and use AppKit naming only for other LG models.
@Sendable func displayInventory() -> (valid: Bool, lg: Bool?) {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else {
        return (false, nil)
    }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success, count > 0 else {
        return (false, nil)
    }
    let connected = Set(ids.prefix(Int(count)))
    // GSM/LG C5 EDID as reported for the shared OLED (LG TV SSCR2).
    if connected.contains(where: { CGDisplayVendorNumber($0) == 0x1e6d &&
                                   CGDisplayModelNumber($0) == 33741 }) {
        return (true, true)
    }
    let named = NSScreen.screens.contains { screen in
        guard let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value,
              connected.contains(id) else { return false }
        return screen.localizedName.uppercased().contains("LG TV")
    }
    return (true, named)
}
func sample() {
    if getppid() != parent { exit(0) }
    let inventory = displayInventory()
    let main = CGMainDisplayID()
    let values: [String: Any] = [
        "valid": main != 0 && inventory.valid,
        "asleep": main != 0 && CGDisplayIsAsleep(main) != 0,
        "lg_connected": inventory.lg.map { $0 as Any } ?? NSNull(),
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
