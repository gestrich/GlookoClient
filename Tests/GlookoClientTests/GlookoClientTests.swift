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

@Test func pumpWindowUsesEventTimesAfterOffsetCorrection() async throws {
    let client = GlookoClient(credentials: .init(email: "", password: ""), httpClient: .shared)
    let start = try Date("2025-01-02T12:00:00Z", strategy: .iso8601)
    let end = start.addingTimeInterval(86400)
    let upload = "2025-01-03T12:00:00Z"
    let timestamps = [
        "2025-01-02T07:59:59Z",
        "2025-01-02T08:00:00Z",
        "2025-01-03T08:00:00Z",
        "2025-01-03T08:00:01Z"
    ]
    let boluses = GlookoBolusResponse(normalBoluses: timestamps.map {
        .init(guid: $0, pumpTimestamp: $0, syncTimestamp: upload, insulinDelivered: 1,
              insulinProgrammed: nil, carbsInput: nil, insulinOnBoard: nil,
              bloodGlucoseInput: nil, pumpName: nil, softDeleted: false)
    })
    let basals = GlookoScheduledBasalResponse(scheduledBasals: timestamps.map {
        .init(guid: $0, pumpTimestamp: $0, syncTimestamp: upload, rate: 1, duration: 60, softDeleted: false)
    })
    let doses = try await client.boluses(boluses, utcOffset: -14400, from: start, to: end)
    let segments = try await client.scheduledBasals(basals, utcOffset: -14400, from: start, to: end)
    #expect(doses.map(\.date) == [start, end])
    #expect(segments.map(\.date) == [start, end])
}

@Test func graphPreservesSourceAndBands() throws {
    let data = Data("""
    {"series":{"cgmDeviceDataBrand":"Example","cgmHigh":[{"timestamp":"high","y":200}],
    "cgmNormal":[{"timestamp":"normal","y":110}],"cgmLow":[{"timestamp":"low","y":65}]}}
    """.utf8)
    let series = try JSONDecoder().decode(GlookoGraphResponse.self, from: data).series
    #expect(series.cgmDeviceDataBrand == "Example")
    #expect(series.allPoints.map { $0.band } == ["cgmHigh", "cgmNormal", "cgmLow"])
    #expect(series.allPoints.map { $0.point.y } == [200, 110, 65])
}

@Test func rawPumpExportPreservesExtraFieldsAndFiltersByEventTime() async throws {
    let client = GlookoClient(credentials: .init(email: "", password: ""), httpClient: .shared)
    let start = try Date("2025-01-02T12:00:00Z", strategy: .iso8601)
    let data = Data("""
    {"normalBoluses":[
      {"pumpTimestamp":"2025-01-02T07:59:59Z","syncTimestamp":"2025-01-02T12:30:00Z"},
      {"pumpTimestamp":"2025-01-02T08:00:00Z","extra":{"value":3}},
      {"pumpTimestamp":"2025-01-02T08:30:00Z","softDeleted":true}
    ]}
    """.utf8)
    let output = try await client.pumpRecordsJSON(.boluses, data: data, utcOffset: -14400,
                                                  from: start, to: start.addingTimeInterval(3600))
    let records = try #require(JSONSerialization.jsonObject(with: output) as? [[String: Any]])
    #expect(records.count == 1)
    #expect(records.first?["extra"] as? [String: Int] == ["value": 3])
}
