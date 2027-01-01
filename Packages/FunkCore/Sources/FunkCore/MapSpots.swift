import Foundation

/// A small square on the map with everything that was measured in it.
public struct MapSpot: Identifiable, Equatable, Sendable {
    public let id: String
    public let latitude: Double
    public let longitude: Double
    public let seconds: TimeInterval
    /// Mean in dBm, nil without a measurement.
    public let rsrp: Double?
    public let level: SignalLevel?
    /// Longest used first.
    public let bands: [String]
    public let mode: RadioMode
}

public enum MapSpots {
    /// Joins samples to at most `limit` squares, as small as possible. With `band` only the
    /// samples in which that band was in use count, with its reception.
    public static func join(_ samples: [Sample], band: String? = nil, limit: Int) -> [MapSpot] {
        let placed = samples.filter { s in
            s.latitude != nil && s.longitude != nil && (band == nil || s.cells.contains { $0.bandName == band })
        }
        var metres = 50.0
        while true {
            let squares = Dictionary(grouping: placed) { s in
                let size = metres / 111_000
                let row = Int((s.latitude! / size).rounded(.down))
                // Degrees of longitude are narrower away from the equator. Same for a whole row.
                let width = size / max(0.05, cos(Double(row) * size * .pi / 180))
                return [row, Int((s.longitude! / width).rounded(.down))]
            }
            if squares.count <= max(1, limit) { return squares.map { spot($0.key, $0.value, band: band) }.sorted { $0.id < $1.id } }
            metres *= 1.5
        }
    }

    private static func spot(_ square: [Int], _ samples: [Sample], band: String?) -> MapSpot {
        var rsrp = Spread(), share = Spread(), bands: [String: Double] = [:], modes: [RadioMode: Double] = [:]
        var lat = 0.0, lon = 0.0, seconds = 0.0, weight = 0.0
        for s in samples {
            let w = max(0.001, s.duration)
            let cell = band == nil ? s.serving : s.cells.first { $0.bandName == band }
            rsrp.add(cell.flatMap { s.values(of: $0) }?.rsrp, weight: w)
            share.add(s.share, weight: w)
            for name in Set(s.cells.compactMap(\.bandName)) { bands[name, default: 0] += w }
            modes[s.mode, default: 0] += w
            lat += s.latitude! * w
            lon += s.longitude! * w
            weight += w
            seconds += s.duration
        }
        let mode = modes.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key ?? .none
        return MapSpot(id: "\(square[0])/\(square[1])", latitude: lat / weight, longitude: lon / weight, seconds: seconds,
                       rsrp: rsrp.mean, level: mode == .none ? nil : SignalLevel(rsrp: rsrp.mean, share: share.mean),
                       bands: bands.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key), mode: mode)
    }
}
