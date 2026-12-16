import SwiftUI

extension Color {
    init(hex: String) {
        let c = LineText.rgb(hex)
        self.init(red: c.r, green: c.g, blue: c.b)
    }

    static let onTime = Color("OnTime")
    static let late = Color("Late")
}

/// Linienschild in der Farbe der Linie.
struct LineBadge: View {
    var name: String
    var mode: TransitMode
    var colorHex: String
    var textHex: String?
    var compact = false

    init(name: String, mode: TransitMode, colorHex: String, textHex: String?, compact: Bool = false) {
        self.name = name
        self.mode = mode
        self.colorHex = colorHex
        self.textHex = textHex
        self.compact = compact
    }

    init(_ leg: Leg, compact: Bool = false) {
        self.init(name: leg.lineName, mode: leg.transitMode, colorHex: leg.colorHex,
                  textHex: leg.textHex, compact: compact)
    }

    init(_ time: StopTime, compact: Bool = false) {
        self.init(name: time.lineName, mode: time.transitMode, colorHex: time.colorHex,
                  textHex: time.textHex, compact: compact)
    }

    init(_ snap: TripSnapshot, compact: Bool = false) {
        self.init(name: snap.line, mode: snap.mode, colorHex: snap.colorHex,
                  textHex: snap.textHex, compact: compact)
    }

    var body: some View {
        HStack(spacing: 4) {
            if !compact {
                Image(systemName: mode.symbol)
                    .font(.caption2.weight(.semibold))
            }
            Text(name)
                .font(compact ? .caption.weight(.bold) : .subheadline.weight(.bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(Color(hex: LineText.readableText(textHex, on: colorHex)))
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 4)
        .background(Color(hex: colorHex), in: RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Linie \(name)"))
    }
}

/// „+4“ in Rot, „pünktlich“ in Grün, ohne Echtzeitdaten nichts.
struct DelayLabel: View {
    var minutes: Int
    var live: Bool
    var cancelled = false

    var body: some View {
        if cancelled {
            Text("fällt aus").foregroundStyle(Color.late)
        } else if live {
            if minutes == 0 {
                Text("pünktlich").foregroundStyle(Color.onTime)
            } else {
                Text(minutes > 0 ? "+\(minutes) min" : "\(minutes) min")
                    .foregroundStyle(minutes > 0 ? Color.late : Color.onTime)
            }
        }
    }
}
