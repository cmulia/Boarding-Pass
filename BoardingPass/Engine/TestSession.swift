import AppKit
import Foundation

/// Drives one F3 write/verify run and publishes its state to the UI.
/// All @Published properties are only touched on the main thread; the run itself
/// happens on a background queue.
final class TestSession: ObservableObject {
    static let shared = TestSession()

    enum Screen { case start, confirm, running, result }

    struct Candidate {
        let volumePath: String
        let device: String
        let uuid: String
        let name: String
        let free: Int64
        let capacity: Int64
        /// The physical disk "Erase drive first" would wipe, or nil if erasing isn't allowed.
        var eraseDisk: WholeDisk?
        /// Why erasing isn't offered for this drive.
        var eraseBlockedReason: String?
    }

    struct EraseRequest {
        let disk: WholeDisk
        let format: EraseFormat
        let name: String
    }

    struct Outcome {
        let verdict: F3Parse.Verdict
        let note: String
        let name: String
        let asset: String
        let device: String
        let dataOK: String
        let dataLost: String
        let writeRate: String
        let readRate: String
        let logDir: String
    }

    @Published var screen: Screen = .start
    @Published var alert: (title: String, message: String)?
    @Published var candidate: Candidate?
    @Published var assetID = ""
    @Published var eraseFirst = false
    @Published var eraseFormat = EraseFormat.exfat
    @Published var eraseName = ""
    @Published var erasing = false

    @Published var phaseText = "Preparing…"
    @Published var infoText = ""
    @Published var timeText = ""
    @Published var overall = 0.0
    @Published var stopRequested = false

    @Published var outcome: Outcome?
    @Published var canClean = false
    @Published var statusText = ""

    var isRunning: Bool { screen == .running }

    private let workDirName = "Boarding-Pass-Work"
    /// Work folder name used before the rename; a leftover one also blocks a new run.
    private let legacyWorkDirName = "F3-Tester-Work"
    private let lock = NSLock()
    private var child: Process?
    private var stopFlag = false
    private var cleanupTarget: (volumeGuard: VolumeGuard, volume: String, work: String, token: String)?

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: - F3 tools

    static var toolsDirectory: String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers").path
        return [bundled, "/opt/homebrew/bin", "/usr/local/bin"].first { dir in
            ["f3write", "f3read"].allSatisfy { FileManager.default.isExecutableFile(atPath: dir + "/" + $0) }
        }
    }

    // MARK: - Step 1: choose a drive

    func chooseDrive() {
        guard Self.toolsDirectory != nil else {
            alert = ("F3 not found", "The bundled f3write/f3read tools are missing. Reinstall Boarding Pass, or in Terminal run: brew install f3")
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Boarding Pass: Choose a card or drive"
        panel.directoryURL = URL(fileURLWithPath: "/Volumes")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.prompt = "Select drive"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let vol = url.path
            let d = try Shell.diskInfo(vol)
            let device = d.deviceIdentifier ?? ""
            let uuid = (d.volumeUUID ?? "").uppercased()
            guard !uuid.isEmpty, d.mountPoint == vol, FileManager.default.isWritableFile(atPath: vol) else {
                throw F3Error("Choose the top level of a writable external volume with a volume UUID, not a folder.")
            }
            let g = VolumeGuard(device: device, uuid: uuid)
            try g.check(vol)
            var eraseDisk: WholeDisk?, blocked: String?
            do { eraseDisk = try g.eraseTarget(for: d) } catch { blocked = error.localizedDescription }
            // A nearly full drive can still be tested if it will be erased first.
            guard d.volumeFreeSpace >= 1_048_576 || eraseDisk != nil else {
                throw F3Error("Cannot confirm at least 1 MiB free on this volume.")
            }
            let name = d.volumeName ?? url.lastPathComponent
            candidate = Candidate(volumePath: vol, device: device, uuid: uuid, name: name,
                                  free: d.volumeFreeSpace, capacity: d.volumeTotalSpace,
                                  eraseDisk: eraseDisk, eraseBlockedReason: blocked)
            assetID = ""
            eraseFirst = false
            eraseFormat = .exfat
            eraseName = EraseFormat.exfat.sanitizedName(name)
            screen = .confirm
        } catch {
            alert = ("Test not started", error.localizedDescription)
        }
    }

    func cancelConfirm() {
        candidate = nil
        screen = .start
    }

    // MARK: - Step 2: run

    func start() {
        guard let c = candidate, let tools = Self.toolsDirectory else { return }
        let asset = assetID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !eraseFirst, c.free < 1_048_576 {
            alert = ("Not enough free space", "This drive has less than 1 MiB free. Tick “Erase drive first”, or free up space.")
            return
        }
        var erase: EraseRequest?
        if eraseFirst {
            guard let disk = c.eraseDisk else { return }
            let name = eraseFormat.sanitizedName(eraseName)
            let ask = NSAlert()
            ask.alertStyle = .critical
            ask.messageText = "Erase \(disk.mediaName)?"
            let size = ByteCountFormatter.string(fromByteCount: disk.size, countStyle: .decimal)
            let vols = disk.volumes.isEmpty ? "" : "\n\nVolumes that will be deleted: " + disk.volumes.joined(separator: ", ")
            ask.informativeText = "Everything on \(disk.identifier) (\(size)) will be permanently deleted and the drive "
                + "reformatted as \(eraseFormat.shortName) named “\(name)”. This cannot be undone.\(vols)"
            ask.addButton(withTitle: "Cancel")
            let eraseButton = ask.addButton(withTitle: "Erase and Test")
            eraseButton.hasDestructiveAction = true
            guard ask.runModal() == .alertSecondButtonReturn else { return }
            erase = EraseRequest(disk: disk, format: eraseFormat, name: name)
        }
        locked { stopFlag = false }
        stopRequested = false
        phaseText = "Preparing…"; infoText = ""; timeText = ""; overall = 0
        outcome = nil; canClean = false; statusText = ""; cleanupTarget = nil
        erasing = erase != nil
        screen = .running
        DispatchQueue.global(qos: .userInitiated).async {
            self.run(c, erase: erase, asset: asset, tools: tools)
        }
    }

    func requestStop() {
        let ask = NSAlert()
        ask.messageText = "Stop this test?"
        ask.informativeText = "An interrupted run is recorded as NEED TESTING."
        ask.addButton(withTitle: "Continue testing")
        ask.addButton(withTitle: "Stop test")
        guard ask.runModal() == .alertSecondButtonReturn else { return }
        stopRequested = true
        locked {
            stopFlag = true
            child?.terminate()
        }
    }

    private var stopped: Bool { locked { stopFlag } }

    private func ui(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }

    /// Optional erase step, then the test on the (possibly new) volume.
    private func run(_ c: Candidate, erase: EraseRequest?, asset: String, tools: String) {
        guard let erase else { return runTest(c, asset: asset, tools: tools, eraseNote: "") }
        ui {
            self.phaseText = "Erasing \(erase.disk.mediaName)…"
            self.infoText = "Formatting \(erase.disk.identifier) as \(erase.format.shortName) “\(erase.name)”"
            self.timeText = "Usually takes a few seconds"
        }
        do {
            let fresh = try performErase(c, erase)
            ui { self.erasing = false }
            runTest(fresh, asset: asset, tools: tools,
                    eraseNote: " | Erased as \(erase.format.shortName) \"\(erase.name)\" before test")
        } catch {
            let message = "Erase failed: " + error.localizedDescription
            ui {
                self.erasing = false
                self.alert = ("Test not started", message)
                self.screen = .start
            }
        }
    }

    /// Re-verifies the drive, erases its whole physical disk, and returns the new volume as a candidate.
    private func performErase(_ c: Candidate, _ erase: EraseRequest) throws -> Candidate {
        let g = VolumeGuard(device: c.device, uuid: c.uuid)
        let d = try g.check(c.volumePath)
        guard try g.eraseTarget(for: d).identifier == erase.disk.identifier else {
            throw F3Error("The drive changed since it was chosen. Nothing was erased.")
        }
        try Shell.run("/usr/sbin/diskutil", erase.format.diskutilArguments(name: erase.name, wholeDisk: erase.disk.identifier))

        let n = try VolumeGuard.mountedVolume(on: erase.disk.identifier)
        guard let device = n.deviceIdentifier, let mount = n.mountPoint else { throw F3Error("The erased drive did not mount.") }
        let uuid = (n.volumeUUID ?? "").uppercased()
        try VolumeGuard(device: device, uuid: uuid).check(mount)
        return Candidate(volumePath: mount, device: device, uuid: uuid, name: n.volumeName ?? erase.name,
                         free: n.volumeFreeSpace, capacity: n.volumeTotalSpace)
    }

    // swiftlint:disable:next function_body_length
    private func runTest(_ c: Candidate, asset: String, tools: String, eraseNote: String) {
        let fm = FileManager.default
        let g = VolumeGuard(device: c.device, uuid: c.uuid)
        let runDate = Date()
        let logDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/F3 Logs").path
        let stem = "F3-" + ISO8601DateFormatter().string(from: runDate)
            .replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: ".", with: "-")
            + "-" + UUID().uuidString.prefix(8)
        let token = stem + ".owner"

        var vol = c.volumePath
        var work = vol + "/" + workDirName
        var log: FileHandle?
        var verdict = F3Parse.Verdict.needTesting
        var note = ""
        var rates = ["", ""]
        var bytes: Int64 = 0
        var readLog = ""

        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.idleSystemSleepDisabled, .userInitiated], reason: "F3 media test in progress")
        defer { ProcessInfo.processInfo.endActivity(activity) }

        func sameWork() throws {
            let d = try g.check(vol)
            guard d.mountPoint == vol, fm.fileExists(atPath: work + "/" + token) else {
                throw F3Error("Test folder or volume changed.")
            }
        }

        func phase(_ index: Int) throws {
            try sameWork()
            let tool = tools + (index == 0 ? "/f3write" : "/f3read")
            let raw = try Files.openForAppend(logDir + "/" + stem + (index == 0 ? "-write.log" : "-read.log"))
            defer { try? raw.close() }

            let p = Process()
            p.executableURL = URL(fileURLWithPath: tool)
            p.arguments = ["--show-progress=1", work]
            p.environment = Shell.environment
            let pipe = Pipe()
            p.standardOutput = pipe
            p.standardError = pipe
            let label = (index == 0 ? "1 of 2  ·  Writing" : "2 of 2  ·  Verifying") + "  |  " + c.name
            ui { self.phaseText = label }

            try locked {
                if stopFlag { throw F3Error("Stopped by operator.") }
                try p.run()
                child = p
            }
            try? pipe.fileHandleForWriting.close()
            defer {
                locked { child = nil }
                if p.isRunning { p.terminate(); p.waitUntilExit() }
            }

            let started = Date()
            var pct = 0.0, speed = "", suffix = "", summary = ""
            var writeError = false, badRead = false
            let reader = pipe.fileHandleForReading
            while true {
                let data = reader.availableData
                if data.isEmpty { break }
                raw.write(data)
                let part = String(decoding: data, as: UTF8.self)
                let buffer = suffix + part
                if let pr = F3Parse.lastProgress(in: buffer) { pct = max(pct, pr.percent); speed = pr.speed }
                if F3Parse.hasWriteProblem(buffer) { writeError = true }
                if F3Parse.hasReadProblem(buffer) { badRead = true }
                suffix = String(buffer.suffix(200))
                summary = String((summary + part).suffix(18_000))

                let elapsed = Date().timeIntervalSince(started)
                let overallPct = (Double(index) * 100 + pct) / 2
                let info = "\(Int(overallPct))% overall   ·   " + String(format: "%.1f", pct) + "% of this phase"
                    + (speed.isEmpty ? "" : "   ·   " + speed)
                let time: String
                if stopped { time = "Stopping…" } else if pct > 0, pct < 100, elapsed > 2 {
                    time = "Est. " + F3Parse.duration(elapsed * (100 - pct) / pct) + " left in "
                        + (index == 0 ? "write" : "read") + " phase"
                } else { time = "Estimating phase time…" }
                ui { self.overall = overallPct; self.infoText = info; self.timeText = time }
            }
            p.waitUntilExit()
            if stopped { throw F3Error("Stopped by operator.") }

            let rc = p.terminationStatus
            if index == 0, rc != 0 || writeError { throw F3Error("F3 write failed or was incomplete. See the write log.") }
            if index == 1 {
                readLog = summary
                verdict = F3Parse.verdict(readLog: summary, exitCode: badRead ? 1 : rc, bytesWritten: bytes)
            }
            rates[index] = F3Parse.averageSpeed(in: summary) ?? speed
        }

        do {
            try g.check(vol)
            try fm.createDirectory(atPath: logDir, withIntermediateDirectories: true)
            let h = try Files.openForAppend(logDir + "/" + stem + ".log")
            log = h
            Files.append(h, "Volume: \(c.name) | UUID: \(c.uuid) | Asset: \(asset) | Start: \(runDate)\(eraseNote)\n")

            if let existing = [workDirName, legacyWorkDirName].first(where: { fm.fileExists(atPath: vol + "/" + $0) }) {
                throw F3Error("\(existing) already exists. Do not start a second test. After any previous test "
                    + "has stopped, remove its work folder manually and try again.")
            }
            try fm.createDirectory(atPath: work, withIntermediateDirectories: false)
            guard fm.createFile(atPath: work + "/" + token, contents: nil) else { throw F3Error("Cannot create the test folder marker.") }

            try phase(0)
            try sameWork()
            bytes = try Self.testBytes(in: work)
            if bytes <= 0 || Double(bytes) < Double(c.free) * 0.98 {
                throw F3Error("Write coverage was too low compared with available space; no PASS issued.")
            }

            ui {
                self.phaseText = "Remounting " + c.name; self.overall = 50
                self.timeText = "Preparing to verify…"; self.infoText = "50% overall"
            }
            if stopped { throw F3Error("Stopped by operator.") }
            try g.check(vol)
            try Shell.run("/usr/sbin/diskutil", ["unmount", "/dev/" + c.device])
            try g.check("/dev/" + c.device, unmounted: true)
            try Shell.run("/usr/sbin/diskutil", ["mount", "/dev/" + c.device])
            guard let newVol = try g.check("/dev/" + c.device).mountPoint else { throw F3Error("Volume did not remount.") }
            vol = newVol
            work = vol + "/" + workDirName
            try sameWork()

            try phase(1)
            note = switch verdict {
            case .pass: "All written test bytes verified."
            case .fail: "F3 reported data loss."
            case .needTesting: "F3 could not confirm a complete readback."
            }
        } catch {
            note = error.localizedDescription
            verdict = .needTesting
        }

        guard let log else {
            let message = note
            ui {
                self.alert = ("Test not started", message)
                self.screen = .start
            }
            return
        }

        let good = F3Parse.stat("Data OK", in: readLog)
        let lost = F3Parse.stat("Data LOST", in: readLog)
        Files.append(log, "Result: \(verdict.rawValue) | \(note)\nTest bytes: \(bytes)\n"
            + "Write: \(rates[0]) | Read: \(rates[1])\nFinished: \(Date())\n")
        try? log.close()
        do {
            let csv = try Files.openForAppend(logDir + "/f3_results.csv")
            if csv.offsetInFile == 0 {
                Files.append(csv, "Date,Asset ID,Volume,Device,Data OK,Data LOST,Write speed,Read speed,Result,Log file\n")
            }
            let cal = Calendar.current.dateComponents([.day, .month, .year], from: runDate)
            let date = "\(cal.day ?? 0)/\(cal.month ?? 0)/\(cal.year ?? 0)"
            Files.append(csv, F3Parse.csvRow([date, asset, c.name, c.device, good?.display ?? "", lost?.display ?? "",
                                              rates[0], rates[1], verdict.rawValue, stem + ".log"]))
            try? csv.close()
        } catch {
            note += "\nLog save error: " + error.localizedDescription
        }

        let cleanable = (try? sameWork()) != nil
        let result = Outcome(verdict: verdict, note: note, name: c.name, asset: asset, device: c.device,
                             dataOK: good?.display ?? "Not reported", dataLost: lost?.display ?? "Not reported",
                             writeRate: rates[0].isEmpty ? "Not reported" : rates[0],
                             readRate: rates[1].isEmpty ? "Not reported" : rates[1], logDir: logDir)
        let target = (volumeGuard: g, volume: vol, work: work, token: token)
        ui {
            self.outcome = result
            self.canClean = cleanable
            self.cleanupTarget = cleanable ? target : nil
            self.statusText = cleanable ? "Test files remain on the drive until removed." : "Log folder: Desktop/F3 Logs"
            self.screen = .result
        }
    }

    /// Total size of the NNN.h2w files F3 wrote.
    static func testBytes(in work: String) throws -> Int64 {
        let fm = FileManager.default
        return try fm.contentsOfDirectory(atPath: work)
            .filter { F3Parse.re(#"^\d+\.h2w$"#).firstMatch(in: $0, range: $0.fullRange) != nil }
            .reduce(Int64(0)) { total, name in
                guard let size = try fm.attributesOfItem(atPath: work + "/" + name)[.size] as? NSNumber else {
                    throw F3Error("Could not read the size of \(name).")
                }
                return total + size.int64Value
            }
    }

    // MARK: - Step 3: result actions

    func openLogs() {
        guard let dir = outcome?.logDir else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: dir))
    }

    func removeTestFiles() {
        guard let t = cleanupTarget, let name = outcome?.name else { return }
        let ask = NSAlert()
        ask.messageText = "Remove this run’s test files?"
        ask.informativeText = "This frees the space used by F3 on \(name). The result and logs will be kept."
        ask.addButton(withTitle: "Keep files")
        ask.addButton(withTitle: "Remove test files")
        guard ask.runModal() == .alertSecondButtonReturn else { return }
        do {
            let fm = FileManager.default
            let d = try t.volumeGuard.check(t.volume)
            guard d.mountPoint == t.volume, fm.fileExists(atPath: t.work + "/" + t.token) else {
                throw F3Error("Test folder or volume changed.")
            }
            let entries = try fm.contentsOfDirectory(atPath: t.work)
            let h2w = F3Parse.re(#"^\d+\.h2w$"#)
            if entries.contains(where: { $0 != t.token && h2w.firstMatch(in: $0, range: $0.fullRange) == nil }) {
                throw F3Error("Unexpected file in test directory. Nothing removed.")
            }
            for name in entries where name != t.token { try fm.removeItem(atPath: t.work + "/" + name) }
            try fm.removeItem(atPath: t.work + "/" + t.token)
            try fm.removeItem(atPath: t.work)
            canClean = false
            cleanupTarget = nil
            statusText = "Test files removed. Result and logs are kept."
        } catch {
            alert = ("Cleanup incomplete", error.localizedDescription)
        }
    }

    func done() {
        outcome = nil
        candidate = nil
        screen = .start
    }
}
