import AppKit
import PocketDeckCore

let args = CommandLine.arguments

if args.count >= 2 && args[1] == "ctl" {
    exit(runCtl(Array(args.dropFirst(2))))
}
if args.count >= 3 && args[1] == "ui-preview" {
    exit(renderPreview(to: args[2]))
}

let config = Config.fromEnvironment()
let host = PDHost(config: config)

signal(SIGPIPE, SIG_IGN)
for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: pdQueue)
    src.setEventHandler { host.shutdown(reason: "signal \(sig)") }
    src.resume()
    signalSources.append(src)
}

var startError: Error?
pdQueue.sync {
    do { try host.start() } catch { startError = error }
}
if let e = startError {
    log("startup failed: \(e)")
    exit(1)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
host.attachAppKit(noUI: config.noUI)
app.run()
