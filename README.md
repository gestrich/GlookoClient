# GlookoClient

An unofficial Swift client and command-line tool for reading glucose, boluses, scheduled basals, pump settings and pod changes from Glooko. Requires Swift 6.2 or later.

## Command line

Set `GLOOKO_EMAIL` and `GLOOKO_PASSWORD` in the environment or in a local `.env` file with one unquoted `KEY=value` per line. Keep credentials and command output private. The CLI uses the US server.

```sh
swift run GlookoCLI
swift run GlookoCLI --hours 24 --json
swift run GlookoCLI glucose --hours 48
swift run GlookoCLI boluses
swift run GlookoCLI basals
swift run GlookoCLI settings
swift run GlookoCLI pods
```

Add `--json` to any command for structured output. The JSON summary includes account names and patient code, units, UTC offset in seconds, last upload, CGM brand, readings with their Glooko bands, boluses and basal segments. It excludes credentials and session cookies. Keep this output private.

Use `swift run GlookoCLI boluses --hours 48 --raw` to include provider fields such as recommendation details. The `basals` and `settings` commands also support `--raw`. This prints all matching records as a JSON array in Glooko’s original units and timestamp format. Event timestamps can represent local time despite a trailing Z. The client applies the time window before export.

The default summary covers 24 hours. The window includes both endpoints and uses the event time even when an older record was uploaded recently. Basal segments count by start time. Settings searches 365 days and pods searches 21 days. Use `--hours N` to change the range. If the server returns a full page of pump records, try a shorter range.

## Swift Package Manager

Add `.package(url: "https://github.com/gestrich/GlookoClient.git", from: "0.3.0")` to the package dependencies and `.product(name: "GlookoClient", package: "GlookoClient")` to the target dependencies.

```swift
import Foundation
import GlookoClient

func recentReadings() async throws -> [GlookoGlucoseReading] {
    guard let credentials = GlookoCredentials.fromEnvironment() else { return [] }
    let client = GlookoClient(credentials: credentials, httpClient: .shared)
    _ = try await client.signIn()
    let now = Date()
    return try await client.glucoseReadings(from: now.addingTimeInterval(-86400), to: now)
}
```

Pass `server: .eu` or `server: .ca` for a European or Canadian account. Two-factor sign-in is unsupported.

Uploads can lag by hours. Check the signed-in user's `lastSyncDate`. Event dates use the account's UTC offset at sign-in, which can shift historical times across daylight saving changes. The CLI prints event times in UTC and pump schedules in local time.

Run `swift test` without account credentials.
