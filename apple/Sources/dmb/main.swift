import AppKit
import DMBCore

let usage = """
twin iphone: mirror a USB-connected iPhone in Twin

  twin iphone status [--json]          list iPhones on USB and whether each is mirrored
  twin iphone mirror [--udid UDID]     open the mirror (the first iPhone without --udid)
                     [--wda URL]       send clicks and typing to WebDriverAgent instead
                     [--wait]          stay running while the mirror is open; ending
                                       this command closes it, for the menu bar app
  twin iphone devices --serial SERIAL  show this Android phone beside the iPhone in one
                      [--udid UDID]    window; --wait as for mirror
  twin iphone android --serial SERIAL  that Android phone alone in Twin's window;
                                       --wait as for mirror
  twin iphone pane android|iphone show|hide --udid UDID
                                       show or hide one phone of that pair; hiding both
                                       closes the window
  twin iphone ui [--udid UDID] [--json]
                                       list what is on the iPhone's screen (labels,
                                       values, traits) for agents, read the way
                                       VoiceOver reads it; it walks every element, so
                                       a long list scrolls through and back to its top.
                                       Turn it off in Twin's Settings.
"""

let stateDir = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".local/state/twin", isDirectory: true)

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("dmb: \(message)\n".utf8))
    exit(1)
}

func pidFile(_ udid: String) -> URL { stateDir.appendingPathComponent("mirror-\(udid).pid") }

/// The running mirror for this phone, if any.
func mirrorPID(_ udid: String) -> pid_t? {
    MirrorPIDFile.read(pidFile(udid)) { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
}

/// Twin's binary: inside the app next to this one, the installed app, or the
/// bare build product in development.
func twinBinary() -> String? {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates: [String?] = [
        ProcessInfo.processInfo.environment["DMB_TWIN"],
        // Inside Twin Mirror.app, beside the mirror; then a dev build's bundle
        exe.appendingPathComponent("Twin").path,
        exe.appendingPathComponent("Twin Mirror.app/Contents/MacOS/Twin").path,
        "/Applications/Twin.app/Contents/Helpers/Twin Mirror.app/Contents/MacOS/Twin",
        "\(home)/Applications/Twin.app/Contents/Helpers/Twin Mirror.app/Contents/MacOS/Twin",
    ]
    return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// Starts Twin through LaunchServices when it is an app bundle, so macOS asks
/// camera access for Twin itself rather than for whoever ran dmb.
func launch(_ binary: String, _ arguments: [String], activates: Bool = true) throws -> pid_t {
    let app = URL(fileURLWithPath: binary).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app" else {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        try process.run()
        return process.processIdentifier
    }
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = arguments
    config.createsNewApplicationInstance = true
    config.activates = activates
    let done = DispatchSemaphore(value: 0)
    var result: Result<pid_t, Error> = .failure(DMBError("LaunchServices did not answer"))
    NSWorkspace.shared.openApplication(at: app, configuration: config) { running, error in
        if let running { result = .success(running.processIdentifier) } else if let error { result = .failure(error) }
        done.signal()
    }
    done.wait()
    return try result.get()
}

/// Installs a SIGTERM listener for `--wait` commands before `launch()` so a
/// promotion arriving mid-launch quits Twin Mirror cleanly instead of leaving
/// an orphan window.
func makeWaitSession(_ wait: Bool) -> MirrorWaitSession {
    MirrorWaitSession(installSignalHandler: wait) { pid in
        if NSRunningApplication(processIdentifier: pid)?.terminate() != true {
            kill(pid, SIGTERM)
        }
    }
}

func devices(_ args: [String]) {
    var udid: String?, serial: String?, secondSerial: String?
    var wait = false
    var passthrough: [String] = []
    var it = args.makeIterator()
    while let arg = it.next() {
        switch arg {
        case "--udid": udid = it.next()
        case "--serial": serial = it.next()
        case "--second-serial": secondSerial = it.next()
        case "--wait": wait = true
        default: passthrough.append(arg)
        }
    }
    let session = makeWaitSession(wait)
    guard let serial else { fail("devices needs --serial, the Android phone's adb serial") }
    guard let binary = twinBinary() else { fail("Twin Mirror not found; reinstall Twin") }
    if let secondSerial {
        if session.isTerminated { return }
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        var arguments = ["--serial", serial, "--second-serial", secondSerial, "--pair-id", secondSerial,
                         "--log", stateDir.appendingPathComponent("devices.log").path] + passthrough
        if wait { arguments += ["--parent", "\(getpid())"] }
        let pid: pid_t
        do { pid = try launch(binary, arguments) } catch { fail("cannot start Twin: \(error.localizedDescription)") }
        print("Showing \(serial) and \(secondSerial)")
        if wait { session.wait(for: pid) }
        return
    }
    let phones: [Device]
    do { phones = try Devices.list().filter(\.wired) } catch { fail("\(error)") }
    guard let iphone = udid.map({ u in phones.first { $0.udid == u } }) ?? phones.first else {
        fail("no iPhone on USB; plug one in and tap Trust on it")
    }
    if session.isTerminated { return }
    try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    var arguments = ["--serial", serial, "--udid", iphone.udid, "--name", iphone.name, "--product", iphone.productType,
                     "--log", stateDir.appendingPathComponent("devices.log").path] + passthrough
    if wait { arguments += ["--parent", "\(getpid())"] }
    let pid: pid_t
    do { pid = try launch(binary, arguments) } catch { fail("cannot start Twin: \(error.localizedDescription)") }
    print("Showing \(serial) and \(iphone.name)")
    if wait { session.wait(for: pid) }
}

/// The Android phone `serial` alone in Twin Mirror, through its scrcpy client
func android(_ args: [String]) {
    var serial: String?
    var wait = false
    var passthrough: [String] = []
    var it = args.makeIterator()
    while let arg = it.next() {
        switch arg {
        case "--serial": serial = it.next()
        case "--wait": wait = true
        default: passthrough.append(arg)
        }
    }
    let session = makeWaitSession(wait)
    guard let serial else { fail("android needs --serial, the phone's adb serial") }
    guard let binary = twinBinary() else { fail("Twin Mirror not found; reinstall Twin") }
    if session.isTerminated { return }
    try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    var arguments = ["--serial", serial, "--log", stateDir.appendingPathComponent("android.log").path] + passthrough
    if wait { arguments += ["--parent", "\(getpid())"] }
    let pid: pid_t
    do { pid = try launch(binary, arguments) } catch { fail("cannot start Twin: \(error.localizedDescription)") }
    print("Showing \(serial)")
    if wait { session.wait(for: pid) }
}

func status(json: Bool) {
    let devices: [Device]
    do { devices = try Devices.list().filter(\.wired) } catch { fail("\(error)") }
    if json {
        struct Row: Encodable { var udid, name, model, productType, osVersion: String; var mirroring: Bool }
        let rows = devices.map { Row(udid: $0.udid, name: $0.name, model: $0.model,
                                     productType: $0.productType, osVersion: $0.osVersion,
                                     mirroring: mirrorPID($0.udid) != nil) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try! encoder.encode(["devices": rows]), as: UTF8.self))
        return
    }
    if devices.isEmpty { print("No iPhone on USB. Plug one in and tap Trust on it."); return }
    for d in devices {
        print("\(d.name)  \(d.model)  \(d.udid)\(mirrorPID(d.udid) != nil ? "  mirroring" : "")")
    }
}

func mirror(_ args: [String]) {
    var udid: String?
    var wait = false
    var passthrough: [String] = []
    var it = args.makeIterator()
    while let arg = it.next() {
        switch arg {
        case "--udid": udid = it.next()
        case "--wait": wait = true
        default: passthrough.append(arg)
        }
    }
    let session = makeWaitSession(wait)
    let devices: [Device]
    do { devices = try Devices.list().filter(\.wired) } catch { fail("\(error)") }
    guard let device = udid.map({ u in devices.first { $0.udid == u } }) ?? devices.first else {
        fail(udid.map { "no iPhone with UDID \($0) on USB" } ?? "no iPhone on USB; plug one in and tap Trust on it")
    }
    if let pid = mirrorPID(device.udid) {
        if session.isTerminated {
            if wait { session.wait(for: pid) }
            return
        }
        NSRunningApplication(processIdentifier: pid)?.activate()
        print("Already mirroring \(device.name)")
        if wait { session.wait(for: pid) }
        return
    }
    guard let binary = twinBinary() else { fail("Twin Mirror not found; reinstall Twin") }
    if session.isTerminated { return }
    try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
    let log = stateDir.appendingPathComponent("mirror-\(device.udid).log")
    var arguments = ["--name", device.name, "--udid", device.udid, "--product", device.productType,
                     "--log", log.path] + passthrough
    if wait { arguments += ["--parent", "\(getpid())"] }
    let pid: pid_t
    do { pid = try launch(binary, arguments) } catch { fail("cannot start Twin: \(error.localizedDescription)") }
    try? "\(pid)\n".write(to: pidFile(device.udid), atomically: true, encoding: .utf8)
    if wait {
        print("Mirroring \(device.name)")
        session.wait(for: pid)
        return
    }
    print("Mirroring \(device.name)")
}

/// Twin's Settings allow agents to read the iPhone's screen, the default.
func agentUIAllowed() -> Bool {
    let env = ProcessInfo.processInfo.environment
    let base = env["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
    guard let text = try? String(contentsOf: base.appendingPathComponent("twin/config.toml"), encoding: .utf8)
    else { return true }
    return AgentUI.allowed(config: text)
}

/// dmb-hid: beside this binary in the app, or the installed app's
func hidHelper() -> String? {
    let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates: [String?] = [
        ProcessInfo.processInfo.environment["DMB_HID"],
        exe.appendingPathComponent("dmb-hid").path,
        exe.appendingPathComponent("Twin Mirror.app/Contents/MacOS/dmb-hid").path,
        "/Applications/Twin.app/Contents/Helpers/Twin Mirror.app/Contents/MacOS/dmb-hid",
        "\(home)/Applications/Twin.app/Contents/Helpers/Twin Mirror.app/Contents/MacOS/dmb-hid",
    ]
    return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// One element as `dmb-hid --ui` prints it
struct UIElement: Codable {
    var index: Int
    var label: String
    var value: String?
    var traits: String?
    var identifier: String?
    var caption: String
}

func uiTree(_ args: [String]) {
    var udid: String?
    var json = false
    var it = args.makeIterator()
    while let arg = it.next() {
        switch arg {
        case "--udid": udid = it.next()
        case "--json": json = true
        default: fail("unknown option \(arg) for ui")
        }
    }
    guard agentUIAllowed() else {
        fail("reading the iPhone's screen is off; turn on \"Agents read the iPhone\" in Twin's Settings")
    }
    let devices: [Device]
    do { devices = try Devices.list().filter(\.wired) } catch { fail("\(error)") }
    guard let device = udid.map({ u in devices.first { $0.udid == u } }) ?? devices.first else {
        fail(udid.map { "no iPhone with UDID \($0) on USB" } ?? "no iPhone on USB; plug one in and tap Trust on it")
    }
    guard let helper = hidHelper() else { fail("dmb-hid not found; reinstall Twin") }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: helper)
    process.arguments = [device.udid, "--ui"]
    let output = Pipe()
    process.standardOutput = output
    do { try process.run() } catch { fail("cannot start dmb-hid: \(error.localizedDescription)") }
    // Read while waiting, so a full pipe never stalls dmb-hid
    var data = Data()
    let read = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
        data = output.fileHandleForReading.readDataToEndOfFile()
        read.signal()
    }
    // A walk through a long list takes a while; a hung phone takes forever
    guard process.waitUntilExit(timeout: 180) else { fail("dmb-hid --ui timed out reading \(device.name)'s screen") }
    guard read.wait(timeout: .now() + 5) == .success else { fail("dmb-hid --ui left its output open") }
    guard process.terminationStatus == 0 else { exit(process.terminationStatus) }
    if json {
        FileHandle.standardOutput.write(data)
        return
    }
    guard let elements = try? JSONDecoder().decode([UIElement].self, from: data) else {
        fail("dmb-hid sent something unexpected")
    }
    if elements.isEmpty { print("Nothing readable on \(device.name)'s screen"); return }
    for e in elements {
        var line = "\(e.index)  \(e.label)"
        if let value = e.value, !value.isEmpty { line += "  = \(value)" }
        if let traits = e.traits, !traits.isEmpty { line += "  (\(traits))" }
        if let id = e.identifier, !id.isEmpty, id != e.label { line += "  #\(id)" }
        print(line)
    }
}

func pane(_ args: [String]) {
    guard args.count >= 2, let phone = PaneRequest.Phone(rawValue: args[0]), ["show", "hide"].contains(args[1]),
          let index = args.firstIndex(of: "--udid"), index + 1 < args.count else {
        fail("usage: dmb pane android|iphone show|hide --udid UDID")
    }
    PaneRequest(pane: phone, visible: args[1] == "show").post(udid: args[index + 1])
}

func permissionGuide(_ args: [String]) {
    guard let kind = args.first, ["downloads", "local-network", "camera"].contains(kind) else {
        fail("usage: dmb permission downloads|local-network|camera [--open-settings-only]")
    }
    guard let binary = twinBinary() else { fail("Twin Mirror not found; reinstall Twin") }
    var launchArgs = ["--permission-guide", kind]
    if args.contains("--open-settings-only") {
        launchArgs.append("--open-settings-only")
    }
    do {
        _ = try launch(binary, launchArgs, activates: false)
    } catch {
        fail("cannot start permission guide: \(error.localizedDescription)")
    }
}

var args = Array(CommandLine.arguments.dropFirst())
switch args.first {
case "status", "list": status(json: args.contains("--json"))
case "mirror": mirror(Array(args.dropFirst()))
case "android-probe": androidProbe(Array(args.dropFirst()))
case "devices": devices(Array(args.dropFirst()))
case "android": android(Array(args.dropFirst()))
case "pane": pane(Array(args.dropFirst()))
case "permission": permissionGuide(Array(args.dropFirst()))
case "ui": uiTree(Array(args.dropFirst()))
case "iphone-probe": iphoneProbe(Array(args.dropFirst()))
case "--version", "-V": print("dmb 1.4.0")
case nil, "-h", "--help", "help": print(usage)
default: fail("unknown command \(args[0])\n\n\(usage)")
}
