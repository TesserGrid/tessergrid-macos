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
        #expect(SemanticVersion(string: "abc") == nil)
        #expect(SemanticVersion(string: "1.2.3.4") == nil)
        #expect(SemanticVersion(string: "-1.0.0") == nil)
    }
}
