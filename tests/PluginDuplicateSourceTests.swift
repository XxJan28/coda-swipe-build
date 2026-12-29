import Foundation
import Testing
@testable import CodaCore

@Suite("Plugin manifest duplicate source")
struct PluginDuplicateSourceTests {
    @Test func duplicateSourceIDIsRejectedNotCrash() {
        let manifest = PluginManifest(
            coda: PluginManifest.formatVersion, id: "demo", name: .init("Demo"),
            version: "1.0.0", main: "main.js",
            sources: [
                .init(id: "netease", name: .init("A"), requires: ["search@1"]),
                .init(id: "netease", name: .init("B"), requires: ["search@1"]),
            ])
        #expect(throws: PluginManifest.Problem.duplicateSource("netease")) {
            try manifest.validate(hostVersion: "1.0.0")
        }
    }
}
