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
    swift run GlookoCLI [summary|glucose|boluses|basals|settings|pods] [--hours N]

    Defaults to a 24-hour summary. Settings shows the latest settings in 365 days.
    Pods lists pod changes in 21 days. Use --hours to override the lookback.
    Event times are UTC. Pump schedules use local time.
    Set GLOOKO_EMAIL and GLOOKO_PASSWORD in the environment or .env.
    """

    static func main() async {
        var arguments = CommandLine.arguments.dropFirst()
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

        guard let credentials = GlookoCredentials.fromEnvironment() ?? credentialsFromDotEnv() else {
            fail("Set GLOOKO_EMAIL and GLOOKO_PASSWORD in the environment or .env.")
        }
        let client = GlookoClient(credentials: credentials, httpClient: .shared)
        do {
            try await report(command, hours: hours, client: client)
        } catch let error as GlookoError {
            fail(error.localizedDescription)
        } catch {
            fail("Could not fetch Glooko data. Check the network connection and try again.")
        }
    }

    private static func report(_ command: Command, hours: Int, client: GlookoClient) async throws {
        let user = try await client.signIn()
        let now = Date()
        let start = now.addingTimeInterval(-Double(hours) * 3600)
        switch command {
        case .summary:
            let readings = try await client.glucoseReadings(from: start, to: now)
            let boluses = try await client.boluses(from: start, to: now)
            let basals = try await client.scheduledBasals(from: start, to: now)
            print("Last upload: \(user.lastSyncDate?.ISO8601Format() ?? "unknown")")
            print("Last \(hours)h: \(readings.count) readings, \(boluses.count) boluses, \(basals.count) basal segments")
            if let newest = readings.last {
                print("Newest reading: \(newest.date.ISO8601Format())  \(newest.glucoseMgDl) mg/dL")
            }
        case .glucose:
            for reading in try await client.glucoseReadings(from: start, to: now) {
                print("\(reading.date.ISO8601Format())  \(reading.glucoseMgDl) mg/dL")
            }
        case .boluses:
            for bolus in try await client.boluses(from: start, to: now) {
                var fields = [bolus.date.ISO8601Format(), "\(bolus.insulinDelivered) U"]
                if let carbs = bolus.carbsInput { fields.append("\(carbs) g carbs") }
                if let glucose = bolus.bloodGlucoseInput { fields.append("\(glucose) mg/dL") }
                if let iob = bolus.insulinOnBoard { fields.append("\(iob) U on board") }
                print(fields.joined(separator: "  "))
            }
        case .basals:
            for basal in try await client.scheduledBasals(from: start, to: now) {
                let duration = basal.duration.map { " for \($0 / 60) min" } ?? ""
                print("\(basal.date.ISO8601Format())  \(basal.rate) U/hr\(duration)")
            }
        case .pods:
            for change in try await client.podChanges(from: start, to: now) {
                print(change.date.ISO8601Format())
            }
        case .settings:
            guard let settings = try await client.therapySettings(from: start, to: now) else {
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
