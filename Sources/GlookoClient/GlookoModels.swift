import Foundation

public enum GlookoServer: Sendable {
    case us
    case eu
    case ca
    case custom(apiHost: String, webOrigin: String)

    var apiHost: String {
        switch self {
        case .us: return "api.glooko.com"
        case .eu: return "eu.api.glooko.com"
        case .ca: return "ca.api.glooko.com"
        case .custom(let apiHost, _): return apiHost
        }
    }

    var webOrigin: String {
        switch self {
        case .us: return "https://my.glooko.com"
        case .eu: return "https://eu.my.glooko.com"
        case .ca: return "https://ca.my.glooko.com"
        case .custom(_, let webOrigin): return webOrigin
        }
    }
}

public struct GlookoCredentials: Sendable {
    public let email: String
    public let password: String

    public init(email: String, password: String) {
        self.email = email
        self.password = password
    }

    public static func fromEnvironment() -> GlookoCredentials? {
        guard let email = ProcessInfo.processInfo.environment["GLOOKO_EMAIL"],
              let password = ProcessInfo.processInfo.environment["GLOOKO_PASSWORD"],
              !email.isEmpty, !password.isEmpty else {
            return nil
        }
        return GlookoCredentials(email: email, password: password)
    }
}

public enum GlookoGlucoseUnits: String, Encodable, Sendable {
    case mgdl
    case mmoll

    init(rawGlookoValue: String) {
        self = rawGlookoValue.lowercased().hasPrefix("mmol") ? .mmoll : .mgdl
    }

    func milligramsPerDeciliter(from displayValue: Double) -> Int {
        switch self {
        case .mgdl: return Int(displayValue.rounded())
        case .mmoll: return Int((displayValue * 18.0182).rounded())
        }
    }
}

public struct GlookoUser: Encodable, Sendable {
    public let firstName: String?
    public let lastName: String?
    public let patientCode: String
    public let glucoseUnits: GlookoGlucoseUnits
    /// The account's local offset from UTC. Reported timestamps are in this offset; see `GlookoClient`.
    public let utcOffset: TimeInterval
    /// When Glooko last accepted an upload from the pump and CGM. Unlike the reading timestamps
    /// this one is a true UTC instant.
    public let lastSyncDate: Date?

    public init(patientCode: String,
                glucoseUnits: GlookoGlucoseUnits, utcOffset: TimeInterval, lastSyncDate: Date?,
                firstName: String? = nil, lastName: String? = nil) {
        self.firstName = firstName
        self.lastName = lastName
        self.patientCode = patientCode
        self.glucoseUnits = glucoseUnits
        self.utcOffset = utcOffset
        self.lastSyncDate = lastSyncDate
    }
}

public struct GlookoGlucoseSeries: Encodable, Sendable {
    public let cgmBrand: String?
    public let readings: [GlookoGlucoseReading]
}

public struct GlookoGlucoseReading: Encodable, Sendable {
    public let date: Date
    public let glucoseMgDl: Int
    public let band: String?

    public init(date: Date, glucoseMgDl: Int, band: String? = nil) {
        self.band = band
        self.date = date
        self.glucoseMgDl = glucoseMgDl
    }
}

public struct GlookoBolus: Encodable, Sendable {
    public let guid: String
    public let date: Date
    public let insulinDelivered: Double
    public let insulinProgrammed: Double?
    public let carbsInput: Double?
    public let insulinOnBoard: Double?
    public let bloodGlucoseInput: Double?
    public let pumpName: String?
    public let syncDate: Date?

    public init(guid: String, date: Date, insulinDelivered: Double, insulinProgrammed: Double?,
                carbsInput: Double?, insulinOnBoard: Double?, bloodGlucoseInput: Double?,
                pumpName: String?, syncDate: Date?) {
        self.guid = guid
        self.date = date
        self.insulinDelivered = insulinDelivered
        self.insulinProgrammed = insulinProgrammed
        self.carbsInput = carbsInput
        self.insulinOnBoard = insulinOnBoard
        self.bloodGlucoseInput = bloodGlucoseInput
        self.pumpName = pumpName
        self.syncDate = syncDate
    }
}

public struct GlookoScheduledBasal: Encodable, Sendable {
    public let guid: String
    public let date: Date
    public let rate: Double
    public let duration: TimeInterval?
    public let syncDate: Date?

    public init(guid: String, date: Date, rate: Double, duration: TimeInterval?, syncDate: Date?) {
        self.guid = guid
        self.date = date
        self.rate = rate
        self.duration = duration
        self.syncDate = syncDate
    }
}

public enum GlookoError: LocalizedError, Sendable {
    case requestFailed(path: String, statusCode: Int)
    case decodingFailed(path: String)
    case windowTooLarge
    case notSignedIn
    case twoFactorRequired
    case missingSessionCookie
    case malformedUTCOffset(String)

    public var errorDescription: String? {
        switch self {
        case .requestFailed(let path, let statusCode):
            return "\(path) returned HTTP \(statusCode)"
        case .decodingFailed(let path):
            return "Could not read the response from \(path)"
        case .windowTooLarge:
            return "Glooko returned a full page of pump records. Try a smaller --hours value."
        case .notSignedIn:
            return "Call signIn() before requesting Glooko data."
        case .twoFactorRequired:
            return "The Glooko account requires two-factor authentication, which this client cannot complete."
        case .missingSessionCookie:
            return "Glooko accepted the credentials but did not return a session cookie."
        case .malformedUTCOffset(let value):
            return "Could not read the account's UTC offset from \"\(value)\"."
        }
    }
}

/// A time-of-day segment of a pump setting. `start` and `end` are seconds from local midnight,
/// which is how Glooko reports them.
public struct GlookoSettingSegment: Encodable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let value: Double

    public init(start: TimeInterval, end: TimeInterval, value: Double) {
        self.start = start
        self.end = end
        self.value = value
    }

    public var startDescription: String {
        String(format: "%02d:%02d", Int(start) / 3600, (Int(start) % 3600) / 60)
    }
}

public struct GlookoTherapySettings: Encodable, Sendable {
    /// When the pump reported these settings, corrected to a true instant.
    public let date: Date
    public let activeCGM: String?
    public let insulinDuration: TimeInterval?
    public let maxBolus: Double?
    public let maxBasalRate: Double?
    public let basalRates: [GlookoSettingSegment]
    /// mg/dL per unit.
    public let insulinSensitivity: [GlookoSettingSegment]
    /// Grams per unit.
    public let carbRatios: [GlookoSettingSegment]
    /// mg/dL.
    public let targetGlucose: [GlookoSettingSegment]

    public init(date: Date, activeCGM: String?, insulinDuration: TimeInterval?, maxBolus: Double?,
                maxBasalRate: Double?, basalRates: [GlookoSettingSegment],
                insulinSensitivity: [GlookoSettingSegment], carbRatios: [GlookoSettingSegment],
                targetGlucose: [GlookoSettingSegment]) {
        self.date = date
        self.activeCGM = activeCGM
        self.insulinDuration = insulinDuration
        self.maxBolus = maxBolus
        self.maxBasalRate = maxBasalRate
        self.basalRates = basalRates
        self.insulinSensitivity = insulinSensitivity
        self.carbRatios = carbRatios
        self.targetGlucose = targetGlucose
    }
}

/// A pod (reservoir) change reported by the pump.
public struct GlookoPodChange: Encodable, Sendable {
    public let date: Date

    public init(date: Date) {
        self.date = date
    }
}
