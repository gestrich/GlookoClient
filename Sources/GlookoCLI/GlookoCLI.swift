import AsyncHTTPClient
import Foundation
import GlookoClient

@main
struct GlookoCLI {
    enum Command: String {
        case summary, glucose, boluses, basals, settings, pods

        var defaultHours: Int {
            switch self {
            case .settings: 365 * 24
            case .pods: 21 * 24
            default: 24
            }
        }
    }

    static let usage = """
    swift run GlookoCLI [summary|glucose|boluses|basals|settings|pods] [--hours N] [--json|--raw]

    Use --raw with boluses, basals or settings for original Glooko fields and units.
    JSON summary includes account identifiers and individual records.
    Defaults to a 24-hour summary. Settings shows the latest settings in 365 days.
    Pods lists pod changes in 21 days. Use --hours to override the lookback.
    Event times are UTC. Pump schedules use local time.
    Set GLOOKO_EMAIL and GLOOKO_PASSWORD in the environment or .env.
    """

    static func main() async {
        var arguments = Array(CommandLine.arguments.dropFirst())
        let outputIndex = arguments.firstIndex { $0 == "--json" || $0 == "--raw" }
        let output = outputIndex.map { arguments.remove(at: $0) }
        if arguments.contains("--help") || arguments.contains("-h") {
            print(usage)
            return
        }

        var command = Command.summary
        if let name = arguments.first, name != "--hours" {
            guard let selected = Command(rawValue: name) else { fail(usage, status: 2) }
            command = selected
            arguments.removeFirst()
        }

        var hours = command.defaultHours
        if !arguments.isEmpty {
            guard arguments.count == 2, arguments.first == "--hours",
                  let value = arguments.last.flatMap(Int.init), value > 0 else {
                fail("Expected --hours followed by a positive integer.\n\(usage)", status: 2)
            }
            hours = value
        }

        let raw: GlookoClient.PumpRecordType?
        if output == "--raw" {
            switch command {
            case .boluses: raw = .boluses
            case .basals: raw = .basals
            case .settings: raw = .settings
            default: fail(usage, status: 2)
            }
        } else {
            raw = nil
        }

        guard let credentials = GlookoCredentials.fromEnvironment() ?? credentialsFromDotEnv() else {
            fail("Set GLOOKO_EMAIL and GLOOKO_PASSWORD in the environment or .env.")
        }
        let client = GlookoClient(credentials: credentials, httpClient: .shared)
        do {
            try await report(command, hours: hours, json: output == "--json", raw: raw, client: client)
        } catch let error as GlookoError {
            fail(error.localizedDescription)
        } catch {
            fail("Could not fetch Glooko data. Check the network connection and try again.")
        }
    }

    private struct Summary: Encodable {
        let user: GlookoUser
        let cgmBrand: String?
        let readings: [GlookoGlucoseReading]
        let boluses: [GlookoBolus]
        let basals: [GlookoScheduledBasal]
    }

    private static func printJSON(_ value: some Encodable) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    private static func report(_ command: Command, hours: Int, json: Bool, raw: GlookoClient.PumpRecordType?, client: GlookoClient) async throws {
        let user = try await client.signIn()
        let now = Date()
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        if let raw {
            let data = try await client.pumpRecordsJSON(raw, from: start, to: now)
            print(String(decoding: data, as: UTF8.self))
            return
        }
        switch command {
        case .summary:
            let series = try await client.glucoseSeries(from: start, to: now)
            let readings = series.readings
            let boluses = try await client.boluses(from: start, to: now)
            let basals = try await client.scheduledBasals(from: start, to: now)
            if json {
                return try printJSON(Summary(user: user, cgmBrand: series.cgmBrand, readings: readings,
                                             boluses: boluses, basals: basals))
            }
            if let brand = series.cgmBrand { print("CGM source: \(brand)") }
            print("Last upload: \(user.lastSyncDate?.ISO8601Format() ?? "unknown")")
            print("Last \(hours)h: \(readings.count) readings, \(boluses.count) boluses, \(basals.count) basal segments")
            if let newest = readings.last {
                print("Newest reading: \(newest.date.ISO8601Format())  \(newest.glucoseMgDl) mg/dL")
            }
        case .glucose:
            let series = try await client.glucoseSeries(from: start, to: now)
            if json { return try printJSON(series) }
            for reading in series.readings {
                print("\(reading.date.ISO8601Format())  \(reading.glucoseMgDl) mg/dL")
            }
        case .boluses:
            let records = try await client.boluses(from: start, to: now)
            if json { return try printJSON(records) }
            for bolus in records {
                var fields = [bolus.date.ISO8601Format(), "\(bolus.insulinDelivered) U"]
                if let carbs = bolus.carbsInput { fields.append("\(carbs) g carbs") }
                if let glucose = bolus.bloodGlucoseInput { fields.append("\(glucose) mg/dL") }
                if let iob = bolus.insulinOnBoard { fields.append("\(iob) U on board") }
                print(fields.joined(separator: "  "))
            }
        case .basals:
            let records = try await client.scheduledBasals(from: start, to: now)
            if json { return try printJSON(records) }
            for basal in records {
                let duration = basal.duration.map { " for \($0 / 60) min" } ?? ""
                print("\(basal.date.ISO8601Format())  \(basal.rate) U/hr\(duration)")
            }
        case .pods:
            let records = try await client.podChanges(from: start, to: now)
            if json { return try printJSON(records) }
            for change in records {
                print(change.date.ISO8601Format())
            }
        case .settings:
            let settings = try await client.therapySettings(from: start, to: now)
            if json { return try printJSON(settings) }
            guard let settings else {
                print("No settings in the last \(hours)h.")
                return
            }
            print("Settings as of \(settings.date.ISO8601Format())")
            if let duration = settings.insulinDuration { print("Insulin duration: \(duration / 3600) h") }
            if let maxBolus = settings.maxBolus { print("Max bolus: \(maxBolus) U") }
            if let maxRate = settings.maxBasalRate { print("Max basal: \(maxRate) U/hr") }
            printSchedule("Basal (U/hr)", settings.basalRates)
            printSchedule("Sensitivity (mg/dL per U)", settings.insulinSensitivity)
            printSchedule("Carb ratio (g/U)", settings.carbRatios)
            printSchedule("Target (mg/dL)", settings.targetGlucose)
        }
    }

    private static func printSchedule(_ label: String, _ segments: [GlookoSettingSegment]) {
        let values = segments.map { "\($0.startDescription)=\($0.value)" }
        print("\(label): " + values.joined(separator: "  "))
    }

    private static func fail(_ message: String, status: Int32 = 1) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(status)
    }

    private static func credentialsFromDotEnv() -> GlookoCredentials? {
        guard let contents = try? String(contentsOfFile: ".env", encoding: .utf8) else { return nil }
        var values: [String: String] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("#"), let separator = trimmed.firstIndex(of: "=") else { continue }
            values[String(trimmed[..<separator])] = String(trimmed[trimmed.index(after: separator)...])
        }

        guard let email = values["GLOOKO_EMAIL"], !email.isEmpty,
              let password = values["GLOOKO_PASSWORD"], !password.isEmpty else { return nil }
        return GlookoCredentials(email: email, password: password)
    }
}
