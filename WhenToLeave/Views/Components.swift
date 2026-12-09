import SwiftUI

/// MTA line bullet: circle for local service, diamond for express (6X, 7X, FX).
struct RouteBullet: View {
    let route: String
    var size: CGFloat = 28

    var body: some View {
        let info = SubwayData.shared.route(route)
        ZStack {
            if info.isExpress {
                RoundedRectangle(cornerRadius: size * 0.1)
                    .fill(info.color)
                    .frame(width: size * 0.74, height: size * 0.74)
                    .rotationEffect(.degrees(45))
            } else {
                Circle().fill(info.color)
            }
            Text(info.short)
                .font(.system(size: size * 0.56, weight: .bold))
                .foregroundStyle(info.textColor)
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(width: size, height: size)
        .accessibilityLabel("\(info.short) train")
    }
}

/// Bullets for a whole trip, e.g. [Q] › [6].
struct RouteChain: View {
    let routes: [String]
    var size: CGFloat = 26

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(routes.enumerated()), id: \.offset) { item in
                if item.offset > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                RouteBullet(route: item.element, size: size)
            }
        }
    }
}

struct VLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return p
    }
}

enum Rail {
    case none
    case walk
    case ride(Color)
}

/// One step of the trip with the line drawn down the left side.
struct RailRow<Marker: View, Content: View>: View {
    let rail: Rail
    @ViewBuilder let marker: () -> Marker
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack(alignment: .top) {
                railView
                    .frame(maxHeight: .infinity)
                marker()
                    .padding(.top, 10)
            }
            .frame(width: 34)
            content()
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var railView: some View {
        switch rail {
        case .none:
            Color.clear.frame(width: 6)
        case .walk:
            VLine()
                .stroke(style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [0.5, 8]))
                .foregroundStyle(Color.secondary)
                .frame(width: 6)
        case .ride(let color):
            Rectangle().fill(color).frame(width: 8)
        }
    }
}

struct Dot: View {
    var filled = true
    var body: some View {
        Circle()
            .strokeBorder(Color.primary, lineWidth: 3)
            .background(Circle().fill(filled ? Color.primary : Color(.systemBackground)))
            .frame(width: 16, height: 16)
    }
}

struct LiveBadge: View {
    let live: Bool
    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(live ? Color(red: 0, green: 0.62, blue: 0.3) : Color.secondary)
                .frame(width: 7, height: 7)
            Text(live ? "Live" : "Schedule estimate")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}
