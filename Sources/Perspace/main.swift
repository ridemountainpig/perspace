import AppKit

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
// Menu bar app: not shown in the Dock (LSUIElement in Info.plist also sets this when packaged as a .app).
app.setActivationPolicy(.accessory)
app.run()
