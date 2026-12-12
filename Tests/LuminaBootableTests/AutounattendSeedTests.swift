// Tests/LuminaBootableTests/AutounattendSeedTests.swift
//
// AutounattendSeed wraps `hdiutil makehybrid`, which refuses to
// overwrite an existing output file ("autounattend.iso already exists
// / Bad file descriptor"). This silently broke the GUI first-boot
// path: a bundle with a pre-existing autounattend.iso (e.g. left by
// an earlier CLI run) would re-fire AutounattendSeed.generate() on
// next boot, hdiutil would refuse, the orchestrator would emit
// `.autounattendFailed`, and the extra disk would never be attached
// — Win11 Setup then hit the compat check on a black framebuffer.

import Foundation
import Testing
@testable import LuminaBootable

@Suite struct AutounattendSeedTests {
    /// Make a temp bundle root and clean up after each test.
    private func makeBundleRoot() throws -> URL {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("lumina-autounattend-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    @Test func generate_writesISOAtExpectedPath() throws {
        let root = try makeBundleRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let seed = AutounattendSeed(bundleRootURL: root)
        let iso = try seed.generate()

        #expect(iso.lastPathComponent == "autounattend.iso")
        #expect(FileManager.default.fileExists(atPath: iso.path))
        let attrs = try FileManager.default.attributesOfItem(atPath: iso.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        // hdiutil makehybrid produces ~1MB ISOs for a single small file.
        // Just sanity-check it's not empty and not absurdly huge.
        #expect(size > 8 * 1024)
        #expect(size < 4 * 1024 * 1024)
    }

    @Test func generate_overwritesExistingISO() throws {
        // hdiutil makehybrid refuses to overwrite by default — calling
        // generate() twice on the same bundle must succeed (the second
        // call replaces the first ISO with a fresh one).
        let root = try makeBundleRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let seed = AutounattendSeed(bundleRootURL: root)
        let first = try seed.generate()
        let firstSize = (try FileManager.default.attributesOfItem(atPath: first.path)[.size] as? NSNumber)?.uint64Value
        // Second call MUST NOT throw; it must replace the prior file.
        let second = try seed.generate()
        #expect(second == first, "path is deterministic so the URL should be identical")
        let secondSize = (try FileManager.default.attributesOfItem(atPath: second.path)[.size] as? NSNumber)?.uint64Value
        // Either size is fine — we mostly care that it's still a valid file.
        #expect(secondSize != nil)
        #expect(firstSize != nil)
    }
}

@Suite struct AutounattendAccountTests {
    @Test func usesTheSharedAccountAndStaysSignedIn() {
        let xml = AutounattendSeed.defaultXML(username: "ada", password: "s3cr<t", hostname: "vm")
        #expect(xml.contains("<Name>ada</Name>"))
        #expect(xml.contains("<Value>s3cr&lt;t</Value>"))
        #expect(!xml.contains("<Value>ada</Value>"))
        #expect(xml.contains("<LogonCount>9999999</LogonCount>"))
    }
}

@Suite struct AutounattendLanguageTests {
    @Test func readsTheLanguageFromTheVolumeLabel() throws {
        let iso = FileManager.default.temporaryDirectory.appendingPathComponent("win-\(UUID().uuidString).iso")
        var bytes = Data(count: 16 * 2048 + 72)
        bytes.replaceSubrange((16 * 2048 + 40)..<(16 * 2048 + 63), with: Data("CCCOMA_A64FRE_EN-GB_DV9".utf8))
        try bytes.write(to: iso)
        #expect(AutounattendSeed.language(ofISO: iso) == "en-GB")
        let xml = AutounattendSeed.defaultXML(username: "lumina", hostname: "vm", language: "en-GB")
        #expect(xml.contains("<UILanguage>en-GB</UILanguage>"))
        #expect(xml.contains("<InputLocale>0409:00000409</InputLocale>"))
    }
}

@Suite struct AutounattendDiskConfigTests {
    private let xml = AutounattendSeed.defaultXML(username: "lumina", hostname: "vm")

    private func orders(in block: String) -> [Int] {
        guard let start = xml.range(of: "<\(block)>"), let end = xml.range(of: "</\(block)>") else { return [] }
        let body = xml[start.upperBound..<end.lowerBound]
        return body.components(separatedBy: "<Order>").dropFirst().compactMap { Int($0.prefix { $0.isNumber }) }
    }

    @Test func modifyPartitionOrdersAreASequence() {
        let modify = orders(in: "ModifyPartitions")
        #expect(modify == Array(1...modify.count))
    }

    @Test func firstLogonStagesTheVirtioDisplayDriver() {
        #expect(xml.contains("NetKVM viorng vioserial Balloon viogpudo"))
    }

    @Test func firstLogonMovesTheDesktopToTheVirtioScreenOnly() {
        #expect(xml.contains("DisplaySwitch.exe /external"))
    }

    @Test func firstLogonKeepsTheDisplayOn() {
        #expect(xml.contains("powercfg /change monitor-timeout-ac 0"))
        #expect(xml.contains("powercfg /change standby-timeout-ac 0"))
        #expect(orders(in: "FirstLogonCommands") == [1, 2, 3])
        #expect(throws: Never.self) { _ = try XMLDocument(xmlString: xml) }
    }

    @Test func installTargetIsExplicitOnly() {
        #expect(xml.contains("<PartitionID>3</PartitionID>"))
        #expect(!xml.contains("InstallToAvailablePartition"))
    }
}
