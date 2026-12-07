import XCTest
@testable import BoardingPass

/// Fixtures in Fixtures/ are real output captured from F3 10.0 and diskutil
/// (UUIDs replaced with placeholders).
final class F3ParseTests: XCTestCase {
    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "txt"), "missing fixture \(name)")
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - f3write / f3read output

    func testProgressFromRealWriteOutput() throws {
        let p = try XCTUnwrap(F3Parse.lastProgress(in: try fixture("f3write")))
        XCTAssertEqual(p.percent, 81.98, accuracy: 0.001)
        XCTAssertEqual(p.speed, "731.23 MB/s")
    }

    func testProgressHandlesSplitChunks() {
        // Progress arrives in pipe chunks; the session keeps a 200-char suffix to catch split samples.
        XCTAssertNil(F3Parse.lastProgress(in: "12.5% -- 40.0"))
        XCTAssertEqual(F3Parse.lastProgress(in: "12.5% -- 40.0" + "0 MB/s")?.speed, "40.00 MB/s")
        XCTAssertEqual(F3Parse.lastProgress(in: "150.0% -- 1 MB/s")?.percent, 100)
    }

    func testReadSummary() throws {
        let log = try fixture("f3read")
        XCTAssertEqual(F3Parse.stat("Data OK", in: log), .init(display: "32.00 MB", sectors: 65528))
        XCTAssertEqual(F3Parse.stat("Data LOST", in: log), .init(display: "0.00 Bytes", sectors: 0))
        XCTAssertFalse(F3Parse.hasReadProblem(log))
    }

    func testAverageSpeedMatchesF3v10Wording() throws {
        // F3 10 says "write speed", older builds said "writing speed": both must parse.
        XCTAssertEqual(F3Parse.averageSpeed(in: try fixture("f3write")), "359.03 MB/s")
        XCTAssertEqual(F3Parse.averageSpeed(in: try fixture("f3read")), "2.60 GB/s")
        XCTAssertEqual(F3Parse.averageSpeed(in: "Average writing speed: 12.00 MB/s"), "12.00 MB/s")
        XCTAssertNil(F3Parse.averageSpeed(in: "nothing here"))
    }

    func testWriteProblems() throws {
        XCTAssertFalse(F3Parse.hasWriteProblem(try fixture("f3write")))
        XCTAssertTrue(F3Parse.hasWriteProblem("Write failure: Input/output error"))
        XCTAssertTrue(F3Parse.hasWriteProblem("No space!"))
    }

    // MARK: - Verdict

    func testVerdictPassWhenEveryByteVerified() throws {
        let log = try fixture("f3read")
        XCTAssertEqual(F3Parse.verdict(readLog: log, exitCode: 0, bytesWritten: 65528 * 512), .pass)
    }

    func testVerdictNeedsTestingWhenCoverageDiffers() throws {
        let log = try fixture("f3read")
        XCTAssertEqual(F3Parse.verdict(readLog: log, exitCode: 0, bytesWritten: 65528 * 512 + 512), .needTesting)
        XCTAssertEqual(F3Parse.verdict(readLog: log, exitCode: 0, bytesWritten: 0), .needTesting)
    }

    func testVerdictNeedsTestingOnBadExitOrReadProblem() throws {
        let log = try fixture("f3read")
        XCTAssertEqual(F3Parse.verdict(readLog: log, exitCode: 1, bytesWritten: 65528 * 512), .needTesting)
        XCTAssertEqual(F3Parse.verdict(readLog: log + "\nfile 2.h2w not fully read",
                                       exitCode: 0, bytesWritten: 65528 * 512), .needTesting)
        XCTAssertEqual(F3Parse.verdict(readLog: "", exitCode: 0, bytesWritten: 512), .needTesting)
    }

    func testVerdictFailsOnAnyLostData() {
        let log = "  Data OK: 1.00 GB (2097152 sectors)\nData LOST: 512.00 Byte (1 sector)\n"
        XCTAssertEqual(F3Parse.verdict(readLog: log, exitCode: 0, bytesWritten: 2_097_152 * 512), .fail)
        // Data loss wins even if the exit code is bad.
        XCTAssertEqual(F3Parse.verdict(readLog: log, exitCode: 1, bytesWritten: 0), .fail)
    }

    // MARK: - Formatting

    func testDuration() {
        XCTAssertEqual(F3Parse.duration(0.2), "1 sec")
        XCTAssertEqual(F3Parse.duration(59), "59 sec")
        XCTAssertEqual(F3Parse.duration(60), "1 min")
        XCTAssertEqual(F3Parse.duration(61), "2 min")
        XCTAssertEqual(F3Parse.duration(3600), "1 hr 0 min")
        XCTAssertEqual(F3Parse.duration(3661), "1 hr 2 min")
    }

    func testCSVEscapingAndFormulaInjection() {
        XCTAssertEqual(F3Parse.csvRow(["a", "b\"c"]), "\"a\",\"b\"\"c\"\n")
        XCTAssertEqual(F3Parse.csvRow(["=SUM(A1)", "+1", "-2", "@x", "ok"]),
                       "\"'=SUM(A1)\",\"'+1\",\"'-2\",\"'@x\",\"ok\"\n")
    }

    // MARK: - diskutil

    func testDiskIdentifier() {
        XCTAssertTrue(F3Parse.isDiskIdentifier("disk4"))
        XCTAssertTrue(F3Parse.isDiskIdentifier("disk4s1"))
        XCTAssertTrue(F3Parse.isDiskIdentifier("disk3s1s1"))
        XCTAssertFalse(F3Parse.isDiskIdentifier("/dev/disk4"))
        XCTAssertFalse(F3Parse.isDiskIdentifier("disk4; rm -rf /"))
        XCTAssertFalse(F3Parse.isDiskIdentifier(""))
        XCTAssertFalse(F3Parse.isDiskIdentifier(nil))
    }

    func testDiskInfoHFSImage() throws {
        let d = DiskInfo.parse(try fixture("diskutil-info-hfs"))
        XCTAssertEqual(d.deviceIdentifier, "disk8s1")
        XCTAssertEqual(d.parentWholeDisk, "disk8")
        XCTAssertEqual(d.mountPoint, "/Volumes/F3FX")
        XCTAssertEqual(d.volumeName, "F3FX")
        XCTAssertEqual(d.volumeUUID, "00000000-0000-4000-8000-000000000001")
        XCTAssertEqual(d.protocolName, "Disk Image")
        XCTAssertEqual(d.volumeFreeSpace, 40_923_136)
        XCTAssertEqual(d.volumeTotalSpace, 41_902_080)
        XCTAssertEqual(d.volumeReadOnly, "No")
        XCTAssertTrue(d.physicalStores.isEmpty)
        XCTAssertFalse(d.isBuiltInSD)
    }

    func testDiskInfoAPFSRootIsNeverBuiltInSD() throws {
        let d = DiskInfo.parse(try fixture("diskutil-info-apfs-root"))
        XCTAssertEqual(d.deviceIdentifier, "disk3s1s1")
        XCTAssertEqual(d.mountPoint, "/")
        XCTAssertEqual(d.location, "Internal")
        XCTAssertEqual(d.physicalStores, ["disk0s2"])
        XCTAssertFalse(d.isBuiltInSD)
    }

    func testBuiltInSDCardDetection() {
        var d = DiskInfo()
        d.deviceIdentifier = "disk5s1"; d.parentWholeDisk = "disk5"
        d.location = "Internal"; d.protocolName = "Secure Digital"; d.removable = "Removable"
        XCTAssertTrue(d.isBuiltInSD)

        var other = d; other.parentWholeDisk = "disk50"
        XCTAssertFalse(other.isBuiltInSD, "partition must belong to its parent disk")
        other = d; other.isVirtual = true
        XCTAssertFalse(other.isBuiltInSD)
        other = d; other.removable = "Fixed"
        XCTAssertFalse(other.isBuiltInSD)
        other = d; other.deviceIdentifier = "disk5"
        XCTAssertFalse(other.isBuiltInSD, "whole disk is not a volume")
    }

    func testExternalDiskList() {
        let list = """
        /dev/disk4 (external, physical):
           #:                       TYPE NAME                    SIZE       IDENTIFIER
           0:     FDisk_partition_scheme                        *64.0 GB    disk4
           1:               Windows_NTFS SDCARD                  64.0 GB    disk4s1

        /dev/disk6 (external, physical):
           0:      GUID_partition_scheme                        *1.0 TB     disk6
        /dev/disk7 (disk image):
        """
        XCTAssertEqual(F3Parse.externalDisks(list), ["disk4", "disk6"])
        XCTAssertEqual(F3Parse.externalDisks(""), [])
    }
}
