import Foundation
import CoreLocation

struct LegPlan: Hashable {
    let route: String
    let headsign: String
    let fromStop: String
    let toStop: String
    let fromStation: String
    let toStation: String
    let ride: Double
    let stops: Int
}

struct TimedLeg: Hashable {
    let plan: LegPlan
    let board: Double
    let alight: Double
    let live: Bool
}

struct Itinerary: Identifiable, Hashable {
    let id: String          // route signature, e.g. "Q" or "4>6"
    let walkStart: Double
    let legs: [TimedLeg]
    let transferMin: Double
    let walkEnd: Double
    let leave: Double
    let arrive: Double
    let late: Bool
    let live: Bool
}

struct WalkOnly {
    let minutes: Double
    let leave: Double
    let arrive: Double
}

struct PlanResult {
    let options: [Itinerary]
    let walk: WalkOnly
    let alerts: [ServiceAlert]
    let feedAge: Double?
    let deadline: Double?
    let margin: Double
    let generated: Double
}

/// Works out when to leave: finds stations near both ends, the subway lines
/// that connect them (direct or with one transfer), then times each option
/// against live trains, falling back to typical schedules beyond the live window.
enum Planner {
    static let platformMin = 2.0   // street to platform

    private struct Candidate {
        let walkStart: Double
        let legs: [LegPlan]
        let transferMin: Double
        let walkEnd: Double
        let estimate: Double
        let signature: String
    }

    private struct Tail {
        let pattern: Int
        let i: Int
        let j: Int
        let ride: Double
        let walkEnd: Double
    }

    static func base(_ r: String) -> String {
        r.count > 1 && r.hasSuffix("X") ? String(r.dropLast()) : r
    }

    static func plan(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                     deadline: Double?, margin: Double) async -> PlanResult {
        let data = SubwayData.shared
        let now = Date().timeIntervalSince1970
        let ref = deadline ?? now
        let direct = data.walkMinutes(from.latitude, from.longitude, to.latitude, to.longitude)

        let all = candidates(from: from, to: to, at: ref, data: data).filter { $0.estimate < direct + 5 }
        let oneSeat = all.filter { $0.legs.count == 1 }
        let bestDirect = oneSeat.first?.estimate ?? .infinity
        let transfers = all.filter { $0.legs.count == 2 && $0.estimate < bestDirect - 2 }
        let top = (Array(oneSeat.prefix(4)) + Array(transfers.prefix(3)))
            .sorted { $0.estimate < $1.estimate }
            .prefix(6)

        let routes = Set(top.flatMap { $0.legs.map { $0.route } })
        var live: [String: [LiveTrip]] = [:]
        var age: Double?
        if !routes.isEmpty {
            let r = await LiveFeed.shared.trips(for: routes)
            live = r.byRoute
            age = r.age
        }

        var options = top.map { time($0, live: live, now: now, deadline: deadline, margin: margin, data: data) }
        if deadline != nil {
            options.sort { a, b in
                if a.late != b.late { return !a.late }
                return a.late ? a.arrive < b.arrive : a.leave > b.leave
            }
        } else {
            options.sort { $0.arrive < $1.arrive }
        }
        options = Array(options.prefix(4))

        let shown = Set(options.flatMap { $0.legs.map { $0.plan.route } })
        var alerts: [ServiceAlert] = []
        if !shown.isEmpty { alerts = await LiveFeed.shared.alerts(for: shown) }

        let walkLeave = deadline.map { $0 - (direct + 1) * 60 } ?? now
        return PlanResult(options: options,
                          walk: WalkOnly(minutes: direct, leave: walkLeave, arrive: walkLeave + direct * 60),
                          alerts: alerts, feedAge: age, deadline: deadline, margin: margin, generated: now)
    }

    // MARK: - Route candidates

    private static func makeLeg(_ d: SubwayData, _ pi: Int, _ i: Int, _ j: Int) -> LegPlan {
        let p = d.patterns[pi]
        return LegPlan(route: p.route, headsign: p.headsign, fromStop: p.stops[i], toStop: p.stops[j],
                       fromStation: p.parents[i], toStation: p.parents[j],
                       ride: p.offsets[j] - p.offsets[i], stops: j - i)
    }

    private static func candidates(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D,
                                   at ref: Double, data: SubwayData) -> [Candidate] {
        let ck = data.clock(ref)
        let origins = data.stationsNear(from.latitude, from.longitude, maxWalk: 16)
        let dests = data.stationsNear(to.latitude, to.longitude, maxWalk: 14)
        if origins.isEmpty || dests.isEmpty { return [] }

        // For every station, the best way to ride each line from there to a station near the destination.
        var tails: [String: [String: Tail]] = [:]
        for (pi, p) in data.patterns.enumerated() {
            for j in 0..<p.parents.count {
                guard let walkEnd = dests[p.parents[j]] else { continue }
                let lastStop = j == p.stops.count - 1
                if !lastStop && !data.serves(route: p.route, stop: p.stops[j], clock: ck) { continue }
                for i in 0..<j {
                    if !data.serves(route: p.route, stop: p.stops[i], clock: ck) { continue }
                    let ride = p.offsets[j] - p.offsets[i]
                    let x = p.parents[i]
                    if ride <= 0 || x == p.parents[j] { continue }
                    if let cur = tails[x]?[p.route] {
                        let curTotal = cur.ride + cur.walkEnd
                        let total = ride + walkEnd
                        if curTotal < total - 0.01 { continue }
                        if abs(curTotal - total) <= 0.01 && data.patterns[cur.pattern].trips >= p.trips { continue }
                    }
                    tails[x, default: [:]][p.route] = Tail(pattern: pi, i: i, j: j, ride: ride, walkEnd: walkEnd)
                }
            }
        }

        var best: [String: Candidate] = [:]

        // One seat: walk to a station, ride, walk.
        for (o, walkStart) in origins {
            guard let byRoute = tails[o] else { continue }
            for (route, t) in byRoute {
                let leg = makeLeg(data, t.pattern, t.i, t.j)
                let wait = data.headway(route: route, stop: leg.fromStop, clock: ck) / 2
                let est = walkStart + platformMin + wait + t.ride + t.walkEnd
                let sig = base(route)
                if let cur = best[sig], cur.estimate <= est { continue }
                best[sig] = Candidate(walkStart: walkStart, legs: [leg], transferMin: 0,
                                      walkEnd: t.walkEnd, estimate: est, signature: sig)
            }
        }

        // One transfer: ride line A to a transfer station, change to line B.
        for (pi, p) in data.patterns.enumerated() {
            for i in 0..<p.parents.count {
                guard let walkStart = origins[p.parents[i]] else { continue }
                if !data.serves(route: p.route, stop: p.stops[i], clock: ck) { continue }
                let wait1 = data.headway(route: p.route, stop: p.stops[i], clock: ck) / 2
                for k in (i + 1)..<max(i + 1, p.parents.count) {
                    let ride1 = p.offsets[k] - p.offsets[i]
                    if ride1 <= 0 { continue }
                    let x = p.parents[k]
                    if k < p.stops.count - 1 && !data.serves(route: p.route, stop: p.stops[k], clock: ck) { continue }
                    var spots: [(String, Double)] = [(x, 3)]
                    for (other, secs) in data.transfers[x] ?? [] { spots.append((other, Double(secs) / 60)) }
                    for (spot, xfer) in spots {
                        guard let byRoute = tails[spot] else { continue }
                        for (route2, t) in byRoute where base(route2) != base(p.route) {
                            let leg2 = makeLeg(data, t.pattern, t.i, t.j)
                            let wait2 = data.headway(route: route2, stop: leg2.fromStop, clock: ck) / 2
                            let est = walkStart + platformMin + wait1 + ride1 + xfer + wait2 + t.ride + t.walkEnd
                            let sig = base(p.route) + ">" + base(route2)
                            if let cur = best[sig], cur.estimate <= est { continue }
                            best[sig] = Candidate(walkStart: walkStart, legs: [makeLeg(data, pi, i, k), leg2],
                                                  transferMin: xfer, walkEnd: t.walkEnd, estimate: est, signature: sig)
                        }
                    }
                }
            }
        }
        return best.values.sorted { $0.estimate < $1.estimate }
    }

    // MARK: - Timing

    private static func liveTimes(_ leg: LegPlan, _ live: [String: [LiveTrip]]) -> [(Double, Double)] {
        guard let trips = live[leg.route] else { return [] }
        var out: [(Double, Double)] = []
        for t in trips {
            guard let a = t.stops[leg.fromStop], let b = t.stops[leg.toStop], b.idx > a.idx else { continue }
            guard let dep = a.dep ?? a.arr, let arr = b.arr ?? b.dep, arr > dep else { continue }
            out.append((dep, arr))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    private static func chain(_ c: Candidate, board: Double, alight: Double,
                              seconds: [(Double, Double)], deadline: Double?, data: SubwayData) -> Itinerary {
        var legs = [TimedLeg(plan: c.legs[0], board: board, alight: alight, live: true)]
        var t = alight
        var allLive = true
        if c.legs.count > 1 {
            let leg2 = c.legs[1]
            let ready = t + c.transferMin * 60
            if let s = seconds.first(where: { $0.0 >= ready }) {
                legs.append(TimedLeg(plan: leg2, board: s.0, alight: s.1, live: true))
                t = s.1
            } else {
                let b = ready + data.headway(route: leg2.route, stop: leg2.fromStop, at: ready) / 2 * 60
                legs.append(TimedLeg(plan: leg2, board: b, alight: b + leg2.ride * 60, live: false))
                t = b + leg2.ride * 60
                allLive = false
            }
        }
        let arrive = t + c.walkEnd * 60
        return Itinerary(id: c.signature, walkStart: c.walkStart, legs: legs, transferMin: c.transferMin,
                         walkEnd: c.walkEnd, leave: board - (c.walkStart + platformMin) * 60, arrive: arrive,
                         late: deadline.map { arrive > $0 } ?? false, live: allLive)
    }

    /// Schedule estimate working back from the deadline. Leaves a full gap
    /// between trains as cushion, since we don't know the exact train yet.
    private static func backward(_ c: Candidate, deadline: Double, margin: Double, data: SubwayData) -> Itinerary {
        let arrive = deadline - margin * 60
        var t = arrive - c.walkEnd * 60
        var timed: [TimedLeg] = []
        for k in stride(from: c.legs.count - 1, through: 0, by: -1) {
            let leg = c.legs[k]
            let board = t - leg.ride * 60
            timed.insert(TimedLeg(plan: leg, board: board, alight: t, live: false), at: 0)
            t = board
            if k > 0 { t -= (c.transferMin + data.headway(route: leg.route, stop: leg.fromStop, at: board) / 2) * 60 }
        }
        let first = c.legs[0]
        let leave = t - (c.walkStart + platformMin + data.headway(route: first.route, stop: first.fromStop, at: t)) * 60
        return Itinerary(id: c.signature, walkStart: c.walkStart, legs: timed, transferMin: c.transferMin,
                         walkEnd: c.walkEnd, leave: leave, arrive: arrive, late: false, live: false)
    }

    /// Schedule estimate leaving right now.
    private static func forward(_ c: Candidate, now: Double, deadline: Double?, data: SubwayData) -> Itinerary {
        var t = now + (c.walkStart + platformMin) * 60
        var timed: [TimedLeg] = []
        for (k, leg) in c.legs.enumerated() {
            if k > 0 { t += c.transferMin * 60 }
            t += data.headway(route: leg.route, stop: leg.fromStop, at: t) / 2 * 60
            timed.append(TimedLeg(plan: leg, board: t, alight: t + leg.ride * 60, live: false))
            t += leg.ride * 60
        }
        let arrive = t + c.walkEnd * 60
        return Itinerary(id: c.signature, walkStart: c.walkStart, legs: timed, transferMin: c.transferMin,
                         walkEnd: c.walkEnd, leave: now, arrive: arrive,
                         late: deadline.map { arrive > $0 } ?? false, live: false)
    }

    private static func time(_ c: Candidate, live: [String: [LiveTrip]], now: Double,
                             deadline: Double?, margin: Double, data: SubwayData) -> Itinerary {
        let first = c.legs[0]
        let earliest = now + (c.walkStart + platformMin) * 60
        let firsts = liveTimes(first, live).filter { $0.0 >= earliest }
        let seconds = c.legs.count > 1 ? liveTimes(c.legs[1], live) : []
        let journeys = firsts.prefix(15).map {
            chain(c, board: $0.0, alight: $0.1, seconds: seconds, deadline: deadline, data: data)
        }

        guard let dl = deadline else {
            return journeys.min(by: { $0.arrive < $1.arrive }) ?? forward(c, now: now, deadline: nil, data: data)
        }
        let ok = journeys.filter { $0.arrive + margin * 60 <= dl }
        if let best = ok.last {
            // The deadline may be past the trains the live feed knows about yet.
            if let lastLive = journeys.last, lastLive.legs[0].board == best.legs[0].board {
                let est = backward(c, deadline: dl, margin: margin, data: data)
                let gap = data.headway(route: first.route, stop: first.fromStop, at: best.legs[0].board)
                if est.leave > best.leave + gap * 60 { return est }
            }
            return best
        }
        if let soonest = journeys.first { return soonest }   // every live train is too late: take the first
        let est = backward(c, deadline: dl, margin: margin, data: data)
        return est.leave >= now ? est : forward(c, now: now, deadline: dl, data: data)
    }
}
