import UIKit

/// Self-test for the simulator: presses remote buttons in order and saves a screenshot and the
/// page's state after each step, in Documents/autopilot. Only runs when PT_STEPS is set, e.g.
/// PT_STEPS="wait:20,shot,down,shot,select,wait:3,shot,menu,shot".
enum Autopilot {
    static func startIfAsked(_ controller: WebViewController) {
        guard let steps = ProcessInfo.processInfo.environment["PT_STEPS"], !steps.isEmpty else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("autopilot")
        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        run(steps.split(separator: ",").map(String.init), controller: controller, folder: folder, shot: 0)
    }

    private static func log(_ text: String, folder: URL) {
        print("AUTOPILOT \(text)")
        let file = folder.appendingPathComponent("log.txt")
        let line = Data((text + "\n").utf8)
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        } else {
            try? line.write(to: file)
        }
    }

    private static func run(_ steps: [String], controller: WebViewController, folder: URL, shot: Int) {
        guard let step = steps.first else { return log("done", folder: folder) }
        let rest = Array(steps.dropFirst())
        var delay = 1.2
        var nextShot = shot
        let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "wait":
            delay = Double(parts.count > 1 ? parts[1] : "1") ?? 1
        case "until":
            // Wait (up to 90 s) for the page to be ready.
            if !controller.pageReady {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    run(steps, controller: controller, folder: folder, shot: shot)
                }
                return
            }
        case "shot":
            nextShot += 1
            let name = String(format: "step-%02d.png", nextShot)
            try? controller.snapshot().pngData()?.write(to: folder.appendingPathComponent(name))
            let state = controller.pageReady ? controller.js("window.__tv ? __tv.state() : location.href") : "(not ready)"
            log("\(name) \(state)", folder: folder)
            delay = 0.3
        case "up", "down", "left", "right":
            controller.arrow(parts[0])
        case "select":
            controller.click()
        case "menu":
            log("menu -> \(controller.goBack())", folder: folder)
        case "pointer":
            controller.togglePointer()
        case "move":
            let xy = (parts.count > 1 ? parts[1] : "0 0").split(separator: " ").compactMap { Double($0) }
            if xy.count == 2 { controller.moveCursor(by: CGPoint(x: xy[0], y: xy[1])) }
        case "js":
            log("js -> \(controller.js(parts.count > 1 ? parts[1] : ""))", folder: folder)
        default:
            log("unknown step \(step)", folder: folder)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            run(rest, controller: controller, folder: folder, shot: nextShot)
        }
    }
}
