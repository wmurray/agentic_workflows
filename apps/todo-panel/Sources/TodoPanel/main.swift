import AppKit

let app = NSApplication.shared
let delegate = AppDelegate(environment: ProcessInfo.processInfo.environment, arguments: CommandLine.arguments)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
