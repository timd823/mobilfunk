import Foundation

/// Channel numbers and bands from 3GPP TS 36.101 (LTE) and TS 38.104 (5G).
public enum Spectrum {
    struct LTEBand {
        let number: Int
        /// Lowest downlink frequency in MHz and its channel number.
        let low: Double
        let channels: ClosedRange<Int>
        /// nil = downlink only, equal to `low` = the same frequency both ways (TDD).
        let uplinkLow: Double?
        let name: String
    }

    static let lte: [LTEBand] = [
        .init(number: 1, low: 2110, channels: 0...599, uplinkLow: 1920, name: "2100 MHz"),
        .init(number: 2, low: 1930, channels: 600...1199, uplinkLow: 1850, name: "1900 MHz"),
        .init(number: 3, low: 1805, channels: 1200...1949, uplinkLow: 1710, name: "1800 MHz"),
        .init(number: 4, low: 2110, channels: 1950...2399, uplinkLow: 1710, name: "1700/2100 MHz"),
        .init(number: 5, low: 869, channels: 2400...2649, uplinkLow: 824, name: "850 MHz"),
        .init(number: 7, low: 2620, channels: 2750...3449, uplinkLow: 2500, name: "2600 MHz"),
        .init(number: 8, low: 925, channels: 3450...3799, uplinkLow: 880, name: "900 MHz"),
        .init(number: 11, low: 1475.9, channels: 4750...4949, uplinkLow: 1427.9, name: "1500 MHz"),
        .init(number: 12, low: 729, channels: 5010...5179, uplinkLow: 699, name: "700 MHz"),
        .init(number: 13, low: 746, channels: 5180...5279, uplinkLow: 777, name: "700 MHz"),
        .init(number: 14, low: 758, channels: 5280...5379, uplinkLow: 788, name: "700 MHz"),
        .init(number: 17, low: 734, channels: 5730...5849, uplinkLow: 704, name: "700 MHz"),
        .init(number: 18, low: 860, channels: 5850...5999, uplinkLow: 815, name: "850 MHz"),
        .init(number: 19, low: 875, channels: 6000...6149, uplinkLow: 830, name: "850 MHz"),
        .init(number: 20, low: 791, channels: 6150...6449, uplinkLow: 832, name: "800 MHz"),
        .init(number: 21, low: 1495.9, channels: 6450...6599, uplinkLow: 1447.9, name: "1500 MHz"),
        .init(number: 25, low: 1930, channels: 8040...8689, uplinkLow: 1850, name: "1900 MHz"),
        .init(number: 26, low: 859, channels: 8690...9039, uplinkLow: 814, name: "850 MHz"),
        .init(number: 28, low: 758, channels: 9210...9659, uplinkLow: 703, name: "700 MHz"),
        .init(number: 29, low: 717, channels: 9660...9769, uplinkLow: nil, name: "700 MHz"),
        .init(number: 30, low: 2350, channels: 9770...9869, uplinkLow: 2305, name: "2300 MHz"),
        .init(number: 32, low: 1452, channels: 9920...10359, uplinkLow: nil, name: "1500 MHz"),
        .init(number: 34, low: 2010, channels: 36200...36349, uplinkLow: 2010, name: "2000 MHz"),
        .init(number: 38, low: 2570, channels: 37750...38249, uplinkLow: 2570, name: "2600 MHz"),
        .init(number: 39, low: 1880, channels: 38250...38649, uplinkLow: 1880, name: "1900 MHz"),
        .init(number: 40, low: 2300, channels: 38650...39649, uplinkLow: 2300, name: "2300 MHz"),
        .init(number: 41, low: 2496, channels: 39650...41589, uplinkLow: 2496, name: "2500 MHz"),
        .init(number: 42, low: 3400, channels: 41590...43589, uplinkLow: 3400, name: "3500 MHz"),
        .init(number: 43, low: 3600, channels: 43590...45589, uplinkLow: 3600, name: "3700 MHz"),
        .init(number: 46, low: 5150, channels: 46790...54539, uplinkLow: 5150, name: "5 GHz"),
        .init(number: 48, low: 3550, channels: 55240...56739, uplinkLow: 3550, name: "3600 MHz"),
        .init(number: 66, low: 2110, channels: 66436...67335, uplinkLow: 1710, name: "1700/2100 MHz"),
        .init(number: 71, low: 617, channels: 68586...68935, uplinkLow: 663, name: "600 MHz"),
        .init(number: 72, low: 461, channels: 68936...68985, uplinkLow: 451, name: "450 MHz"),
    ]

    private static let nrNames: [Int: String] = [
        1: "2100 MHz", 2: "1900 MHz", 3: "1800 MHz", 5: "850 MHz", 7: "2600 MHz", 8: "900 MHz", 12: "700 MHz",
        20: "800 MHz", 25: "1900 MHz", 26: "850 MHz", 28: "700 MHz", 38: "2600 MHz", 40: "2300 MHz",
        41: "2500 MHz", 48: "3600 MHz", 66: "1700/2100 MHz", 71: "600 MHz", 75: "1500 MHz", 76: "1500 MHz",
        77: "3700 MHz", 78: "3500 MHz", 79: "4700 MHz", 257: "28 GHz", 258: "26 GHz", 260: "39 GHz", 261: "28 GHz",
    ]

    static func lteBand(channel: Int) -> LTEBand? { lte.first { $0.channels.contains(channel) } }

    /// "1800 MHz", how people call the band.
    public static func name(technology: Technology, band: Int) -> String? {
        switch technology {
        case .lte, .umts: return lte.first { $0.number == band }?.name
        case .nr: return nrNames[band]
        case .gsm: return nil
        }
    }

    public static func downlinkMHz(technology: Technology, channel: Int) -> Double? {
        switch technology {
        case .lte:
            return lteBand(channel: channel).map { $0.low + 0.1 * Double(channel - $0.channels.lowerBound) }
        case .nr:
            switch channel {
            case 1..<600_000: return Double(channel) * 0.005
            case 600_000..<2_016_667: return 3000 + Double(channel - 600_000) * 0.015
            case 2_016_667...3_279_165: return 24_250.08 + Double(channel - 2_016_667) * 0.06
            default: return nil
            }
        case .umts:
            // Additional channels of some bands follow another rule and lie below this.
            return channel >= 1162 ? Double(channel) / 5 : nil
        case .gsm:
            switch channel {
            case 0...124: return 935 + 0.2 * Double(channel)
            case 975...1023: return 935 + 0.2 * Double(channel - 1024)
            case 512...885: return 1805.2 + 0.2 * Double(channel - 512)
            default: return nil
            }
        }
    }

    public static func lteUplinkMHz(channel: Int) -> Double? {
        guard let band = lteBand(channel: channel), let low = band.uplinkLow else { return nil }
        return low + 0.1 * Double(channel - band.channels.lowerBound)
    }

    /// The modem gives resource blocks (6...100) or the position in that list.
    static func lteBandwidthMHz(_ raw: Int) -> Double? {
        let blocks = [6: 1.4, 15: 3, 25: 5, 50: 10, 75: 15, 100: 20]
        return blocks[raw] ?? [1: 3, 2: 5, 3: 10, 4: 15, 5: 20][raw]
    }

    /// Either already MHz or resource blocks. nil when it cannot be told (25 fits both).
    static func nrBandwidthMHz(_ raw: Int, subcarrier: Int?) -> Double? {
        if raw == 25 { return nil }
        if [5, 10, 15, 20, 30, 35, 40, 45, 50, 60, 70, 80, 90, 100, 200, 400].contains(raw) { return Double(raw) }
        let blocks15 = [52: 10, 79: 15, 106: 20, 133: 25, 160: 30, 188: 35, 216: 40, 242: 45, 270: 50]
        let blocks30 = [11: 5, 24: 10, 38: 15, 51: 20, 65: 25, 78: 30, 92: 35, 106: 40, 119: 45, 133: 50,
                        162: 60, 189: 70, 217: 80, 245: 90, 273: 100]
        switch subcarrier {
        case 0, 15: return blocks15[raw].map(Double.init)
        case 1, 30: return blocks30[raw].map(Double.init)
        default:
            let a = blocks15[raw], b = blocks30[raw]
            return a != nil && b != nil ? nil : (a ?? b).map(Double.init)
        }
    }

    /// What a frequency is good for, in a few words.
    public static func character(ofMHz mhz: Double) -> String {
        switch mhz {
        case ..<1000: return "Große Reichweite, kommt gut in Gebäude"
        case ..<3000: return "Mischung aus Reichweite und Tempo"
        case ..<7000: return "Hohes Tempo, geringere Reichweite"
        default: return "Sehr hohes Tempo, nur in Sichtweite"
        }
    }
}

public enum Operators {
    private static let names: [Int: [Int: String]] = [
        262: [1: "Telekom", 2: "Vodafone", 3: "o2", 4: "Vodafone", 6: "Telekom", 7: "o2", 8: "o2", 9: "Vodafone",
              11: "o2", 23: "1&1", 10: "DB InfraGO"],
        232: [1: "A1", 3: "Magenta", 5: "Drei", 10: "Drei"],
        228: [1: "Swisscom", 2: "Sunrise", 3: "Salt"],
        204: [4: "Vodafone NL", 8: "KPN", 16: "Odido", 20: "Odido"],
        206: [1: "Proximus", 10: "Orange BE", 20: "Base"],
        208: [1: "Orange FR", 10: "SFR", 15: "Free", 20: "Bouygues"],
        230: [1: "T-Mobile CZ", 2: "O2 CZ", 3: "Vodafone CZ"],
        238: [1: "TDC", 2: "Telenor DK", 20: "Telia DK", 6: "3 DK"],
        260: [1: "Plus", 2: "T-Mobile PL", 3: "Orange PL", 6: "Play"],
        270: [1: "POST", 77: "Tango", 99: "Orange LU"],
        222: [1: "TIM", 10: "Vodafone IT", 50: "Iliad", 88: "WindTre"],
        214: [1: "Vodafone ES", 3: "Orange ES", 4: "Yoigo", 7: "Movistar"],
    ]

    public static func name(mcc: Int?, mnc: Int?) -> String? {
        guard let mcc, let mnc else { return nil }
        return names[mcc]?[mnc] ?? "Netz \(mcc)-\(mnc < 10 ? "0" : "")\(mnc)"
    }
}
