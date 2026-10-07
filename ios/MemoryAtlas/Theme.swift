import SwiftUI

/// Quiet graphite: near-black, one soft accent, type and space instead of lines. Same tokens as the Mac app (static/styles.css).
enum Ink {
    static let accent = Color(hex: 0x8AB4FF)
    /// Warnings and the selected star.
    static let hot = Color(hex: 0xFF6B81)
    static let text = Color(hex: 0xF2F2F4)
    static let muted = Color(hex: 0x8E8E96)
    static let faint = Color(hex: 0x5A5A62)
    static let prose = Color(hex: 0xD4D4D8)
    /// The one surface: search, fields, chips.
    static let plate = Color(hex: 0x161618).opacity(0.94)
    static let raised = Color(hex: 0x26262A)
    static let edge = Color(hex: 0x5A6378)
    static let label = Color(hex: 0xA1A1AA)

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
        case .memory: 0x8AB4FF; case .history: 0xB4A0F0; case .personal: 0xF2A0B5; case .rule: 0xE6D08A
        case .playbook: 0x8ED8B0; case .document: 0xF0B07A; case .note: 0xA1A1AA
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
    /// One family, Switzer. `display` and `mono` are the old names, kept so call sites read the same.
    static func read(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom(weight == .semibold || weight == .bold ? "Switzer-Semibold" : weight == .medium ? "Switzer-Medium" : "Switzer-Regular", size: size)
    }
    static func display(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font { read(size, weight) }
    static func mono(_ size: CGFloat) -> Font { read(size) }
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

/// A small dot in a kind's colour, beside kinds and results.
struct Spark: View {
    var color: Color
    var size: CGFloat = 9
    var body: some View {
        Circle().fill(color).frame(width: size * 0.7, height: size * 0.7)
    }
}

/// Small section label.
struct Eyebrow: View {
    var text: String
    var color: Color = Ink.muted
    var body: some View {
        Text(text).font(.read(13, .medium)).foregroundStyle(color)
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

/// A sideways swipe: the page follows the finger, and a long or quick enough swipe runs that side's action.
/// A side with nowhere to go only gives a little, so the swipe still feels answered.
struct Swipe: ViewModifier {
    var left: (() -> Void)?
    var right: (() -> Void)?
    /// How far the page moves per point of finger: 1 for going back, less when the swipe changes tabs.
    var follow: CGFloat = 1
    @State private var dx: CGFloat = 0
    /// While a swipe runs the page's buttons are off, so lifting the finger over a card doesn't open it.
    @State private var swiping = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .disabled(swiping)
            .offset(x: reduceMotion ? 0 : dx)
            .gesture(SidePan(
                changed: { t in swiping = true; dx = (t > 0 ? right : left) == nil ? t / 8 : t * follow },
                ended: { t, v in
                    // Far enough or flicked; flicking back the other way cancels.
                    let heading = abs(v) > 200 ? v : t
                    let action = (abs(t) > 80 || abs(v) > 600) && heading * t > 0 ? (t > 0 ? right : left) : nil
                    if action != nil { haptic(.selection) }
                    withAnimation(Ink.easeOut) { dx = 0; action?() }
                    // After the lift has reached the buttons, not before.
                    Task { swiping = false }
                }))
    }
}

/// A UIKit pan that only starts when the finger moves sideways, so pages still scroll up and down.
/// Once it starts it cancels the touch underneath: a swipe across a card never opens it.
struct SidePan: UIGestureRecognizerRepresentable {
    var changed: (CGFloat) -> Void
    var ended: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let t = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: changed(t)
        case .ended: ended(t, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.5
        }
        // Alongside the scroll view and the sheet's own drag, which only ever move up and down.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

extension View {
    func swipe(left: (() -> Void)? = nil, right: (() -> Void)? = nil, follow: CGFloat = 1) -> some View {
        modifier(Swipe(left: left, right: right, follow: follow))
    }
}

/// A plain text button: the accent for the main action, grey for the rest.
struct TextButton: View {
    var title: String
    var primary = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.read(16, primary ? .semibold : .regular))
                .foregroundStyle(primary ? Ink.accent : Ink.muted)
                .padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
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

/// Each collection's own colour, so its constellation on the map and its card in the Library match.
/// By place in the sorted names; the same list is in static/app.js `COLL`.
private let collectionHues: [UInt32] = [0xFFC27A, 0x7FE0C8, 0xC7A6FF, 0x9FD8FF, 0xF5E27A, 0xFF8A65, 0xA8E67A, 0xFF9FD0]
func collectionColor(_ name: String, in names: [String]) -> Color {
    Color(hex: collectionHues[(names.firstIndex(of: name) ?? 0) % collectionHues.count])
}
