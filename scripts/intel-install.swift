import Foundation
import AppKit
import Darwin

struct Transaction: Decodable {
    let target: String
    let version: String
    let oldPid: Int32
    let token: String
    let failedPath: String
}
struct Health: Decodable { let token: String; let version: String; let pid: Int32 }
enum InstallError: Error { case invalid(String) }
let fm = FileManager.default
func log(_ s: String) { print(s); fflush(stdout) }
func waitUntil(_ seconds: Double, _ predicate: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        if predicate() { return true }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    } while Date() < end
    return predicate()
}
func running(_ pid: Int32) -> Bool {
    if kill(pid, 0) == 0 { return true }
    return errno != ESRCH
}
func launch(_ url: URL, args: [String]) throws -> NSRunningApplication {
    let config = NSWorkspace.OpenConfiguration()
    config.arguments = args
    config.createsNewApplicationInstance = true
    var result: NSRunningApplication?
    var fault: Error?
    var done = false
    NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
        DispatchQueue.main.async {
            result = app; fault = error; done = true
        }
    }
    guard waitUntil(35, { done }) else { throw InstallError.invalid("Launch timed out; inspect before rollback") }
    if let fault = fault { throw fault }
    guard let result = result else { throw InstallError.invalid("Launch returned no application") }
    guard result.processIdentifier > 1, !result.isTerminated else {
        throw InstallError.invalid("Application exited before launch completed (pid=\(result.processIdentifier))")
    }
    guard sameApp(result, url) else {
        throw InstallError.invalid("Unexpected launched application (pid=\(result.processIdentifier), bundle=\(result.bundleURL?.path ?? "nil"), expected=\(url.path))")
    }
    return result
}
func sameApp(_ app: NSRunningApplication, _ target: URL) -> Bool {
    return app.bundleURL?.resolvingSymlinksInPath().path == target.path
}
func install() throws {
    guard CommandLine.arguments.count == 2 else { throw InstallError.invalid("Missing transaction directory") }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).standardizedFileURL
    guard root.lastPathComponent.hasPrefix(".bb-intel-update-"), root.resolvingSymlinksInPath().path == root.path else {
        throw InstallError.invalid("Invalid transaction directory")
    }
    let tx = try JSONDecoder().decode(Transaction.self, from: Data(contentsOf: root.appendingPathComponent("transaction.json")))
    let target = URL(fileURLWithPath: tx.target, isDirectory: true).standardizedFileURL
    let candidate = root.appendingPathComponent("candidate.app", isDirectory: true)
    let backup = root.appendingPathComponent("backup.app", isDirectory: true)
    let rejected = root.appendingPathComponent("rejected.app", isDirectory: true)
    let health = root.appendingPathComponent("healthy.json")
    guard target.lastPathComponent == "bb.app", target.deletingLastPathComponent().path == root.deletingLastPathComponent().path,
          target.resolvingSymlinksInPath().path == target.path, candidate.resolvingSymlinksInPath().path == candidate.path,
          tx.oldPid > 1, tx.token.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil,
          tx.version.range(of:"^[0-9]+\\.[0-9]+\\.[0-9]+$",options:.regularExpression) != nil,
          fm.fileExists(atPath: target.path), fm.fileExists(atPath: candidate.path),
          !fm.fileExists(atPath: backup.path), !fm.fileExists(atPath: health.path) else {
        throw InstallError.invalid("Invalid update transaction")
    }
    if let old = NSRunningApplication(processIdentifier: tx.oldPid), !sameApp(old,target) {
        throw InstallError.invalid("Original process does not match the target app")
    }
    guard waitUntil(120, { !running(tx.oldPid) }) else { throw InstallError.invalid("Old BB did not exit; leaving it untouched") }
    let targetRunning = { NSWorkspace.shared.runningApplications.contains { sameApp($0,target) && !$0.isTerminated } }
    guard !targetRunning() else { throw InstallError.invalid("Another BB process is running") }
    // Both paths are on the same filesystem. Never delete the last good bundle.
    try fm.moveItem(at: target, to: backup)
    var launched: NSRunningApplication?
    do {
        try fm.moveItem(at: candidate, to: target)
        let app = try launch(target,args:["--bb-intel-health="+root.path,"--bb-intel-token="+tx.token])
        launched = app
        _ = waitUntil(180) {
            if app.isTerminated { return true }
            guard !app.isTerminated, let data=try? Data(contentsOf:health),
                  let h=try? JSONDecoder().decode(Health.self,from:data) else { return false }
            return h.token==tx.token && h.version==tx.version && h.pid==app.processIdentifier
        }
        let healthy = (try? JSONDecoder().decode(Health.self,from:Data(contentsOf:health))).map { $0.token == tx.token && $0.version == tx.version && $0.pid == app.processIdentifier } ?? false
        guard healthy, !app.isTerminated, !waitUntil(5,{app.isTerminated}) else { throw InstallError.invalid("New app did not stay healthy") }
        log("SUCCESS \(tx.version); previous bundle retained at \(backup.path)")
    } catch {
        log("Update failed: \(error)")
        if let app = launched, sameApp(app,target), !app.isTerminated {
            _ = app.terminate()
            _ = waitUntil(30,{app.isTerminated})
        }
        // If LaunchServices started an untracked process or quit was declined,
        // preserve both copies and refuse to replace a live app.
        guard !targetRunning() else { throw InstallError.invalid("New app still running; backup retained at "+backup.path) }
        if fm.fileExists(atPath:target.path) { try fm.moveItem(at:target,to:rejected) }
        try fm.moveItem(at:backup,to:target)
        let failed=URL(fileURLWithPath:tx.failedPath)
        let marker = try JSONSerialization.data(withJSONObject:["version":tx.version])
        try marker.write(to:failed,options:.atomic)
        log("ROLLED BACK \(tx.version)")
        let restored = try launch(target,args:[])
        log("Restored application launched (pid=\(restored.processIdentifier))")
    }
}
do { try install() }
catch { log("Installer stopped safely: \(error)"); exit(1) }
