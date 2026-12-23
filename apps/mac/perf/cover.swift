import AppKit
let app=NSApplication.shared; app.setActivationPolicy(.regular)
let w=NSWindow(contentRect:NSScreen.main!.frame,styleMask:[.borderless],backing:.buffered,defer:false); w.isOpaque=true; w.backgroundColor = .darkGray; w.level = .normal
w.makeKeyAndOrderFront(nil); w.orderFrontRegardless(); app.activate(ignoringOtherApps:true)
DispatchQueue.main.asyncAfter(deadline:.now()+Double(CommandLine.arguments[1])!){ exit(0) }
app.run()
