import AppKit
import ThorShell

// PocketDeckThor            启动壳
// PocketDeckThor shots DIR  用假数据截五页、设置页和等待页
let args = CommandLine.arguments
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    if args.count == 3, args[1] == "shots" { exit(Shots.run(to: args[2])) }
    let shell = ShellApp(config: ShellConfig())
    app.delegate = shell
    withExtendedLifetime(shell) { app.run() }
}
