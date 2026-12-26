import Testing
@testable import GridCore

@Suite("SemanticVersion")
struct SemanticVersionTests {
    @Test("Parses standard tags, v-prefixed versions, and prerelease suffixes")
    func parsingAndOrdering() {
        let v010 = SemanticVersion(string: "0.1.0")
        let v011 = SemanticVersion(string: "v0.1.1")
        let v020 = SemanticVersion(string: "v0.2")
        let v100 = SemanticVersion(string: "v1.0.0-rc.1")

        #expect(v010 == SemanticVersion(major: 0, minor: 1, patch: 0))
        #expect(v011 == SemanticVersion(major: 0, minor: 1, patch: 1))
        #expect(v020 == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(v100 == SemanticVersion(major: 1, minor: 0, patch: 0))

        #expect(v010! < v011!)
        #expect(v011! < v020!)
        #expect(v020! < v100!)
        #expect(!(v010! < SemanticVersion(string: "v0.1.0")!))
    }

    @Test("Rejects malformed version strings")
    func rejectsMalformed() {
        #expect(SemanticVersion(string: "") == nil)
        #expect(SemanticVersion(string: "   ") == nil)
        #expect(SemanticVersion(string: "v") == nil)
        #expect(SemanticVersion(string: "abc") == nil)
        #expect(SemanticVersion(string: "1.2.3.4") == nil)
        #expect(SemanticVersion(string: "-1.0.0") == nil)
        #expect(SemanticVersion(string: "1.-2.0") == nil)
        #expect(SemanticVersion(string: "1..2") == nil)
        #expect(SemanticVersion(string: ".1.2") == nil)
        #expect(SemanticVersion(string: "1.2.") == nil)
        #expect(SemanticVersion(string: "vv1.0.0") == nil)
        #expect(SemanticVersion(string: "1.2.a") == nil)
    }

    @Test("Handles whitespace, uppercase V, single component, build metadata, negative clamping, and description")
    func edgeParsingAndMetadata() {
        let clamped = SemanticVersion(major: -2, minor: -1, patch: -5)
        #expect(clamped == SemanticVersion(major: 0, minor: 0, patch: 0))
        #expect(clamped.description == "0.0.0")

        let upper = SemanticVersion(string: "  V3.4.5+build.42 \n")
        #expect(upper == SemanticVersion(major: 3, minor: 4, patch: 5))
        #expect(upper?.description == "3.4.5")

        let single = SemanticVersion(string: "7")
        #expect(single == SemanticVersion(major: 7, minor: 0, patch: 0))

        let combined = SemanticVersion(string: "v2.1.3-beta.1+sha.abcdef")
        #expect(combined == SemanticVersion(major: 2, minor: 1, patch: 3))

        // Hashable + ordering precedence (major > minor > patch)
        let versions: [SemanticVersion] = [
            SemanticVersion(major: 2, minor: 0, patch: 0),
            SemanticVersion(major: 1, minor: 10, patch: 0),
            SemanticVersion(major: 1, minor: 2, patch: 9),
            SemanticVersion(major: 1, minor: 2, patch: 10)
        ]
        let sorted = versions.sorted()
        #expect(sorted.map(\.description) == ["1.2.9", "1.2.10", "1.10.0", "2.0.0"])
        #expect(Set(versions).count == 4)
    }
}
