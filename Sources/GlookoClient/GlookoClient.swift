import AsyncHTTPClient
import Foundation
import NIOCore
import NIOHTTP1

/// Glooko labels local event times with Z. The client uses the account offset
/// at sign-in for both query bounds and returned dates. Uploads can lag by hours.
public actor GlookoClient {

    private let pumpLimit = 1000
    private let credentials: GlookoCredentials
    private let server: GlookoServer
    private let httpClient: HTTPClient
    private let timeout: TimeAmount

    private var sessionCookie: String?
    private var user: GlookoUser?

    private let fractionalDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private let wholeSecondDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    public init(credentials: GlookoCredentials,
                server: GlookoServer = .us,
                httpClient: HTTPClient,
                timeout: TimeAmount = .seconds(30)) {
        self.credentials = credentials
        self.server = server
        self.httpClient = httpClient
        self.timeout = timeout
    }

    public func signIn() async throws -> GlookoUser {
        let path = "/api/v2/users/sign_in"
        let body = GlookoSignInRequest(credentials: credentials,
                                       deviceID: String(UUID().uuidString.prefix(16)),
                                       serialNumber: String(UUID().uuidString.prefix(24)))

        var request = HTTPClientRequest(url: "https://\(server.apiHost)\(path)")
        request.method = .POST
        addDefaultHeaders(to: &request)
        request.headers.add(name: "Content-Type", value: "application/json")
        request.body = .bytes(ByteBuffer(bytes: try JSONEncoder().encode(body)))

        let response = try await httpClient.execute(request, timeout: timeout)
        let data = try await collect(response, path: path)

        guard let cookie = response.headers["set-cookie"].first?
            .split(separator: ";").first.map(String.init) else {
            throw GlookoError.missingSessionCookie
        }

        let payload: GlookoSignInResponse = try decode(data, path: path)
        if payload.userLogin.twoFa == true {
            throw GlookoError.twoFactorRequired
        }

        let user = GlookoUser(
            patientCode: payload.userLogin.glookoCode,
            glucoseUnits: GlookoGlucoseUnits(rawGlookoValue: payload.userLogin.preference.meterUnits ?? "mgdl"),
            utcOffset: try Self.utcOffset(from: payload.userLogin.utcOffset),
            lastSyncDate: payload.userLogin.lastSyncTimestamps?.lastSyncTimestamp.flatMap(trueInstant(from:)),
            firstName: payload.userLogin.firstName,
            lastName: payload.userLogin.lastName
        )

        self.sessionCookie = cookie
        self.user = user
        return user
    }

    /// Glucose readings from the v3 graph series. The v2 `/cgm/readings` endpoint authenticates
    /// but answers empty for Omnipod 5 accounts, so the graph is the working source.
    public func glucoseReadings(from startDate: Date, to endDate: Date) async throws -> [GlookoGlucoseReading] {
        try await glucoseSeries(from: startDate, to: endDate).readings
    }

    public func glucoseSeries(from startDate: Date, to endDate: Date) async throws -> GlookoGlucoseSeries {
        let user = try requireUser()
        var items = dateRangeQuery(patientCode: user.patientCode, from: startDate, to: endDate, utcOffset: user.utcOffset)
        items += [
            URLQueryItem(name: "locale", value: "en"),
            URLQueryItem(name: "insulinTooltips", value: "false"),
            URLQueryItem(name: "filterBgReadings", value: "false"),
            URLQueryItem(name: "splitByDay", value: "false"),
        ]
        items += ["cgmHigh", "cgmNormal", "cgmLow"].map { URLQueryItem(name: "series[]", value: $0) }

        let response: GlookoGraphResponse = try await get(path: "/api/v3/graph/data", queryItems: items)
        let readings: [GlookoGlucoseReading] = response.series.allPoints
            .filter { $0.point.calculated != true }
            .compactMap { band, point in
                guard let date = localStampedInstant(from: point.timestamp, utcOffset: user.utcOffset),
                      date >= startDate, date <= endDate else {
                    return nil
                }
                let mgdl = user.glucoseUnits.milligramsPerDeciliter(from: point.y)
                guard mgdl > 0 else { return nil }
                return GlookoGlucoseReading(date: date, glucoseMgDl: mgdl, band: band)
            }
            .sorted { $0.date < $1.date }
        return GlookoGlucoseSeries(cgmBrand: response.series.cgmDeviceDataBrand, readings: readings)
    }

    /// `bloodGlucoseInput` arrives as mg/dL times 100, the same encoding the settings endpoint uses
    /// for its glucose values, and is divided down here so the model carries real mg/dL.
    public func boluses(from startDate: Date, to endDate: Date) async throws -> [GlookoBolus] {
        let user = try requireUser()
        let response: GlookoBolusResponse = try await get(
            path: PumpRecordType.boluses.path,
            queryItems: pumpQuery(patientCode: user.patientCode, from: startDate, to: endDate, utcOffset: user.utcOffset))

        return try boluses(response, utcOffset: user.utcOffset, from: startDate, to: endDate)
    }

    func boluses(_ response: GlookoBolusResponse, utcOffset: TimeInterval,
                 from startDate: Date, to endDate: Date) throws -> [GlookoBolus] {
        guard response.normalBoluses.count < pumpLimit else { throw GlookoError.windowTooLarge }
        return response.normalBoluses
            .filter { $0.softDeleted != true }
            .compactMap { bolus in
                guard let date = localStampedInstant(from: bolus.pumpTimestamp, utcOffset: utcOffset),
                      date >= startDate, date <= endDate else {
                    return nil
                }
                return GlookoBolus(guid: bolus.guid,
                                   date: date,
                                   insulinDelivered: bolus.insulinDelivered,
                                   insulinProgrammed: bolus.insulinProgrammed,
                                   carbsInput: bolus.carbsInput,
                                   insulinOnBoard: bolus.insulinOnBoard,
                                   bloodGlucoseInput: bolus.bloodGlucoseInput.map { $0 / 100 },
                                   pumpName: bolus.pumpName,
                                   syncDate: bolus.syncTimestamp.flatMap(trueInstant(from:)))
            }
            .sorted { $0.date < $1.date }
    }

    public func scheduledBasals(from startDate: Date, to endDate: Date) async throws -> [GlookoScheduledBasal] {
        let user = try requireUser()
        let response: GlookoScheduledBasalResponse = try await get(
            path: PumpRecordType.basals.path,
            queryItems: pumpQuery(patientCode: user.patientCode, from: startDate, to: endDate, utcOffset: user.utcOffset))

        return try scheduledBasals(response, utcOffset: user.utcOffset, from: startDate, to: endDate)
    }

    func scheduledBasals(_ response: GlookoScheduledBasalResponse, utcOffset: TimeInterval,
                         from startDate: Date, to endDate: Date) throws -> [GlookoScheduledBasal] {
        guard response.scheduledBasals.count < pumpLimit else { throw GlookoError.windowTooLarge }
        return response.scheduledBasals
            .filter { $0.softDeleted != true }
            .compactMap { basal in
                guard let date = localStampedInstant(from: basal.pumpTimestamp, utcOffset: utcOffset),
                      date >= startDate, date <= endDate else {
                    return nil
                }
                return GlookoScheduledBasal(guid: basal.guid,
                                            date: date,
                                            rate: basal.rate,
                                            duration: basal.duration,
                                            syncDate: basal.syncTimestamp.flatMap(trueInstant(from:)))
            }
            .sorted { $0.date < $1.date }
    }


    /// Pod changes, from the v3 graph's `reservoirChange` series. `setSiteChange` reports the same
    /// events but returns each one twice, so this uses the reservoir series.
    public func podChanges(from startDate: Date, to endDate: Date) async throws -> [GlookoPodChange] {
        let user = try requireUser()
        var items = dateRangeQuery(patientCode: user.patientCode, from: startDate, to: endDate, utcOffset: user.utcOffset)
        items += [URLQueryItem(name: "locale", value: "en"),
                  URLQueryItem(name: "splitByDay", value: "false"),
                  URLQueryItem(name: "series[]", value: "reservoirChange")]

        let response: GlookoPodChangeResponse = try await get(path: "/api/v3/graph/data", queryItems: items)
        return (response.series.reservoirChange ?? [])
            .compactMap { localStampedInstant(from: $0.timestamp, utcOffset: user.utcOffset) }
            .filter { $0 >= startDate && $0 <= endDate }
            .sorted()
            .map { GlookoPodChange(date: $0) }
    }

    /// The most recent pump settings record in the range, or nil when the pump has reported none.
    /// Settings change rarely, so callers should ask over a wide range.
    public func therapySettings(from startDate: Date, to endDate: Date) async throws -> GlookoTherapySettings? {
        let user = try requireUser()
        let response: GlookoSettingsResponse = try await get(
            path: PumpRecordType.settings.path,
            queryItems: pumpQuery(patientCode: user.patientCode, from: startDate, to: endDate, utcOffset: user.utcOffset))

        guard response.settings.count < pumpLimit else { throw GlookoError.windowTooLarge }
        let dated = response.settings.compactMap { setting in
            setting.pumpTimestamp.flatMap(trueInstant(from:)).map { ($0, setting) }
        }
        guard let (date, setting) = dated
            .filter({ $0.0 >= startDate && $0.0 <= endDate })
            .max(by: { $0.0 < $1.0 }) else { return nil }

        let basal = setting.basalSettings?.first { $0.isCurrent == true } ?? setting.basalSettings?.last
        let bolus = setting.bolusSettings?.first { $0.current == true } ?? setting.bolusSettings?.last

        // Glucose values arrive as mg/dL times 100.
        let hundredths = { (value: Double) in value / 100 }

        // Glooko stamps settings with the UTC upload time.
        return GlookoTherapySettings(
            date: date,
            activeCGM: setting.activeCGM,
            insulinDuration: setting.activeInsulinTime,
            maxBolus: setting.maxBolus,
            maxBasalRate: setting.maxBasalRate,
            basalRates: (basal?.segments ?? []).map {
                GlookoSettingSegment(start: $0.start, end: $0.end, value: $0.rate)
            },
            insulinSensitivity: (bolus?.isfSegments ?? []).map {
                GlookoSettingSegment(start: $0.start, end: $0.end, value: hundredths($0.value))
            },
            carbRatios: (bolus?.carbRatioSegments ?? []).map {
                GlookoSettingSegment(start: $0.start, end: $0.end, value: $0.value)
            },
            targetGlucose: (bolus?.targetSegments ?? []).compactMap { segment in
                segment.value.map { GlookoSettingSegment(start: segment.start, end: segment.end, value: hundredths($0)) }
            }
        )
    }


    public enum PumpRecordType: String, Sendable {
        case boluses = "normalBoluses"
        case basals = "scheduledBasals"
        case settings

        var path: String {
            switch self {
            case .boluses: "/api/v2/pumps/normal_boluses"
            case .basals: "/api/v2/pumps/scheduled_basals"
            case .settings: "/api/v2/pumps/settings"
            }
        }
    }

    /// Preserves provider field names, units and timestamp strings, including fields outside the typed models.
    public func pumpRecordsJSON(_ type: PumpRecordType, from startDate: Date, to endDate: Date) async throws -> Data {
        let user = try requireUser()
        let items = pumpQuery(patientCode: user.patientCode, from: startDate, to: endDate, utcOffset: user.utcOffset)
        let data = try await getData(path: type.path, queryItems: items)
        return try pumpRecordsJSON(type, data: data, utcOffset: user.utcOffset, from: startDate, to: endDate)
    }

    func pumpRecordsJSON(_ type: PumpRecordType, data: Data, utcOffset: TimeInterval,
                         from startDate: Date, to endDate: Date) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let records = object[type.rawValue] as? [[String: Any]] else {
            throw GlookoError.decodingFailed(path: type.path)
        }
        guard records.count < pumpLimit else { throw GlookoError.windowTooLarge }
        let timestampKey = type == .settings ? "pump_timestamp" : "pumpTimestamp"
        let filtered = records.filter { record in
            guard record["softDeleted"] as? Bool != true,
                  let timestamp = record[timestampKey] as? String,
                  let date = localStampedInstant(from: timestamp, utcOffset: type == .settings ? 0 : utcOffset)
            else { return false }
            return date >= startDate && date <= endDate
        }
        return try JSONSerialization.data(withJSONObject: filtered, options: [.prettyPrinted, .sortedKeys])
    }

    //MARK: Requests

    private func get<Output: Decodable>(path: String, queryItems: [URLQueryItem]) async throws -> Output {
        let data = try await getData(path: path, queryItems: queryItems)
        return try decode(data, path: path)
    }

    private func getData(path: String, queryItems: [URLQueryItem]) async throws -> Data {
        guard let cookie = sessionCookie else {
            throw GlookoError.notSignedIn
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = server.apiHost
        components.path = path
        components.queryItems = queryItems

        var request = HTTPClientRequest(url: components.url!.absoluteString)
        request.method = .GET
        addDefaultHeaders(to: &request)
        request.headers.add(name: "Cookie", value: cookie)

        let response = try await httpClient.execute(request, timeout: timeout)
        return try await collect(response, path: path)
    }

    private func addDefaultHeaders(to request: inout HTTPClientRequest) {
        request.headers.add(name: "Accept", value: "application/json, text/plain, */*")
        request.headers.add(name: "Origin", value: server.webOrigin)
        request.headers.add(name: "Referer", value: server.webOrigin + "/")
        request.headers.add(name: "User-Agent",
                            value: "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/16.5 Safari/605.1.15")
    }

    private func collect(_ response: HTTPClientResponse, path: String) async throws -> Data {
        let buffer = try await response.body.collect(upTo: 20 * 1024 * 1024)
        let data = Data(buffer.readableBytesView)
        guard (200..<300).contains(response.status.code) else {
            throw GlookoError.requestFailed(path: path,
                                            statusCode: Int(response.status.code))
        }
        return data
    }

    private func decode<Output: Decodable>(_ data: Data, path: String) throws -> Output {
        do {
            return try JSONDecoder().decode(Output.self, from: data)
        } catch {
            throw GlookoError.decodingFailed(path: path)
        }
    }

    private func requireUser() throws -> GlookoUser {
        guard let user else {
            throw GlookoError.notSignedIn
        }
        return user
    }

    /// `startDate` and `endDate` are matched against the same local-wall-clock-stamped field the
    /// readings carry, not against real UTC, so the bounds have to be pushed into that space too.
    /// Sending true UTC silently returns a window shifted by the account's offset — for a US
    /// account that quietly drops the oldest four hours of whatever range was asked for.
    private func dateRangeQuery(patientCode: String, from startDate: Date, to endDate: Date, utcOffset: TimeInterval) -> [URLQueryItem] {
        [
            URLQueryItem(name: "patient", value: patientCode),
            URLQueryItem(name: "startDate", value: fractionalDateFormatter.string(from: startDate.addingTimeInterval(utcOffset))),
            URLQueryItem(name: "endDate", value: fractionalDateFormatter.string(from: endDate.addingTimeInterval(utcOffset))),
        ]
    }

    /// A recent upload can include older events. Check the corrected event dates after decoding.
    /// The v2 pump endpoints answer 422 without `lastUpdatedAt`, and pair it with a `lastGuid`
    /// cursor. Glooko does not validate the guid, so a fresh one starts from the beginning of the
    /// range each time. `lastUpdatedAt` filters on the server-side `updatedAt`, which unlike the
    /// pump timestamps really is UTC, so it is not shifted.
    private func pumpQuery(patientCode: String, from startDate: Date, to endDate: Date, utcOffset: TimeInterval) -> [URLQueryItem] {
        dateRangeQuery(patientCode: patientCode, from: startDate, to: endDate, utcOffset: utcOffset) + [
            URLQueryItem(name: "lastUpdatedAt", value: fractionalDateFormatter.string(from: startDate)),
            URLQueryItem(name: "lastGuid", value: UUID().uuidString.lowercased()),
            URLQueryItem(name: "limit", value: String(pumpLimit)),
        ]
    }


    //MARK: Timestamps

    /// For the fields Glooko really does report in UTC, such as the sync timestamps.
    private func trueInstant(from timestamp: String) -> Date? {
        fractionalDateFormatter.date(from: timestamp) ?? wholeSecondDateFormatter.date(from: timestamp)
    }

    /// For reading and pump timestamps, which carry the patient's local wall-clock time under a
    /// "Z" suffix. Undoing the account's offset turns them back into real instants.
    private func localStampedInstant(from timestamp: String, utcOffset: TimeInterval) -> Date? {
        trueInstant(from: timestamp)?.addingTimeInterval(-utcOffset)
    }

    /// Parses the "-04:00" shape Glooko reports on the user record.
    static func utcOffset(from value: String) throws -> TimeInterval {
        let parts = value.dropFirst().split(separator: ":", omittingEmptySubsequences: false)
        guard let sign = value.first, sign == "+" || sign == "-",
              parts.count == 2,
              let hours = Int(parts[0]), (0...23).contains(hours),
              let minutes = Int(parts[1]), (0...59).contains(minutes) else {
            throw GlookoError.malformedUTCOffset(value)
        }
        let magnitude = TimeInterval(hours * 3600 + minutes * 60)
        return sign == "-" ? -magnitude : magnitude
    }
}
