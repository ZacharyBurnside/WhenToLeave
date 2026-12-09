import SwiftUI
import CoreLocation

struct PlanView: View {
    let place: Place

    @EnvironmentObject private var store: PlaceStore
    @EnvironmentObject private var location: LocationProvider

    @State private var result: PlanResult?
    @State private var note: String?
    @State private var mode: Mode = .now
    @State private var arriveBy = PlanView.defaultArrive()
    @State private var fromHome = false
    @State private var selectedID: String?
    @AppStorage("strictness") private var strictness = 3

    enum Mode: String, CaseIterable, Identifiable {
        case now = "Leave now"
        case by = "Arrive by"
        var id: String { rawValue }
    }

    private struct Headline {
        let leave: Double
        let routes: [String]
        let summary: String
    }

    static func defaultArrive() -> Date {
        let d = Date().addingTimeInterval(45 * 60)
        let minute = Calendar.current.component(.minute, from: d)
        return Calendar.current.date(byAdding: .minute, value: (15 - minute % 15) % 15, to: d) ?? d
    }

    private var taskKey: String {
        "\(mode.rawValue)|\(Int(arriveBy.timeIntervalSince1970 / 60))|\(strictness)|\(fromHome)|\(location.location != nil)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                controls
                content
            }
        }
        .background(Color(.systemBackground))
        .navigationTitle(place.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        store.home = place
                    } label: {
                        Label("Set as Home", systemImage: "house")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .task(id: taskKey) { await loop() }
        .refreshable { await refresh() }
        .onAppear { location.start() }
    }

    // MARK: - Hero

    private var hero: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            heroBody(now: ctx.date.timeIntervalSince1970)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 26)
        .background(Color.black)
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func heroBody(now: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let r = result, let h = headline(r) {
                Text(leadText(r))
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.7))
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.time(h.leave))
                        .font(.system(size: 92, weight: .heavy))
                        .monospacedDigit()
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Text(Fmt.suffix(h.leave))
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                countdown(h.leave - now)
                HStack(alignment: .center, spacing: 10) {
                    if !h.routes.isEmpty { RouteChain(routes: h.routes, size: 26) }
                    Text(h.summary)
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.92))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            } else if let note {
                Text(note)
                    .font(.title3.weight(.semibold))
                    .padding(.vertical, 24)
            } else {
                HStack(spacing: 12) {
                    ProgressView().tint(.white)
                    Text("Checking the trains…").font(.title3.weight(.semibold))
                }
                .padding(.vertical, 36)
            }
        }
    }

    private func countdown(_ seconds: Double) -> some View {
        let text: String
        let urgent: Bool
        if seconds > 90 {
            let m = Int((seconds / 60).rounded())
            text = m >= 60 ? "in \(m / 60) h \(m % 60) min" : "in \(m) min"
            urgent = false
        } else if seconds > -60 {
            text = "Go now"
            urgent = true
        } else {
            text = "Missed it, refreshing"
            urgent = true
        }
        return Text(text)
            .font(.headline)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(urgent ? Color(red: 1, green: 0.42, blue: 0.37) : Color.white))
            .foregroundStyle(.black)
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("When", selection: $mode) {
                ForEach(Mode.allCases) { m in
                    Text(m.rawValue).tag(m)
                }
            }
            .pickerStyle(.segmented)

            if mode == .by {
                DatePicker("Arrive by", selection: $arriveBy, displayedComponents: .hourAndMinute)
                    .font(.body.weight(.medium))
            }

            HStack {
                Text("From").font(.body.weight(.medium))
                Spacer()
                Picker("From", selection: $fromHome) {
                    Text("My location").tag(false)
                    if store.home != nil {
                        Text("Home").tag(true)
                    }
                }
                .pickerStyle(.menu)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("How much do you hate being late?")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Picker("Cushion", selection: $strictness) {
                    Text("A little").tag(1)
                    Text("On time").tag(3)
                    Text("Never late").tag(5)
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(20)
    }

    // MARK: - Results

    @ViewBuilder
    private var content: some View {
        if let r = result {
            Divider()
            if walkWins(r) {
                walkJourney(r)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            } else if let it = current(r) {
                journey(it, r)
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            otherOptions(r)
            alertsView(r)
            footer(r)
        }
    }

    private func journey(_ it: Itinerary, _ r: PlanResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RailRow(rail: .walk, marker: { Dot(filled: false) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Leave \(Fmt.full(it.leave))").font(.headline)
                    Text("Walk \(Fmt.mins(it.walkStart)) to \(name(it.legs[0].plan.fromStation))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(Array(it.legs.enumerated()), id: \.offset) { item in
                let leg = item.element
                if item.offset > 0 {
                    RailRow(rail: .walk, marker: { Dot(filled: false) }) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(transferTitle(from: it.legs[item.offset - 1].plan, to: leg.plan))
                                .font(.headline)
                            Text("Allow \(Fmt.mins(it.transferMin)) to change trains")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                RailRow(rail: .ride(SubwayData.shared.route(leg.plan.route).color),
                        marker: { RouteBullet(route: leg.plan.route, size: 34) }) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(SubwayData.shared.route(leg.plan.route).short) toward \(leg.plan.headsign)")
                            .font(.headline)
                        Text("Board at \(name(leg.plan.fromStation)), \(Fmt.time(leg.board))")
                            .font(.subheadline)
                        Text("\(leg.plan.stops) \(leg.plan.stops == 1 ? "stop" : "stops") · \(Fmt.mins((leg.alight - leg.board) / 60))")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        LiveBadge(live: leg.live)
                    }
                    .padding(.vertical, 6)
                }
            }
            if let last = it.legs.last {
                RailRow(rail: .walk, marker: { Dot(filled: false) }) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Get off at \(name(last.plan.toStation)), \(Fmt.time(last.alight))").font(.headline)
                        Text("Walk \(Fmt.mins(it.walkEnd)) to \(place.name)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            RailRow(rail: .none, marker: { Dot(filled: true) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Arrive \(Fmt.full(it.arrive))").font(.headline)
                    status(it, r)
                }
            }
        }
    }

    private func walkJourney(_ r: PlanResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RailRow(rail: .walk, marker: { Dot(filled: false) }) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Leave \(Fmt.full(r.walk.leave))").font(.headline)
                    Text("Walk \(Fmt.mins(r.walk.minutes)) to \(place.name)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            RailRow(rail: .none, marker: { Dot(filled: true) }) {
                Text("Arrive \(Fmt.full(r.walk.arrive))").font(.headline)
            }
        }
    }

    @ViewBuilder
    private func otherOptions(_ r: PlanResult) -> some View {
        let shownID = walkWins(r) ? nil : current(r)?.id
        let others = r.options.filter { $0.id != shownID }
        VStack(alignment: .leading, spacing: 0) {
            Text("Other ways")
                .font(.title3.weight(.bold))
                .padding(.top, 26)
                .padding(.bottom, 4)
            ForEach(others) { it in
                Button {
                    selectedID = it.id
                } label: {
                    optionRow(it, r)
                }
                .buttonStyle(.plain)
                Divider()
            }
            if !walkWins(r) {
                HStack(spacing: 12) {
                    Image(systemName: "figure.walk")
                        .font(.system(size: 20, weight: .semibold))
                        .frame(width: 26, height: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Walk the whole way").font(.subheadline.weight(.semibold))
                        Text(Fmt.mins(r.walk.minutes) + " on foot").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Fmt.time(r.walk.leave)).font(.title3.weight(.heavy)).monospacedDigit()
                        Text("arrive \(Fmt.time(r.walk.arrive))").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .padding(.horizontal, 20)
    }

    private func optionRow(_ it: Itinerary, _ r: PlanResult) -> some View {
        HStack(alignment: .center, spacing: 12) {
            RouteChain(routes: it.legs.map { $0.plan.route }, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(viaText(it))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(breakdown(it))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.time(it.leave))
                    .font(.title3.weight(.heavy))
                    .monospacedDigit()
                status(it, r).font(.caption)
            }
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func alertsView(_ r: PlanResult) -> some View {
        if !r.alerts.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Service alerts")
                    .font(.title3.weight(.bold))
                    .padding(.top, 26)
                    .padding(.bottom, 4)
                ForEach(r.alerts) { a in
                    HStack(alignment: .top, spacing: 12) {
                        HStack(spacing: 3) {
                            ForEach(a.routes, id: \.self) { RouteBullet(route: $0, size: 22) }
                        }
                        Text(a.text)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 10)
                    Divider()
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func footer(_ r: PlanResult) -> some View {
        let live = r.feedAge != nil
            ? "Live MTA data, \(Int(r.feedAge ?? 0)) seconds old."
            : "Couldn't reach the MTA's live feed, so these are schedule estimates."
        return Text("\(live) Leave times include \(Int(r.margin)) min of cushion and \(Int(Planner.platformMin)) min to get down to the platform. Pull down to refresh.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(20)
            .padding(.bottom, 20)
    }

    // MARK: - Helpers

    private func name(_ station: String) -> String { SubwayData.shared.stationName(station) }

    private func current(_ r: PlanResult) -> Itinerary? {
        r.options.first { $0.id == selectedID } ?? r.options.first
    }

    private func walkWins(_ r: PlanResult) -> Bool {
        guard let best = r.options.first else { return true }
        if r.deadline != nil { return r.walk.leave >= best.leave }
        return r.walk.arrive <= best.arrive
    }

    private func headline(_ r: PlanResult) -> Headline? {
        if walkWins(r) {
            return Headline(leave: r.walk.leave, routes: [],
                            summary: "Walk it. \(Fmt.mins(r.walk.minutes)), quicker than any train from here.")
        }
        guard let it = current(r), let first = it.legs.first else { return nil }
        let routes = it.legs.map { $0.plan.route }
        return Headline(leave: it.leave, routes: routes,
                        summary: "From \(name(first.plan.fromStation)) at \(Fmt.time(first.board)). Arrive \(Fmt.time(it.arrive)).")
    }

    private func leadText(_ r: PlanResult) -> String {
        if let dl = r.deadline { return "To be at \(place.name) by \(Fmt.full(dl)), leave at" }
        return "Leave for \(place.name) at"
    }

    private func transferTitle(from a: LegPlan, to b: LegPlan) -> String {
        if a.toStation == b.fromStation { return "Change at \(name(a.toStation))" }
        return "Change at \(name(a.toStation)) to \(name(b.fromStation))"
    }

    private func viaText(_ it: Itinerary) -> String {
        guard let first = it.legs.first, let last = it.legs.last else { return "" }
        return "\(name(first.plan.fromStation)) to \(name(last.plan.toStation))"
    }

    private func breakdown(_ it: Itinerary) -> String {
        let ride = it.legs.reduce(0.0) { $0 + ($1.alight - $1.board) / 60 }
        var parts = ["Walk \(Int(it.walkStart.rounded()))", "ride \(Int(ride.rounded()))"]
        if it.legs.count > 1 { parts.append("1 change") }
        parts.append("walk \(Int(it.walkEnd.rounded()))")
        return parts.joined(separator: " · ") + (it.live ? "" : " · estimate")
    }

    @ViewBuilder
    private func status(_ it: Itinerary, _ r: PlanResult) -> some View {
        if let dl = r.deadline {
            if it.late {
                Text("\(Fmt.mins((it.arrive - dl) / 60)) late")
                    .foregroundStyle(Color(red: 0.84, green: 0.13, blue: 0.1))
                    .fontWeight(.semibold)
            } else if (dl - it.arrive) / 60 < r.margin {
                Text("Cutting it close")
                    .foregroundStyle(Color.orange)
                    .fontWeight(.semibold)
            } else {
                Text("\(Fmt.mins((dl - it.arrive) / 60)) to spare")
                    .foregroundStyle(.secondary)
            }
        } else {
            Text("arrive \(Fmt.time(it.arrive))")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Data

    private var origin: CLLocationCoordinate2D? {
        if fromHome, let home = store.home { return home.coordinate }
        return location.location?.coordinate
    }

    private func deadline() -> Double? {
        guard mode == .by else { return nil }
        let cal = Calendar.current
        let parts = cal.dateComponents([.hour, .minute], from: arriveBy)
        var d = cal.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: Date()) ?? arriveBy
        if d.timeIntervalSinceNow < -60 { d = d.addingTimeInterval(86_400) }
        return d.timeIntervalSince1970
    }

    @MainActor
    private func refresh() async {
        guard let from = origin else {
            if location.status == .denied || location.status == .restricted {
                note = store.home == nil
                    ? "Location is off. Turn it on in Settings, or set a Home."
                    : "Location is off. Switch From to Home."
            } else {
                note = "Finding your location…"
            }
            return
        }
        let r = await Planner.plan(from: from, to: place.coordinate, deadline: deadline(), margin: Double(strictness))
        result = r
        note = nil
        if let id = selectedID, !r.options.contains(where: { $0.id == id }) { selectedID = nil }
    }

    @MainActor
    private func loop() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(nanoseconds: 30_000_000_000)
        }
    }
}
