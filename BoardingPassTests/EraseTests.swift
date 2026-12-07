import XCTest
@testable import BoardingPass

/// Erase is destructive, so the command it builds and the parsing it relies on are pinned down here.
/// Fixtures: `diskutil list -plist` captured right after erasing a throwaway disk image.
final class EraseTests: XCTestCase {
    private func fixtureData(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "txt"), "missing fixture \(name)")
        return try Data(contentsOf: url)
    }

    // MARK: - Command

    func testDiskutilArgumentsPerFormat() {
        XCTAssertEqual(EraseFormat.exfat.diskutilArguments(name: "SD 07", wholeDisk: "disk4"),
                       ["eraseDisk", "ExFAT", "SD 07", "MBR", "/dev/disk4"])
        XCTAssertEqual(EraseFormat.fat32.diskutilArguments(name: "cam card", wholeDisk: "disk5"),
                       ["eraseDisk", "MS-DOS FAT32", "CAM CARD", "MBR", "/dev/disk5"])
        XCTAssertEqual(EraseFormat.hfs.diskutilArguments(name: "Backup", wholeDisk: "disk6"),
                       ["eraseDisk", "JHFS+", "Backup", "GPT", "/dev/disk6"])
    }

    func testNameSanitizing() {
        XCTAssertEqual(EraseFormat.exfat.sanitizedName("  My Card  "), "My Card")
        XCTAssertEqual(EraseFormat.exfat.sanitizedName("a/b:c*d?\"e"), "abcde", "path and shell characters are dropped")
        XCTAssertEqual(EraseFormat.exfat.sanitizedName("ABCDEFGHIJKLMNOPQRS"), "ABCDEFGHIJKLMNO", "exFAT max 15")
        XCTAssertEqual(EraseFormat.fat32.sanitizedName("abcdefghijklmno"), "ABCDEFGHIJK", "FAT32 max 11, uppercase")
        XCTAssertEqual(EraseFormat.fat32.sanitizedName("ten chars X"), "TEN CHARS X")
        XCTAssertEqual(EraseFormat.exfat.sanitizedName("Café✓"), "Caf", "non-ASCII is dropped")
        XCTAssertEqual(EraseFormat.exfat.sanitizedName(""), "UNTITLED")
        XCTAssertEqual(EraseFormat.exfat.sanitizedName("///"), "UNTITLED")
        XCTAssertEqual(EraseFormat.fat32.sanitizedName("abcdefghij k"), "ABCDEFGHIJ", "no trailing space after truncation")
    }

    // MARK: - Finding the volume after erase

    func testPartitionsAfterExFATErase() throws {
        let parts = F3Parse.partitions(ofDisk: "disk9", listPlist: try fixtureData("diskutil-list-plist-exfat-mbr"))
        XCTAssertEqual(parts.count, 1)
        XCTAssertEqual(parts.first?.identifier, "disk9s1")
        XCTAssertEqual(parts.first?.volumeName, "F3TEST")
        XCTAssertEqual(parts.first?.mountPoint, "/Volumes/F3TEST")
        XCTAssertEqual(parts.first?.size, 67_060_224)
    }

    func testPartitionsAfterHFSErase() throws {
        let parts = F3Parse.partitions(ofDisk: "disk9", listPlist: try fixtureData("diskutil-list-plist-hfs-gpt"))
        let mounted = parts.filter { ($0.mountPoint ?? "").hasPrefix("/Volumes/") }
        XCTAssertEqual(mounted.count, 1)
        XCTAssertEqual(mounted.first?.volumeName, "F3 Test")
    }

    func testPartitionsIgnoresOtherDisksAndBadInput() throws {
        XCTAssertEqual(F3Parse.partitions(ofDisk: "disk2", listPlist: try fixtureData("diskutil-list-plist-exfat-mbr")), [])
        XCTAssertEqual(F3Parse.partitions(ofDisk: "disk9", listPlist: Data("not a plist".utf8)), [])
    }

    // MARK: - Which disks may be erased

    func testWholeDiskIdentifier() {
        XCTAssertTrue(F3Parse.isWholeDiskIdentifier("disk4"))
        XCTAssertFalse(F3Parse.isWholeDiskIdentifier("disk4s1"))
        XCTAssertFalse(F3Parse.isWholeDiskIdentifier("/dev/disk4"))
        XCTAssertFalse(F3Parse.isWholeDiskIdentifier(""))
        XCTAssertFalse(F3Parse.isWholeDiskIdentifier(nil))
    }

    func testBuiltInSDWholeDisk() {
        var d = DiskInfo()
        d.deviceIdentifier = "disk5"; d.location = "Internal"; d.protocolName = "Secure Digital"; d.removable = "Removable"
        XCTAssertTrue(d.isBuiltInSDWholeDisk)
        var other = d; other.deviceIdentifier = "disk5s1"
        XCTAssertFalse(other.isBuiltInSDWholeDisk, "a partition is not the whole disk")
        other = d; other.protocolName = "Apple Fabric"
        XCTAssertFalse(other.isBuiltInSDWholeDisk, "the internal SSD is never treated as the SD slot")
    }

    /// Live check on this Mac (read-only: eraseTarget only inspects, it never erases).
    func testStartupDiskIsNeverAnEraseTarget() throws {
        let root = try Shell.diskInfo("/")
        let g = VolumeGuard(device: root.deviceIdentifier ?? "", uuid: (root.volumeUUID ?? "").uppercased())
        XCTAssertThrowsError(try g.eraseTarget(for: root))
    }

    func testDiskInfoReadsMediaNameAndSize() {
        let d = DiskInfo.parse("""
           Device Identifier:         disk9
           Device / Media Name:       SD Card Reader
           Disk Size:                 67.1 MB (67108864 Bytes) (exactly 131072 512-Byte-Units)
        """)
        XCTAssertEqual(d.mediaName, "SD Card Reader")
        XCTAssertEqual(d.diskSize, 67_108_864)
    }
}
