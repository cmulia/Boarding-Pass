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
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        // Read stderr concurrently so a chatty tool can't block on a full pipe.
        var errData = Data()
        let errDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            errData = err.fileHandleForReading.readDataToEndOfFile()
            errDone.signal()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        errDone.wait()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let detail = String(decoding: errData + data, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            throw F3Error("\((path as NSString).lastPathComponent) could not complete: \(args.first ?? "")"
                + (detail.isEmpty ? "" : " (\(detail.trimmingCharacters(in: .whitespaces)))"))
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

/// The physical disk that would be wiped by "Erase drive first".
struct WholeDisk: Equatable {
    let identifier: String
    let mediaName: String
    let size: Int64
    /// Names of the volumes currently on it, for the warning.
    let volumes: [String]
}

extension VolumeGuard {
    /// Physical whole disks behind a volume (APFS volumes resolve through their physical stores).
    static func physicalParents(of d: DiskInfo) throws -> [String] {
        if d.physicalStores.isEmpty { return [d.parentWholeDisk ?? d.deviceIdentifier ?? ""] }
        return try d.physicalStores.map { store in
            let s = try Shell.diskInfo("/dev/" + store)
            return s.parentWholeDisk ?? s.deviceIdentifier ?? ""
        }
    }

    /// Confirms the volume's disk may be erased and describes it. Requirements:
    /// exactly one physical disk, which is external+physical or the built-in SD slot,
    /// and is not the disk the Mac started up from.
    func eraseTarget(for d: DiskInfo) throws -> WholeDisk {
        let parents = try Self.physicalParents(of: d)
        guard parents.count == 1, let whole = parents.first, F3Parse.isWholeDiskIdentifier(whole) else {
            throw F3Error("This volume spans more than one disk, so it can't be erased here.")
        }
        let info = try Shell.diskInfo("/dev/" + whole)
        let external = F3Parse.externalDisks(try Shell.run("/usr/sbin/diskutil", ["list", "external", "physical"]))
        guard external.contains(whole) || info.isBuiltInSDWholeDisk else {
            throw F3Error("\(whole) is not an external physical disk or SD card, so it can't be erased here.")
        }
        let startup = try Self.physicalParents(of: try Shell.diskInfo("/"))
        guard !startup.contains(whole) else { throw F3Error("\(whole) is the startup disk. It will never be erased.") }

        let list = try Shell.run("/usr/sbin/diskutil", ["list", "-plist", "/dev/" + whole])
        let volumes = F3Parse.partitions(ofDisk: whole, listPlist: Data(list.utf8))
            .map { $0.volumeName ?? $0.identifier }
        return WholeDisk(identifier: whole, mediaName: info.mediaName ?? "Unknown drive",
                         size: info.diskSize, volumes: volumes)
    }

    /// After `diskutil eraseDisk`, finds the freshly mounted volume on `whole` (waits up to ~10 s).
    static func mountedVolume(on whole: String) throws -> DiskInfo {
        for attempt in 0..<10 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 1) }
            let list = try Shell.run("/usr/sbin/diskutil", ["list", "-plist", "/dev/" + whole])
            let mounted = F3Parse.partitions(ofDisk: whole, listPlist: Data(list.utf8))
                .filter { ($0.mountPoint ?? "").hasPrefix("/Volumes/") }
            if mounted.count == 1, let part = mounted.first {
                let info = try Shell.diskInfo("/dev/" + part.identifier)
                if info.parentWholeDisk == whole, info.mountPoint != nil, !(info.volumeUUID ?? "").isEmpty { return info }
            } else if mounted.count > 1 {
                throw F3Error("More than one volume appeared on \(whole) after erasing.")
            }
        }
        throw F3Error("The erased drive did not mount. Re-insert it and test it without erasing.")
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
