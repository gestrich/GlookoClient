import Foundation
import Testing
@testable import GlookoClient

@Test func parsesSignedOffsets() throws {
    #expect(try GlookoClient.utcOffset(from: "-04:00") == -14400)
    #expect(try GlookoClient.utcOffset(from: "+05:45") == 20700)
    #expect(try GlookoClient.utcOffset(from: "-00:30") == -1800)
}

@Test(arguments: ["04:00", "+24:00", "-02:60", "+01::30", ""])
func rejectsInvalidOffsets(_ offset: String) {
    #expect(throws: GlookoError.self) {
        try GlookoClient.utcOffset(from: offset)
    }
}

@Test func convertsDisplayUnits() {
    #expect(GlookoGlucoseUnits.mmoll.milligramsPerDeciliter(from: 5.5) == 99)
    #expect(GlookoGlucoseUnits.mgdl.milligramsPerDeciliter(from: 101.6) == 102)
}

@Test func requiresSignInBeforeQuerying() async {
    let client = GlookoClient(credentials: .init(email: "", password: ""), httpClient: .shared)
    let now = Date()
    do {
        _ = try await client.boluses(from: now.addingTimeInterval(-3600), to: now)
        Issue.record("Expected a sign-in error")
    } catch GlookoError.notSignedIn {
    } catch {
        Issue.record(error)
    }
}
