import Foundation

struct F3Error: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Shell {
    /// Environment for every child process: C locale so diskutil/F3 output parses predictably.
    static var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        return env
    }

    /// Runs a tool to completion and returns its stdout. Throws on a non-zero exit.
    @discardableResult
    static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw F3Error("\((path as NSString).lastPathComponent) could not complete: \(args.first ?? "")")
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func diskInfo(_ target: String) throws -> DiskInfo {
        DiskInfo.parse(try run("/usr/sbin/diskutil", ["info", target]))
    }
}

/// Re-verifies, before every risky step, that we are still talking to the exact
/// removable volume the user picked (same device id, same volume UUID).
struct VolumeGuard {
    let device: String
    let uuid: String

    @discardableResult
    func check(_ target: String, unmounted: Bool = false) throws -> DiskInfo {
        let d = try Shell.diskInfo(target)
        guard F3Parse.isDiskIdentifier(device), d.deviceIdentifier == device else {
            throw F3Error("Disk identifier changed: expected \(device), found \(d.deviceIdentifier ?? "nothing").")
        }
        guard !uuid.isEmpty, (d.volumeUUID ?? "").uppercased() == uuid else {
            throw F3Error("Volume UUID changed or is unavailable for \(device).")
        }
        if !unmounted {
            guard let mp = d.mountPoint,
                  F3Parse.re(#"^/Volumes/[^/]+$"#).firstMatch(in: mp, range: mp.fullRange) != nil else {
                throw F3Error("Not mounted at a removable volume root: \(d.mountPoint ?? "(not mounted)")")
            }
        }
        if d.mediaReadOnly == "Yes" || (!unmounted && d.volumeReadOnly != "No") {
            throw F3Error("The selected volume is not writable.")
        }
        if d.isBuiltInSD { return d }

        let external = F3Parse.externalDisks(try Shell.run("/usr/sbin/diskutil", ["list", "external", "physical"]))
        var parents: [String] = []
        if d.physicalStores.isEmpty {
            parents.append(d.parentWholeDisk ?? d.deviceIdentifier ?? "")
        } else {
            for store in d.physicalStores {
                let s = try Shell.diskInfo("/dev/" + store)
                parents.append(s.parentWholeDisk ?? s.deviceIdentifier ?? "")
            }
        }
        for id in parents where !external.contains(id) {
            throw F3Error("Cannot confirm \(id) is an external physical disk or removable SD card. "
                + "Volume: \(d.volumeName ?? device). Protocol: \(d.protocolName ?? "unknown"). "
                + "Location: \(d.location ?? "unknown"). No test authorised.")
        }
        return d
    }
}

enum Files {
    /// Opens (creating if needed) a file for appending.
    static func openForAppend(_ path: String) throws -> FileHandle {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path), !fm.createFile(atPath: path, contents: nil) {
            throw F3Error("Cannot create \(path)")
        }
        guard let h = FileHandle(forWritingAtPath: path) else { throw F3Error("Cannot open log for writing: \(path)") }
        h.seekToEndOfFile()
        return h
    }

    static func append(_ h: FileHandle, _ s: String) { h.write(Data(s.utf8)) }
}
