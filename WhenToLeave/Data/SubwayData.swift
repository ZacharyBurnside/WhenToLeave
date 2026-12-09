import Foundation
import SwiftUI

/// Static subway data bundled with the app (subway.json), built from the MTA's
/// published schedule: stations, lines, stop patterns with typical ride times,
/// trains-per-hour by stop, and station-to-station transfers.
final class SubwayData {
    static let shared = SubwayData()

    struct Station {
        let id: String
        let name: String
        let lat: Double
        let lon: Double
        let routes: [String]
    }

    struct Route {
        let id: String
        let short: String
        let colorHex: String
        let textHex: String
        let name: String
        var color: Color { Color(hex: colorHex) }
        var textColor: Color { Color(hex: textHex) }
        var isExpress: Bool { id.count > 1 && id.hasSuffix("X") }
    }

    struct Pattern {
        let route: String
        let headsign: String
        let stops: [String]      // stop ids with direction, e.g. "Q04S"
        let parents: [String]    // station ids, e.g. "Q04"
        let offsets: [Double]    // minutes from the first stop (median across trips)
        let trips: Int
    }

    let stations: [String: Station]
    let routes: [String: Route]
    let patterns: [Pattern]
    let headways: [String: [String: [Int]]]   // daytype -> "route|stop" -> trains per hour (24)
    let transfers: [String: [(String, Int)]]  // station -> [(other station, seconds)]
    let version: String

    private init() {
        var st: [String: Station] = [:]
        var rt: [String: Route] = [:]
        var pats: [Pattern] = []
        var hw: [String: [String: [Int]]] = [:]
        var tx: [String: [(String, Int)]] = [:]
        var ver = ""

        if let url = Bundle.main.url(forResource: "subway", withExtension: "json"),
           let raw = try? Data(contentsOf: url),
           let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            ver = obj["version"] as? String ?? ""
            for case let row as [Any] in (obj["stations"] as? [Any] ?? []) where row.count >= 5 {
                guard let id = row[0] as? String, let name = row[1] as? String,
                      let lat = row[2] as? Double, let lon = row[3] as? Double else { continue }
                st[id] = Station(id: id, name: name, lat: lat, lon: lon, routes: row[4] as? [String] ?? [])
            }
            for (id, value) in (obj["routes"] as? [String: Any] ?? [:]) {
                guard let a = value as? [String], a.count >= 4 else { continue }
                rt[id] = Route(id: id, short: a[0], colorHex: a[1], textHex: a[2], name: a[3])
            }
            for case let p as [String: Any] in (obj["patterns"] as? [Any] ?? []) {
                guard let r = p["r"] as? String, let s = p["s"] as? [String] else { continue }
                let o = (p["o"] as? [Any] ?? []).map { ($0 as? Double) ?? 0 }
                guard o.count == s.count else { continue }
                let parents = s.map { stop -> String in
                    if st[stop] != nil { return stop }
                    let base = String(stop.dropLast())
                    return st[base] != nil ? base : stop
                }
                pats.append(Pattern(route: r, headsign: p["h"] as? String ?? "", stops: s,
                                    parents: parents, offsets: o, trips: p["n"] as? Int ?? 0))
            }
            hw = obj["headways"] as? [String: [String: [Int]]] ?? [:]
            for case let row as [Any] in (obj["transfers"] as? [Any] ?? []) where row.count >= 3 {
                guard let a = row[0] as? String, let b = row[1] as? String else { continue }
                let secs = row[2] as? Int ?? 180
                tx[a, default: []].append((b, secs))
            }
        }
        stations = st
        routes = rt
        patterns = pats
        headways = hw
        transfers = tx
        version = ver
    }

    func route(_ id: String) -> Route {
        routes[id] ?? Route(id: id, short: id, colorHex: "808183", textHex: "FFFFFF", name: "")
    }

    func stationName(_ id: String) -> String {
        stations[id]?.name ?? id
    }

    /// Walking minutes on Manhattan's grid (straight line x 1.3 at 80 m/min).
    func walkMinutes(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let mid = (lat1 + lat2) / 2 * .pi / 180
        let dx = (lon2 - lon1) * 111_320 * cos(mid)
        let dy = (lat2 - lat1) * 110_540
        return max(1, (dx * dx + dy * dy).squareRoot() * 1.3 / 80)
    }

    func stationsNear(_ lat: Double, _ lon: Double, maxWalk: Double) -> [String: Double] {
        var out: [String: Double] = [:]
        for s in stations.values {
            let w = walkMinutes(lat, lon, s.lat, s.lon)
            if w <= maxWalk { out[s.id] = w }
        }
        return out
    }

    struct Clock {
        let daytype: String
        let hour: Int
    }

    /// Service day type and hour in New York for an epoch time.
    func clock(_ t: Double) -> Clock {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Fmt.ny
        let d = Date(timeIntervalSince1970: t)
        let weekday = cal.component(.weekday, from: d)
        return Clock(daytype: weekday == 1 ? "sun" : (weekday == 7 ? "sat" : "wkd"),
                     hour: cal.component(.hour, from: d))
    }

    private func counts(_ route: String, _ stop: String, _ c: Clock) -> [Int]? {
        guard let a = headways[c.daytype]?["\(route)|\(stop)"], a.count == 24 else { return nil }
        return a
    }

    /// Whether `route` actually stops at `stop` at that hour (filters out
    /// overnight-only or rush-only patterns at other times of day).
    func serves(route: String, stop: String, clock c: Clock) -> Bool {
        guard let a = counts(route, stop, c) else { return false }
        return a[c.hour] > 0 || a[(c.hour + 23) % 24] > 0
    }

    /// Typical minutes between trains of `route` at `stop` at that hour.
    func headway(route: String, stop: String, clock c: Clock) -> Double {
        guard let a = counts(route, stop, c) else { return 10 }
        var n = a[c.hour]
        if n == 0 { n = max(a[(c.hour + 23) % 24], a[(c.hour + 1) % 24]) }
        if n == 0 { return 20 }
        return min(30, max(2, 60.0 / Double(n)))
    }

    func headway(route: String, stop: String, at t: Double) -> Double {
        headway(route: route, stop: stop, clock: clock(t))
    }
}

extension Color {
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        self.init(red: Double((v >> 16) & 0xFF) / 255,
                  green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255)
    }
}

enum Fmt {
    static let ny = TimeZone(identifier: "America/New_York") ?? .current

    private static let hm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm"
        f.timeZone = ny
        return f
    }()

    private static let ampm: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "a"
        f.timeZone = ny
        return f
    }()

    static func time(_ t: Double) -> String { hm.string(from: Date(timeIntervalSince1970: t)) }
    static func suffix(_ t: Double) -> String { ampm.string(from: Date(timeIntervalSince1970: t)) }
    static func full(_ t: Double) -> String { time(t) + " " + suffix(t) }
    static func mins(_ m: Double) -> String { "\(max(0, Int(m.rounded()))) min" }
}
