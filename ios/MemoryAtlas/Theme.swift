import SwiftUI

/// Night City, read slowly — the same palette and type as the Mac app (static/styles.css).
/// cyan = interactive · magenta = focus/selection · yellow = primary action.
enum Neon {
    static let cyan = Color(hex: 0x00F0FF)
    static let magenta = Color(hex: 0xFF2A6D)
    static let yellow = Color(hex: 0xFCEE0A)
    static let text = Color(hex: 0xE4F6FF)
    static let muted = Color(hex: 0x6F8597)
    static let faint = Color(hex: 0x3A4A5A)
    static let prose = Color(hex: 0xC2D0DB)
    static let plate = Color(red: 4 / 255, green: 6 / 255, blue: 12 / 255).opacity(0.94)
    static let hair = cyan.opacity(0.16)
    static let hairStrong = cyan.opacity(0.38)
    static let edge = Color(hex: 0x7D93BD)
    static let label = Color(hex: 0xA6BCCB)

    // Emil Kowalski's curves, as in the web app's tokens.
    static let easeOut = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.25)
    static let easeInOut = Animation.timingCurve(0.77, 0, 0.175, 1, duration: 0.25)
    static let drawer = Animation.timingCurve(0.32, 0.72, 0, 1, duration: 0.4)
}

enum Kind: String, CaseIterable, Identifiable, Codable {
    case memory, history, personal, rule, playbook, document, note
    var id: String { rawValue }

    var plural: String {
        switch self {
        case .memory: "Memories"; case .history: "History"; case .personal: "Personal notes"; case .rule: "Rules"
        case .playbook: "Playbooks"; case .document: "Documents"; case .note: "Notes"
        }
    }
    var single: String {
        switch self {
        case .memory: "Memory"; case .history: "History"; case .personal: "Personal note"; case .rule: "Rule"
        case .playbook: "Playbook"; case .document: "Document"; case .note: "Note"
        }
    }
    /// The vault folder this kind lives in (atlas.py `vault_kind`).
    var folder: String {
        switch self {
        case .memory: "Memories"; case .history: "History"; case .personal: "Personal"; case .rule: "Rules"
        case .playbook: "Playbooks"; case .document: "Documents"; case .note: "Notes"
        }
    }
    var color: Color { Color(hex: hex) }
    var hex: UInt32 {
        switch self {
        case .memory: 0x00F0FF; case .history: 0x7B61FF; case .personal: 0xFF2A6D; case .rule: 0xFCEE0A
        case .playbook: 0x39FF88; case .document: 0xFF9F1C; case .note: 0x8AA2B8
        }
    }
    /// Kinds a person writes; history and documents arrive from elsewhere.
    static let writable: [Kind] = [.memory, .personal, .rule, .playbook, .history, .note]

    static func from(folder name: String) -> Kind {
        ["memories": .memory, "personal": .personal, "rules": .rule, "playbooks": .playbook,
         "history": .history, "documents": .document, "notes": .note][name.lowercased()] ?? .note
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension Font {
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .custom(weight == .bold ? "Rajdhani-Bold" : weight == .medium ? "Rajdhani-Medium" : "Rajdhani-SemiBold", size: size)
    }
    static func mono(_ size: CGFloat) -> Font { .custom("ShareTechMono-Regular", size: size) }
    static func read(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(weight == .semibold ? "Switzer-Semibold" : weight == .medium ? "Switzer-Medium" : "Switzer-Regular", size: size)
    }
}

/// Four-point star with its sides pulled in toward the centre — the shape of every star and marker.
struct Sparkle: Shape {
    func path(in rect: CGRect) -> Path { Sparkle.path(center: CGPoint(x: rect.midX, y: rect.midY), radius: min(rect.width, rect.height) / 2) }

    static func path(center p: CGPoint, radius r: CGFloat) -> Path {
        let c = r * 0.26
        var path = Path()
        path.move(to: CGPoint(x: p.x, y: p.y - r))
        path.addQuadCurve(to: CGPoint(x: p.x + r, y: p.y), control: CGPoint(x: p.x + c, y: p.y - c))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y + r), control: CGPoint(x: p.x + c, y: p.y + c))
        path.addQuadCurve(to: CGPoint(x: p.x - r, y: p.y), control: CGPoint(x: p.x - c, y: p.y + c))
        path.addQuadCurve(to: CGPoint(x: p.x, y: p.y - r), control: CGPoint(x: p.x - c, y: p.y - c))
        path.closeSubpath()
        return path
    }
}

/// A glowing sparkle marker, as used beside kinds, links and results.
struct Spark: View {
    var color: Color
    var size: CGFloat = 9
    var body: some View {
        Sparkle().fill(color).frame(width: size, height: size).shadow(color: color, radius: 3)
    }
}

/// Corners cut instead of rounded — the web app's `clip-path` chamfer.
struct Chamfer: Shape {
    var cut: CGFloat = 8
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + cut, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - cut))
        p.addLine(to: CGPoint(x: r.maxX - cut, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + cut))
        p.closeSubpath()
        return p
    }
}

/// Small uppercase mono label used for section heads.
struct Eyebrow: View {
    var text: String
    var color: Color = Neon.muted
    var body: some View {
        Text(text.uppercased()).font(.mono(10)).tracking(1.4).foregroundStyle(color)
    }
}

/// Scale to 0.97 while pressed, on every tappable thing (the web app's `.press:active`).
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.timingCurve(0.23, 1, 0.32, 1, duration: 0.14), value: configuration.isPressed)
    }
}

/// The yellow primary button and its quieter cyan sibling.
struct NeonButton: View {
    var title: String
    var primary = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title.uppercased())
                .font(.display(13, .bold)).tracking(1.6)
                .foregroundStyle(primary ? Color(hex: 0x0A0A00) : Neon.cyan)
                .padding(.horizontal, 16).frame(height: 34)
                .background(primary ? Neon.yellow : Neon.cyan.opacity(0.08), in: Chamfer(cut: 7))
                .shadow(color: primary ? Neon.yellow.opacity(0.35) : .clear, radius: 10)
        }
        .buttonStyle(PressStyle())
    }
}

func ago(_ date: Date) -> String {
    let s = Date().timeIntervalSince(date)
    if s < 60 { return "just now" }
    if s < 3600 { return "\(Int(s / 60)) min ago" }
    if s < 86400 { return "\(Int(s / 3600)) h ago" }
    if s < 86400 * 7 { return "\(Int(s / 86400)) d ago" }
    return date.formatted(.dateTime.day().month(.abbreviated).year())
}
