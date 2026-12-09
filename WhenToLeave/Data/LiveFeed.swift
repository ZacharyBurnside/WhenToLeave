import Foundation

struct StopTime {
    let arr: Double?
    let dep: Double?
    let idx: Int
}

struct LiveTrip {
    let route: String
    let stops: [String: StopTime]
}

struct ServiceAlert: Identifiable, Hashable {
    let id = UUID()
    let routes: [String]
    let text: String
}

/// Minimal GTFS-realtime protobuf reader. Only the fields this app needs:
/// trip updates (route, stop times) and alerts (routes, active period, English header).
enum GTFSRealtime {
    static func readVarint(_ b: [UInt8], _ i: inout Int, _ end: Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while i < end && shift < 64 {
            let c = b[i]
            i += 1
            result |= UInt64(c & 0x7F) << shift
            if c & 0x80 == 0 { return result }
            shift += 7
        }
        return nil
    }

    /// Calls `f(field, wireType, varintValue, subRange)` for each field in `r`.
    static func forEach(_ b: [UInt8], _ r: Range<Int>, _ f: (Int, Int, UInt64, Range<Int>) -> Void) {
        var i = r.lowerBound
        let end = r.upperBound
        while i < end {
            guard let key = readVarint(b, &i, end) else { return }
            let field = Int(key >> 3)
            let wire = Int(key & 7)
            switch wire {
            case 0:
                guard let v = readVarint(b, &i, end) else { return }
                f(field, 0, v, i..<i)
            case 1:
                guard i + 8 <= end else { return }
                f(field, 1, 0, i..<(i + 8))
                i += 8
            case 2:
                guard let len = readVarint(b, &i, end), len <= UInt64(end - i) else { return }
                let n = Int(len)
                f(field, 2, 0, i..<(i + n))
                i += n
            case 5:
                guard i + 4 <= end else { return }
                f(field, 5, 0, i..<(i + 4))
                i += 4
            default:
                return
            }
        }
    }

    static func string(_ b: [UInt8], _ r: Range<Int>) -> String {
        String(decoding: b[r], as: UTF8.self)
    }

    private static func eventTime(_ b: [UInt8], _ r: Range<Int>) -> Double? {
        var t: Double?
        forEach(b, r) { f, w, v, _ in
            if f == 2 && w == 0 { t = Double(v) }
        }
        return t
    }

    private static func tripUpdate(_ b: [UInt8], _ r: Range<Int>) -> LiveTrip? {
        var route = ""
        var stops: [String: StopTime] = [:]
        var k = 0
        forEach(b, r) { f, w, _, sub in
            if f == 1 && w == 2 {
                forEach(b, sub) { f2, w2, _, s2 in
                    if f2 == 5 && w2 == 2 { route = string(b, s2) }
                }
            } else if f == 2 && w == 2 {
                var sid = ""
                var arr: Double?
                var dep: Double?
                forEach(b, sub) { f2, w2, _, s2 in
                    if f2 == 4 && w2 == 2 { sid = string(b, s2) }
                    else if f2 == 2 && w2 == 2 { arr = eventTime(b, s2) }
                    else if f2 == 3 && w2 == 2 { dep = eventTime(b, s2) }
                }
                if !sid.isEmpty {
                    stops[sid] = StopTime(arr: arr, dep: dep, idx: k)
                    k += 1
                }
            }
        }
        if route.isEmpty || stops.isEmpty { return nil }
        return LiveTrip(route: route, stops: stops)
    }

    static func parseTrips(_ b: [UInt8]) -> (timestamp: Double, trips: [LiveTrip]) {
        var ts: Double = 0
        var trips: [LiveTrip] = []
        forEach(b, 0..<b.count) { f, w, _, sub in
            if f == 1 && w == 2 {
                forEach(b, sub) { f2, w2, v2, _ in
                    if f2 == 3 && w2 == 0 { ts = Double(v2) }
                }
            } else if f == 2 && w == 2 {
                forEach(b, sub) { f2, w2, _, s2 in
                    if f2 == 3 && w2 == 2, let t = tripUpdate(b, s2) { trips.append(t) }
                }
            }
        }
        return (ts, trips)
    }

    struct RawAlert {
        let routes: [String]
        let periods: [(Double, Double)]
        let header: String
    }

    private static func englishText(_ b: [UInt8], _ r: Range<Int>) -> String {
        var best = ""
        forEach(b, r) { f, w, _, sub in
            guard f == 1 && w == 2 else { return }
            var text = ""
            var lang = ""
            forEach(b, sub) { a, aw, _, s in
                if a == 1 && aw == 2 { text = string(b, s) }
                else if a == 2 && aw == 2 { lang = string(b, s) }
            }
            if best.isEmpty && (lang.isEmpty || lang == "en") { best = text }
        }
        return best
    }

    static func parseAlerts(_ b: [UInt8]) -> [RawAlert] {
        var out: [RawAlert] = []
        forEach(b, 0..<b.count) { f, w, _, sub in
            guard f == 2 && w == 2 else { return }
            forEach(b, sub) { f2, w2, _, s2 in
                guard f2 == 5 && w2 == 2 else { return }
                var routes: [String] = []
                var periods: [(Double, Double)] = []
                var header = ""
                forEach(b, s2) { f3, w3, _, s3 in
                    if f3 == 1 && w3 == 2 {
                        var start: Double = 0
                        var end: Double = 0
                        forEach(b, s3) { a, aw, v, _ in
                            if a == 1 && aw == 0 { start = Double(v) }
                            else if a == 2 && aw == 0 { end = Double(v) }
                        }
                        periods.append((start, end))
                    } else if f3 == 5 && w3 == 2 {
                        forEach(b, s3) { a, aw, _, s in
                            if a == 2 && aw == 2 { routes.append(string(b, s)) }
                        }
                    } else if f3 == 10 && w3 == 2 {
                        header = englishText(b, s3)
                    }
                }
                if !header.isEmpty { out.append(RawAlert(routes: routes, periods: periods, header: header)) }
            }
        }
        return out
    }
}

/// Fetches the MTA's live subway feeds (no API key needed) with a short cache.
actor LiveFeed {
    static let shared = LiveFeed()

    static let base = "https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/"
    static let feeds: [String: [String]] = [
        "nyct%2Fgtfs": ["1", "2", "3", "4", "5", "6", "6X", "7", "7X", "GS"],
        "nyct%2Fgtfs-ace": ["A", "C", "E", "H", "FS"],
        "nyct%2Fgtfs-bdfm": ["B", "D", "F", "FX", "M"],
        "nyct%2Fgtfs-g": ["G"],
        "nyct%2Fgtfs-jz": ["J", "Z"],
        "nyct%2Fgtfs-nqrw": ["N", "Q", "R", "W"],
        "nyct%2Fgtfs-l": ["L"],
        "nyct%2Fgtfs-si": ["SI"],
    ]
    static let alertsPath = "camsys%2Fsubway-alerts"

    private var tripCache: [String: (fetched: Date, stamp: Double, trips: [LiveTrip])] = [:]
    private var alertCache: (fetched: Date, alerts: [GTFSRealtime.RawAlert])?

    private func download(_ path: String) async -> [UInt8]? {
        guard let url = URL(string: LiveFeed.base + path) else { return nil }
        let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        guard let result = try? await URLSession.shared.data(for: req),
              let http = result.1 as? HTTPURLResponse, http.statusCode == 200 else { return nil }
        return [UInt8](result.0)
    }

    /// Live trips for the given routes, plus the age in seconds of the oldest feed used.
    func trips(for routes: Set<String>) async -> (byRoute: [String: [LiveTrip]], age: Double?) {
        var paths = Set<String>()
        for r in routes {
            let hits = LiveFeed.feeds.filter { $0.value.contains(r) }.map { $0.key }
            if hits.isEmpty { paths.formUnion(LiveFeed.feeds.keys) } else { paths.formUnion(hits) }
        }
        var out: [String: [LiveTrip]] = [:]
        var age: Double?
        let now = Date()
        for p in paths.sorted() {
            var entry = tripCache[p]
            if entry == nil || now.timeIntervalSince(entry!.fetched) > 20 {
                if let bytes = await download(p) {
                    let parsed = GTFSRealtime.parseTrips(bytes)
                    entry = (fetched: Date(), stamp: parsed.timestamp, trips: parsed.trips)
                    tripCache[p] = entry
                }
            }
            guard let e = entry else { continue }
            if e.stamp > 0 { age = max(age ?? 0, now.timeIntervalSince1970 - e.stamp) }
            for t in e.trips where routes.contains(t.route) {
                out[t.route, default: []].append(t)
            }
        }
        return (out, age)
    }

    func alerts(for routes: Set<String>) async -> [ServiceAlert] {
        let now = Date()
        if alertCache == nil || now.timeIntervalSince(alertCache!.fetched) > 60 {
            if let bytes = await download(LiveFeed.alertsPath) {
                alertCache = (fetched: Date(), alerts: GTFSRealtime.parseAlerts(bytes))
            }
        }
        guard let all = alertCache?.alerts else { return [] }
        let wanted = routes.union(routes.map { $0.count > 1 && $0.hasSuffix("X") ? String($0.dropLast()) : $0 })
        let t = now.timeIntervalSince1970
        var seen = Set<String>()
        var out: [ServiceAlert] = []
        for a in all {
            let hit = a.routes.filter { wanted.contains($0) }
            if hit.isEmpty || seen.contains(a.header) { continue }
            if !a.periods.isEmpty && !a.periods.contains(where: { $0.0 <= t && ($0.1 == 0 || t <= $0.1) }) { continue }
            seen.insert(a.header)
            out.append(ServiceAlert(routes: Array(Set(hit)).sorted(), text: a.header))
            if out.count >= 5 { break }
        }
        return out
    }
}
