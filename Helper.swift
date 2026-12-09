// MultiClaudeHelper: the root half of lid-closed keep-awake.
//
// macOS lets only root change `pmset disablesleep` and Low Power Mode. This tiny daemon, shipped inside
// MultiClaude.app and registered with SMAppService, runs those four commands for MultiClaude and nothing
// else. It replaces the old /etc/sudoers.d rule, which macOS updates wipe: a daemon registered this way
// lives in the app bundle and survives system updates, and it is approved once in Login Items.
//
// Only a process signed like MultiClaude itself (same team, identifier me.somalabs.multiclaude) can
// connect. When that connection drops (MultiClaude quit or crashed), the helper undoes what it turned on,
// so a Mac is never left unable to sleep.
import Foundation
import Security

@objc protocol PowerHelperProtocol {
    func pmset(_ args: [String], reply: @escaping (Bool) -> Void)
    func version(reply: @escaping (String) -> Void)
}

let helperVersion = "1"
let allowed: [[String]] = [["-a", "disablesleep", "1"], ["-a", "disablesleep", "0"],
                           ["-b", "lowpowermode", "1"], ["-b", "lowpowermode", "0"]]

func log(_ s: String) { FileHandle.standardError.write(Data("MultiClaudeHelper: \(s)\n".utf8)) }

@discardableResult
func runPmset(_ args: [String]) -> Bool {
    guard allowed.contains(args) else { return false }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

// One per connection: remembers what this client turned on, to undo it when the client goes away.
final class Session: NSObject, PowerHelperProtocol {
    private let lock = NSLock()
    private var sleepDisabled = false
    private var lowPower = false

    func pmset(_ args: [String], reply: @escaping (Bool) -> Void) {
        let ok = runPmset(args)
        if ok {
            lock.lock()
            if args[1] == "disablesleep" { sleepDisabled = args[2] == "1" }
            if args[1] == "lowpowermode" { lowPower = args[2] == "1" }
            lock.unlock()
        }
        log("pmset \(args.joined(separator: " ")) \(ok ? "ok" : "refused")")
        reply(ok)
    }

    func version(reply: @escaping (String) -> Void) { reply(helperVersion) }

    func undo() {
        lock.lock(); let s = sleepDisabled, l = lowPower; sleepDisabled = false; lowPower = false; lock.unlock()
        if s { runPmset(["-a", "disablesleep", "0"]); log("client gone, sleep allowed again") }
        if l { runPmset(["-b", "lowpowermode", "0"]); log("client gone, Low Power Mode off") }
    }
}

// The team of this helper's own signature, so a fork signed by someone else checks for its own team.
func ownTeam() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any] else { return nil }
    return dict[kSecCodeInfoTeamIdentifier as String] as? String
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        let session = Session()
        c.exportedInterface = NSXPCInterface(with: PowerHelperProtocol.self)
        c.exportedObject = session
        c.invalidationHandler = { session.undo() }
        c.interruptionHandler = { session.undo() }
        c.resume()
        return true
    }
}

let label = "me.somalabs.multiclaude.helper"
let listener = NSXPCListener(machServiceName: label)
// An unsigned (ad hoc) build has no team: then nothing is accepted, rather than anything.
let requirement = ownTeam().map {
    "identifier \"me.somalabs.multiclaude\" and anchor apple generic and certificate leaf[subject.OU] = \"\($0)\""
} ?? "never"
listener.setConnectionCodeSigningRequirement(requirement)
let delegate = Delegate()
listener.delegate = delegate
listener.resume()
log("listening (\(requirement))")
RunLoop.main.run()
