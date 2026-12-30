import Foundation

/// Glooko's sign-in body carries a device description alongside the credentials. The API rejects
/// the request without one, and the values below are what the Android Logbook app sends.
struct GlookoSignInRequest: Encodable {
    let userLogin: UserLogin
    let deviceInformation: DeviceInformation

    init(credentials: GlookoCredentials, deviceID: String, serialNumber: String) {
        self.userLogin = UserLogin(email: credentials.email, password: credentials.password)
        self.deviceInformation = DeviceInformation(serialNumber: serialNumber, deviceId: deviceID)
    }

    struct UserLogin: Encodable {
        let email: String
        let password: String
    }

    struct DeviceInformation: Encodable {
        let applicationType = "logbook"
        let os = "android"
        let osVersion = "33"
        let device = "Google Pixel 4a"
        let deviceManufacturer = "Google"
        let deviceModel = "Pixel 4a"
        let serialNumber: String
        let clinicalResearch = false
        let deviceId: String
        let applicationVersion = "6.1.3"
        let buildNumber = "0"
        let gitHash = "g4fbed2011b"
    }
}

struct GlookoSignInResponse: Decodable {
    let userLogin: UserLogin

    struct UserLogin: Decodable {
        let firstName: String?
        let lastName: String?
        let glookoCode: String
        let utcOffset: String
        let twoFa: Bool?
        let preference: Preference
        let lastSyncTimestamps: LastSyncTimestamps?
    }

    struct Preference: Decodable {
        let meterUnits: String?
    }

    struct LastSyncTimestamps: Decodable {
        let lastSyncTimestamp: String?
    }
}

/// The v3 graph endpoint answers with a `series` object mixing arrays of points with a string
/// naming the CGM brand, so the keys are spelled out rather than decoded as a dictionary.
struct GlookoGraphResponse: Decodable {
    let series: Series

    struct Series: Decodable {
        let cgmDeviceDataBrand: String?
        let cgmHigh: [Point]?
        let cgmNormal: [Point]?
        let cgmLow: [Point]?

        var allPoints: [(band: String, point: Point)] {
            var points = (cgmHigh ?? []).map { ("cgmHigh", $0) }
            points += (cgmNormal ?? []).map { ("cgmNormal", $0) }
            points += (cgmLow ?? []).map { ("cgmLow", $0) }
            return points
        }
    }

    struct Point: Decodable {
        /// Display glucose in the account's meter units.
        let y: Double
        let timestamp: String
        let calculated: Bool?
    }
}

struct GlookoBolusResponse: Decodable {
    let normalBoluses: [Bolus]

    struct Bolus: Decodable {
        let guid: String
        let pumpTimestamp: String
        let syncTimestamp: String?
        let insulinDelivered: Double
        let insulinProgrammed: Double?
        let carbsInput: Double?
        let insulinOnBoard: Double?
        let bloodGlucoseInput: Double?
        let pumpName: String?
        let softDeleted: Bool?
    }
}

struct GlookoScheduledBasalResponse: Decodable {
    let scheduledBasals: [ScheduledBasal]

    struct ScheduledBasal: Decodable {
        let guid: String
        let pumpTimestamp: String
        let syncTimestamp: String?
        let rate: Double
        let duration: Double?
        let softDeleted: Bool?
    }
}

/// The settings endpoint answers in snake_case, unlike the v2 event endpoints, so these spell out
/// their keys rather than switching the decoder's global strategy.
struct GlookoSettingsResponse: Decodable {
    let settings: [Setting]

    struct Setting: Decodable {
        let pumpTimestamp: String?
        let activeCGM: String?
        let activeInsulinTime: Double?
        let maxBolus: Double?
        let maxBasalRate: Double?
        let basalSettings: [BasalSetting]?
        let bolusSettings: [BolusSetting]?

        enum CodingKeys: String, CodingKey {
            case pumpTimestamp = "pump_timestamp"
            case activeCGM = "active_cgm"
            case activeInsulinTime = "active_insulin_time"
            case maxBolus = "max_bolus"
            case maxBasalRate = "max_basal_rate"
            case basalSettings = "basal_settings"
            case bolusSettings = "bolus_settings"
        }
    }

    struct BasalSetting: Decodable {
        let isCurrent: Bool?
        let segments: [Segment]?

        enum CodingKeys: String, CodingKey {
            case isCurrent = "is_current"
            case segments
        }

        struct Segment: Decodable {
            let start: Double
            let end: Double
            let rate: Double
        }
    }

    struct BolusSetting: Decodable {
        let current: Bool?
        let isfSegments: [ISFSegment]?
        let carbRatioSegments: [CarbRatioSegment]?
        let targetSegments: [TargetSegment]?

        enum CodingKeys: String, CodingKey {
            case current
            case isfSegments = "isf_segments"
            case carbRatioSegments = "insulin_to_carb_ratio_segments"
            case targetSegments = "target_bg_segments"
        }

        struct ISFSegment: Decodable {
            let start: Double
            let end: Double
            let value: Double

            enum CodingKeys: String, CodingKey {
                case start, end
                case value = "insulin_sensitivity_factor"
            }
        }

        struct CarbRatioSegment: Decodable {
            let start: Double
            let end: Double
            let value: Double

            enum CodingKeys: String, CodingKey {
                case start, end
                case value = "insulin_to_carbs_ratio"
            }
        }

        struct TargetSegment: Decodable {
            let start: Double
            let end: Double
            let value: Double?

            enum CodingKeys: String, CodingKey {
                case start, end
                case value = "target_bg"
            }
        }
    }
}

struct GlookoPodChangeResponse: Decodable {
    let series: Series

    struct Series: Decodable {
        let reservoirChange: [Point]?
    }

    struct Point: Decodable {
        let timestamp: String
    }
}
