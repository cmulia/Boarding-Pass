import Foundation

/// Pure parsing / decision helpers. No side effects, so everything here is unit-tested.
enum F3Parse {
    struct Progress: Equatable {
        var percent: Double
        var speed: String
    }

    struct Stat: Equatable {
        var display: String
        var sectors: Int
    }

    enum Verdict: String {
        case pass = "PASS"
        case fail = "FAIL"
        case needTesting = "NEED TESTING"
    }

    // MARK: - f3write / f3read output

    private static let progressRE = re(#"(\d+(?:\.\d+)?)%\s*--\s*([\d.]+\s+[^\s]+/s)"#)
    private static let averageRE = re(#"Average (?:sequential )?(?:write|writing|read|reading) speed:\s*(?:Avg:\s*)?([\d.]+\s+[^\s]+/s)"#,
                                      .caseInsensitive)
    private static let writeProblemRE = re(#"write failure|no space!"#, .caseInsensitive)
    private static let readProblemRE = re(#"not fully read|read failure|missing file"#, .caseInsensitive)

    /// The most recent "12.34% -- 56.78 MB/s" progress sample in `text`.
    static func lastProgress(in text: String) -> Progress? {
        guard let m = progressRE.matches(in: text, range: text.fullRange).last,
              let pct = Double(text[m.range(at: 1)]) else { return nil }
        return Progress(percent: min(100, pct), speed: text[m.range(at: 2)])
    }

    /// Parses a summary line such as "Data OK: 16.00 MB (32760 sectors)".
    static func stat(_ label: String, in text: String) -> Stat? {
        let r = re(NSRegularExpression.escapedPattern(for: label) + #":\s*([^\r\n(]+?)\s*\((\d+) sectors?\)"#)
        guard let m = r.firstMatch(in: text, range: text.fullRange),
              let n = Int(text[m.range(at: 2)]) else { return nil }
        return Stat(display: text[m.range(at: 1)].trimmingCharacters(in: .whitespaces), sectors: n)
    }

    /// "Average sequential write speed: 359.03 MB/s" → "359.03 MB/s"
    static func averageSpeed(in text: String) -> String? {
        guard let m = averageRE.firstMatch(in: text, range: text.fullRange) else { return nil }
        return text[m.range(at: 1)]
    }

    static func hasWriteProblem(_ text: String) -> Bool { writeProblemRE.firstMatch(in: text, range: text.fullRange) != nil }
    static func hasReadProblem(_ text: String) -> Bool { readProblemRE.firstMatch(in: text, range: text.fullRange) != nil }

    /// PASS only when F3 verified every written byte, lost nothing and exited cleanly.
    static func verdict(readLog log: String, exitCode: Int32, bytesWritten: Int64) -> Verdict {
        let good = stat("Data OK", in: log)
        let lost = stat("Data LOST", in: log)
        if let lost, lost.sectors > 0 { return .fail }
        guard exitCode == 0, let good, lost != nil, bytesWritten > 0,
              Int64(good.sectors) * 512 == bytesWritten,
              !hasReadProblem(log) else { return .needTesting }
        return .pass
    }

    // MARK: - Formatting

    static func duration(_ seconds: Double) -> String {
        let sec = max(1, Int(seconds.rounded(.up)))
        if sec < 60 { return "\(sec) sec" }
        let min = Int((Double(sec) / 60).rounded(.up))
        return min < 60 ? "\(min) min" : "\(min / 60) hr \(min % 60) min"
    }

    /// One CSV row, quoted, with spreadsheet formula injection neutralised.
    static func csvRow(_ fields: [String]) -> String {
        fields.map { field -> String in
            var x = field
            if let first = x.first, "=+@-\t\r".contains(first) { x = "'" + x }
            return "\"" + x.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }.joined(separator: ",") + "\n"
    }

    // MARK: - diskutil

    static func isDiskIdentifier(_ s: String?) -> Bool {
        guard let s else { return false }
        return re(#"^disk[0-9]+(?:s[0-9]+)*$"#).firstMatch(in: s, range: s.fullRange) != nil
    }

    /// Whole-disk identifiers from `diskutil list external physical`.
    static func externalDisks(_ text: String) -> [String] {
        re(#"^/dev/(disk\d+)\s+\(external,\s*physical\):"#, .anchorsMatchLines)
            .matches(in: text, range: text.fullRange)
            .map { text[$0.range(at: 1)] }
    }

    static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        // Patterns are compile-time constants (or escaped labels), so this cannot fail.
        try! NSRegularExpression(pattern: pattern, options: options)
    }
}

/// The subset of `diskutil info` this app relies on.
struct DiskInfo: Equatable {
    var deviceIdentifier: String?
    var parentWholeDisk: String?
    var mountPoint: String?
    var volumeUUID: String?
    var volumeName: String?
    var protocolName: String?
    var location: String?
    var removable: String?
    var mediaReadOnly: String?
    var volumeReadOnly: String?
    var isVirtual = false
    var physicalStores: [String] = []
    var volumeFreeSpace: Int64 = 0
    var volumeTotalSpace: Int64 = 0

    static func parse(_ text: String) -> DiskInfo {
        var fields: [String: String] = [:]
        var stores: [String] = []
        let lineRE = F3Parse.re(#"^\s*([^:]+):\s*(.*?)\s*$"#)
        let storeKeyRE = F3Parse.re(#"^APFS Physical Stores?(?: \d+)?$"#, .caseInsensitive)
        let diskRE = F3Parse.re(#"\bdisk\d+(?:s\d+)*\b"#)
        for line in text.components(separatedBy: .newlines) {
            guard let m = lineRE.firstMatch(in: line, range: line.fullRange) else { continue }
            let key = line[m.range(at: 1)].trimmingCharacters(in: .whitespaces)
            let value = line[m.range(at: 2)]
            fields[key] = value
            if storeKeyRE.firstMatch(in: key, range: key.fullRange) != nil {
                stores += diskRE.matches(in: value, range: value.fullRange).map { value[$0.range] }
            }
        }
        func field(_ k: String) -> String? { fields[k].flatMap { $0.isEmpty ? nil : $0 } }
        func bytes(_ k: String) -> Int64 {
            guard let v = fields[k],
                  let m = F3Parse.re(#"\((\d+) Bytes\)"#, .caseInsensitive).firstMatch(in: v, range: v.fullRange)
            else { return 0 }
            return Int64(v[m.range(at: 1)]) ?? 0
        }
        return DiskInfo(deviceIdentifier: field("Device Identifier"),
                        parentWholeDisk: field("Part of Whole"),
                        mountPoint: field("Mount Point"),
                        volumeUUID: field("Volume UUID"),
                        volumeName: field("Volume Name"),
                        protocolName: field("Protocol"),
                        location: field("Device Location"),
                        removable: field("Removable Media"),
                        mediaReadOnly: field("Media Read-Only"),
                        volumeReadOnly: field("Volume Read-Only"),
                        isVirtual: fields["Virtual Or Physical"] == "Virtual",
                        physicalStores: stores,
                        volumeFreeSpace: bytes("Volume Free Space"),
                        volumeTotalSpace: bytes("Volume Total Space"))
    }

    /// A partition on the Mac's own SD card slot.
    var isBuiltInSD: Bool {
        guard location == "Internal", protocolName == "Secure Digital", removable == "Removable", !isVirtual,
              let dev = deviceIdentifier, let parent = parentWholeDisk,
              F3Parse.re(#"^disk\d+s\d+$"#).firstMatch(in: dev, range: dev.fullRange) != nil,
              F3Parse.re(#"^disk\d+$"#).firstMatch(in: parent, range: parent.fullRange) != nil
        else { return false }
        return dev.hasPrefix(parent + "s")
    }
}

extension String {
    var fullRange: NSRange { NSRange(startIndex..., in: self) }
    subscript(r: NSRange) -> String {
        guard let range = Range(r, in: self) else { return "" }
        return String(self[range])
    }
}
