import SwiftUI
import UIKit

/// The constellation sky: a small force simulation and a camera. A port of the web app's canvas (static/app.js),
/// kept in a plain class so the 60 fps loop never goes through SwiftUI's diffing.
@Observable
final class Sky {
    struct Star {
        let id: String
        var title: String
        var kind: Kind
        var collection: String?
        var x = 0.0, y = 0.0, vx = 0.0, vy = 0.0
        var r = 3.0, deg = 0, nb = 0
        var vis = 0.0, f = 1.0, grow = 1.0, la = 0.0
        var ripple = -10.0
    }
    struct Cam { var x = 0.0, y = 0.0, k = 0.9 }
    struct Tween { var from: Cam; var to: Cam; var start: Double; var dur: Double }

    /// Set while something is moving; the view pauses its frame loop when it goes false.
    private(set) var animating = true

    @ObservationIgnored var stars: [Star] = []
    @ObservationIgnored var edges: [(Int, Int)] = []
    @ObservationIgnored var index: [String: Int] = [:]
    @ObservationIgnored var cam = Cam()
    @ObservationIgnored var alpha = 1.0
    @ObservationIgnored var tween: Tween?
    @ObservationIgnored var vel: CGVector?
    @ObservationIgnored var autoFit = true
    @ObservationIgnored var size = CGSize(width: 390, height: 844)
    /// Screen edges covered by bars and sheets, so fitting and focusing aim at what is actually visible.
    @ObservationIgnored var insets = EdgeInsets(top: 110, leading: 16, bottom: 90, trailing: 16)
    @ObservationIgnored var selected: Int?
    @ObservationIgnored var spot: Int?
    @ObservationIgnored var match: Set<Int>?
    /// Types switched off in the filter: their stars fade out, can't be tapped, and fitting ignores them.
    @ObservationIgnored var hidden: Set<Kind> = []
    @ObservationIgnored private var anchors: [Kind: CGPoint] = [:]
    /// Where each collection of personal notes gathers: a small ring around the personal constellation.
    @ObservationIgnored private var collections: [String: CGPoint] = [:]
    @ObservationIgnored private var names: [String] = []
    @ObservationIgnored private var last = 0.0
    @ObservationIgnored private let background: [(x: Double, y: Double, z: Double, s: Double, p: Double)] =
        (0..<140).map { _ in (.random(in: -1...1), .random(in: -1...1), pow(.random(in: 0...1), 2), .random(in: 0.2...1.3), .random(in: 0...6.28)) }
    /// Read live, so switching Reduce Motion on takes effect without relaunching.
    var reduced: Bool { UIAccessibility.isReduceMotionEnabled }

    // MARK: Graph

    func setGraph(_ notes: [Note], links: [String: Set<String>]) {
        let old = Dictionary(stars.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let counts = Dictionary(grouping: notes, by: \.kind).mapValues(\.count)
        let kinds = counts.keys.sorted { counts[$0]! > counts[$1]! }
        anchors = [:]
        // Constellations sit on an ellipse shaped like the screen, so a portrait phone gets a tall sky.
        let tall = size.height > size.width, rx = tall ? 190.0 : 300, ry = tall ? 340.0 : 260
        for (i, k) in kinds.enumerated() {
            if i == 0 { anchors[k] = .zero; continue }
            let a = Double(i - 1) / Double(max(kinds.count - 1, 1)) * .pi * 2 - .pi / 2
            anchors[k] = CGPoint(x: cos(a) * rx, y: sin(a) * ry)
        }
        names = Set(notes.compactMap { $0.kind == .personal ? $0.collection : nil }).sorted()
        let mid = anchors[.personal] ?? .zero, ring = 80 + Double(names.count) * 22
        collections = Dictionary(uniqueKeysWithValues: names.enumerated().map { i, c in
            let a = Double(i) / Double(names.count) * .pi * 2
            return (c, CGPoint(x: mid.x + cos(a) * ring, y: mid.y + sin(a) * ring))
        })
        let shape = "\(stars.count):\(edges.count)"
        var fresh = Set<String>()
        stars = notes.map { n in
            if var s = old[n.id] { s.title = n.title; s.kind = n.kind; s.collection = n.collection; return s }
            fresh.insert(n.id)
            return Star(id: n.id, title: n.title, kind: n.kind, collection: n.collection)
        }
        index = Dictionary(stars.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        var pairs = Set<[Int]>()
        for (s, targets) in links { for t in targets { if let a = index[s], let b = index[t], a != b { pairs.insert([min(a, b), max(a, b)]) } } }
        edges = pairs.map { ($0[0], $0[1]) }
        for i in stars.indices { stars[i].deg = 0; stars[i].nb = 0 }
        for (a, b) in edges { stars[a].deg += 1; stars[b].deg += 1; stars[a].nb += 1; stars[b].nb += 1 }
        for i in stars.indices {
            // Your own notes are the brighter stars.
            stars[i].r = 3 + sqrt(Double(stars[i].deg)) * 1.7 + (stars[i].kind == .personal ? 2.2 : 0)
            guard fresh.contains(stars[i].id) else { continue }
            // A new star appears beside a star it links to, or at its constellation's anchor.
            let near = edges.first { ($0.0 == i && !fresh.contains(stars[$0.1].id)) || ($0.1 == i && !fresh.contains(stars[$0.0].id)) }
            let src = near.map { $0.0 == i ? stars[$0.1] : stars[$0.0] }
            let p = src.map { CGPoint(x: $0.x, y: $0.y) } ?? home(stars[i])
            stars[i].x = p.x + .random(in: -7...7); stars[i].y = p.y + .random(in: -7...7)
        }
        if !fresh.isEmpty || "\(stars.count):\(edges.count)" != shape { alpha = max(alpha, 0.6) }
        if reduced { for _ in 0..<320 { tick() }; if let f = fitTarget() { cam = f } }
        if let sel = selected, sel >= stars.count { selected = nil }
        wake()
    }

    private func home(_ s: Star) -> CGPoint {
        (s.kind == .personal ? s.collection.flatMap { collections[$0] } : nil) ?? anchors[s.kind] ?? .zero
    }

    /// The lines of a minimum spanning tree through these points (Prim's), as index pairs.
    static func tree(_ points: [CGPoint]) -> [(Int, Int)] {
        guard points.count > 1 else { return [] }
        var inTree = [true] + Array(repeating: false, count: points.count - 1), out: [(Int, Int)] = []
        var best = points.map { hypot($0.x - points[0].x, $0.y - points[0].y) }, from = Array(repeating: 0, count: points.count)
        for _ in 1..<points.count {
            guard let j = points.indices.filter({ !inTree[$0] }).min(by: { best[$0] < best[$1] }) else { break }
            inTree[j] = true; out.append((from[j], j))
            for i in points.indices where !inTree[i] {
                let d = hypot(points[i].x - points[j].x, points[i].y - points[j].y)
                if d < best[i] { best[i] = d; from[i] = j }
            }
        }
        return out
    }

    /// Visible personal stars, by collection.
    private var constellations: [String: [Int]] {
        Dictionary(grouping: stars.indices.filter { stars[$0].kind == .personal && stars[$0].collection != nil && stars[$0].vis > 0.01 }) { stars[$0].collection! }
    }

    private func tick() {
        let a = alpha, n = stars.count
        for i in 0..<n {
            for j in (i + 1)..<max(n, i + 1) {
                var dx = stars[i].x - stars[j].x, dy = stars[i].y - stars[j].y
                let d2 = max(dx * dx + dy * dy, 0.01)
                if d2 > 250_000 { continue }
                let d = sqrt(d2), minD = stars[i].r + stars[j].r + 10
                var f = -200 * a / d2
                if d < minD { f -= (minD - d) / d * 0.5 }
                dx *= f; dy *= f
                stars[i].vx -= dx; stars[i].vy -= dy; stars[j].vx += dx; stars[j].vy += dy
            }
        }
        for (ia, ib) in edges {
            let dx = stars[ib].x - stars[ia].x, dy = stars[ib].y - stars[ia].y, d = max(hypot(dx, dy), 1)
            let s = (d - 70) / d * a * 0.5 / Double(min(stars[ia].deg, stars[ib].deg))
            stars[ia].vx += dx * s; stars[ia].vy += dy * s; stars[ib].vx -= dx * s; stars[ib].vy -= dy * s
        }
        for i in stars.indices {
            // Notes in a collection hold to it harder, so each one reads as its own cluster.
            let grouped = stars[i].kind == .personal && stars[i].collection != nil
            let anchor = home(stars[i]), pull = grouped ? (stars[i].deg > 2 ? 0.03 : 0.08) : stars[i].deg > 2 ? 0.008 : 0.05
            stars[i].vx += (anchor.x - stars[i].x) * pull * a; stars[i].vy += (anchor.y - stars[i].y) * pull * a
            stars[i].vx *= 0.6; stars[i].vy *= 0.6
            stars[i].x += stars[i].vx; stars[i].y += stars[i].vy
        }
        alpha += (0 - alpha) * 0.0228
    }

    // MARK: Camera

    func wake() { if !animating { animating = true } }

    func toScreen(_ x: Double, _ y: Double) -> CGPoint {
        CGPoint(x: (x - cam.x) * cam.k + size.width / 2, y: (y - cam.y) * cam.k + size.height / 2)
    }
    func toWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - size.width / 2) / cam.k + cam.x, y: (p.y - size.height / 2) / cam.k + cam.y)
    }

    private var area: CGRect {
        CGRect(x: insets.leading, y: insets.top, width: size.width - insets.leading - insets.trailing, height: size.height - insets.top - insets.bottom)
    }

    func fitTarget(_ subset: [Int]? = nil) -> Cam? {
        let ids = subset ?? stars.indices.filter { !hidden.contains(stars[$0].kind) }
        guard !ids.isEmpty else { return nil }
        let xs = ids.map { stars[$0].x }, ys = ids.map { stars[$0].y }
        let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!, A = area
        let k = min(max(min(A.width / (x1 - x0 + 80), A.height / (y1 - y0 + 80)), 0.25), 1.6)
        return Cam(x: (x0 + x1) / 2 - (A.midX - size.width / 2) / k, y: (y0 + y1) / 2 - (A.midY - size.height / 2) / k, k: k)
    }

    func fly(to target: Cam, duration: Double = 0.5) {
        vel = nil; autoFit = false
        if reduced { cam = target; wake(); return }
        tween = Tween(from: cam, to: target, start: CACurrentMediaTime(), dur: duration)
        wake()
    }

    func fit() { if let f = fitTarget() { fly(to: f) } }
    func fit(_ ids: Set<Int>) { if let f = fitTarget(Array(ids)) { fly(to: f, duration: 0.4) } }

    func focus(_ i: Int) {
        let A = area, k = max(cam.k, 1.5)
        fly(to: Cam(x: stars[i].x - (A.midX - size.width / 2) / k, y: stars[i].y - (A.midY - size.height / 2) / k, k: k))
    }

    func zoom(by factor: Double, at p: CGPoint) {
        let w = toWorld(p), k = min(max(cam.k * factor, 0.25), 4)
        cam = Cam(x: w.x - (p.x - size.width / 2) / k, y: w.y - (p.y - size.height / 2) / k, k: k)
        tween = nil; vel = nil; autoFit = false; wake()
    }

    func pan(by d: CGSize) {
        cam.x -= d.width / cam.k; cam.y -= d.height / cam.k
        tween = nil; vel = nil; autoFit = false; wake()
    }

    func fling(_ v: CGSize) {
        guard !reduced else { return }
        vel = CGVector(dx: v.width / 1000, dy: v.height / 1000); wake()
    }

    /// The star under a finger: generous, since fingers are not cursors.
    func hit(_ p: CGPoint) -> Int? {
        let w = toWorld(p)
        var best: Int?, bestD = Double.infinity
        for (i, s) in stars.enumerated() where s.vis > 0.5 {
            let d = hypot(s.x - w.x, s.y - w.y) * cam.k
            if d < max(s.r * s.grow * cam.k + 10, 22), d < bestD { best = i; bestD = d }
        }
        return best
    }

    func ripple(_ i: Int) { stars[i].ripple = CACurrentMediaTime(); wake() }

    // MARK: Frame

    private static func bezier(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> (Double) -> Double {
        { t in
            func f(_ s: Double, _ a: Double, _ b: Double) -> Double { 3 * a * s * pow(1 - s, 2) + 3 * b * s * s * (1 - s) + s * s * s }
            var lo = 0.0, hi = 1.0
            for _ in 0..<22 { let m = (lo + hi) / 2; if f(m, x1, x2) < t { lo = m } else { hi = m } }
            return f((lo + hi) / 2, y1, y2)
        }
    }
    private static let easeInOut = bezier(0.77, 0, 0.175, 1)
    private static let easeOut = bezier(0.23, 1, 0.32, 1)

    private func approach(_ v: Double, _ target: Double, _ dt: Double, _ ms: Double, _ busy: inout Bool) -> Double {
        let n = v + (target - v) * (1 - exp(-dt / ms))
        if abs(n - target) > 0.003 { busy = true; return n }
        return target
    }

    func draw(_ ctx: inout GraphicsContext, size: CGSize, time t: Double) {
        self.size = size
        let dt = min(64, last == 0 ? 16 : (t - last) * 1000); last = t
        var busy = false
        if alpha > 0.004 { tick(); busy = true }

        // Camera: a tween, a fling, or easing toward the fit while the sky settles.
        if let T = tween {
            let p = min(max((t - T.start) / T.dur, 0), 1), e = Sky.easeInOut(p)
            cam.x = T.from.x + (T.to.x - T.from.x) * e; cam.y = T.from.y + (T.to.y - T.from.y) * e
            cam.k = exp(log(T.from.k) + (log(T.to.k) - log(T.from.k)) * e)
            if p < 1 { busy = true } else { tween = nil }
        } else if let v = vel {
            cam.x -= v.dx * dt / cam.k; cam.y -= v.dy * dt / cam.k
            let fr = pow(0.994, dt), nv = CGVector(dx: v.dx * fr, dy: v.dy * fr)
            if hypot(nv.dx, nv.dy) < 0.01 { vel = nil } else { vel = nv; busy = true }
        } else if autoFit, alpha > 0.03, let f = fitTarget() {
            cam.x += (f.x - cam.x) * 0.06; cam.y += (f.y - cam.y) * 0.06; cam.k += (f.k - cam.k) * 0.06; busy = true
        }

        let focus = focusSet(), k = cam.k
        let lead = selected ?? spot
        for i in stars.indices {
            stars[i].vis = approach(stars[i].vis, hidden.contains(stars[i].kind) ? 0 : 1, dt, 120, &busy)
            stars[i].f = approach(stars[i].f, focus == nil || focus!.contains(i) ? 1 : 0.14, dt, 90, &busy)
            stars[i].grow = approach(stars[i].grow, i == selected || i == spot ? 1.45 : 1, dt, 70, &busy)
        }

        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
        drawNebulae(&ctx)
        for s in background {
            let w = size.width * 1.2, h = size.height * 1.2
            let px = ((s.x * size.width * 0.6 - cam.x * s.z * 0.25).truncatingRemainder(dividingBy: w) + w * 1.5).truncatingRemainder(dividingBy: w) - size.width * 0.1
            let py = ((s.y * size.height * 0.6 - cam.y * s.z * 0.25).truncatingRemainder(dividingBy: h) + h * 1.5).truncatingRemainder(dividingBy: h) - size.height * 0.1
            ctx.opacity = 0.1 + 0.4 * s.z * (reduced ? 1 : 0.75 + 0.25 * sin(t * 0.6 + s.p))
            ctx.fill(Path(CGRect(x: px, y: py, width: s.s, height: s.s)), with: .color(s.p < 1 ? Ink.hot : Color(hex: 0x9FEFFF)))
        }
        ctx.opacity = 1

        // Links: faint, except the ones touching the star in focus, which carry a travelling spark.
        for (a, b) in edges {
            let v = min(stars[a].vis, stars[b].vis)
            guard v > 0.01 else { continue }
            let hot = lead != nil && (a == lead || b == lead)
            let pa = toScreen(stars[a].x, stars[a].y), pb = toScreen(stars[b].x, stars[b].y)
            var line = Path(); line.move(to: pa); line.addLine(to: pb)
            ctx.opacity = v * (hot ? 0.75 : focus != nil ? 0.05 : 0.16)
            ctx.stroke(line, with: .color(hot ? stars[lead!].kind.color : Ink.edge), style: StrokeStyle(lineWidth: (hot ? 1.3 : 0.8) * sqrt(k), lineCap: .round))
            if hot, !reduced {
                let from = a == lead ? pa : pb, to = a == lead ? pb : pa
                let p = (t * 0.45 + Double((stars[a].deg * 7 + stars[b].deg * 3) % 10) / 10).truncatingRemainder(dividingBy: 1)
                ctx.opacity = v * sin(p * .pi)
                let q = CGPoint(x: from.x + (to.x - from.x) * p, y: from.y + (to.y - from.y) * p)
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 1.6 * sqrt(k), y: q.y - 1.6 * sqrt(k), width: 3.2 * sqrt(k), height: 3.2 * sqrt(k))), with: .color(.white))
            }
        }

        // Each collection is drawn as a constellation in its own colour: lines joining its nearest stars (a minimum
        // spanning tree, so no line crosses the cluster), a ring on each member, and its name and size above. The one
        // holding the star in focus lights up and sparks run along its lines.
        let groups = constellations
        for (name, ids) in groups {
            let v = ids.map { stars[$0].vis }.min() ?? 0, hot = lead.map(ids.contains) ?? false, c = collectionColor(name, in: names)
            let points = ids.map { toScreen(stars[$0].x, stars[$0].y) }
            let base = v * (hot ? 0.9 : focus != nil ? 0.08 : 0.5)
            for (a, b) in Sky.tree(points) {
                var line = Path(); line.move(to: points[a]); line.addLine(to: points[b])
                ctx.opacity = base
                ctx.stroke(line, with: .color(c), style: StrokeStyle(lineWidth: (hot ? 1.5 : 1.1) * sqrt(k), lineCap: .round))
                if hot, !reduced {
                    let p = (t * 0.35 + Double(a * 3 + b) / 7).truncatingRemainder(dividingBy: 1)
                    let q = CGPoint(x: points[a].x + (points[b].x - points[a].x) * p, y: points[a].y + (points[b].y - points[a].y) * p)
                    ctx.opacity = v * sin(p * .pi)
                    ctx.fill(Path(ellipseIn: CGRect(x: q.x - 1.7 * sqrt(k), y: q.y - 1.7 * sqrt(k), width: 3.4 * sqrt(k), height: 3.4 * sqrt(k))), with: .color(.white))
                    busy = true
                }
            }
            for (j, i) in ids.enumerated() {
                let rr = stars[i].r * stars[i].grow * k * 2.3 + 3
                ctx.opacity = base * 0.9
                ctx.stroke(Path(ellipseIn: CGRect(x: points[j].x - rr, y: points[j].y - rr, width: rr * 2, height: rr * 2)), with: .color(c), lineWidth: 1)
            }
            if k > 0.3 {
                let top = CGPoint(x: points.map(\.x).reduce(0, +) / Double(points.count), y: points.map(\.y).min() ?? 0)
                ctx.opacity = v * (focus == nil || hot ? 0.95 : 0.3)
                var shadow = ctx
                shadow.addFilter(.shadow(color: .black.opacity(0.9), radius: 3))
                shadow.draw(ctx.resolve(Text("\(name.uppercased())  \(ids.count)").font(.read(11, .semibold)).tracking(1.2).foregroundColor(c)),
                            at: CGPoint(x: top.x, y: top.y - 26 * max(k, 0.6)), anchor: .bottom)
            }
        }

        // Glows add up, so stars that sit together light up the sky around them.
        ctx.blendMode = .plusLighter
        for s in stars where s.vis > 0.01 {
            let p = toScreen(s.x, s.y), r = s.r * s.grow * (0.4 + 0.6 * s.vis) * k * 5
            ctx.opacity = s.vis * s.f * 0.8
            let c = s.kind.color
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)),
                     with: .radialGradient(Gradient(stops: [.init(color: c.opacity(0.53), location: 0), .init(color: c.opacity(0.15), location: 0.35), .init(color: c.opacity(0), location: 1)]),
                                           center: p, startRadius: 0, endRadius: r))
        }
        ctx.blendMode = .normal
        for i in stars.indices where stars[i].vis > 0.01 {
            let s = stars[i], p = toScreen(s.x, s.y), r = s.r * s.grow * (0.4 + 0.6 * s.vis) * k, a = s.vis * s.f
            ctx.opacity = a
            ctx.fill(Sparkle.path(center: p, radius: r * 1.75), with: .color(s.kind.color))
            if s.f > 0.5, r > 3 { ctx.opacity = a * 0.85; ctx.fill(Sparkle.path(center: p, radius: r * 0.7), with: .color(.white)) }
            if i == selected || i == spot { reticle(&ctx, i, p, r, t); busy = busy || !reduced }
            let rp = (t - s.ripple) / 0.7
            if rp >= 0, rp < 1 {
                let rr = r + Sky.easeOut(rp) * 40
                ctx.opacity = (1 - rp) * 0.8
                ctx.stroke(Path(ellipseIn: CGRect(x: p.x - rr, y: p.y - rr, width: rr * 2, height: rr * 2)), with: .color(s.kind.color), lineWidth: 1.5)
                busy = true
            }
        }
        ctx.opacity = 1
        drawLabels(&ctx, focus: focus, lead: lead, dt: dt, busy: &busy)

        if !busy { DispatchQueue.main.async { self.animating = false } }
    }

    private func focusSet() -> Set<Int>? {
        guard let f = selected ?? spot else { return match }
        var set: Set<Int> = [f]
        for (a, b) in edges { if a == f { set.insert(b) }; if b == f { set.insert(a) } }
        // A star in a collection keeps its whole constellation lit.
        if stars[f].kind == .personal, let c = stars[f].collection { set.formUnion(stars.indices.filter { stars[$0].kind == .personal && stars[$0].collection == c }) }
        return set
    }

    /// Target lock: four brackets close in on the star, then breathe.
    private func reticle(_ ctx: inout GraphicsContext, _ i: Int, _ p: CGPoint, _ r: Double, _ t: Double) {
        let prog = reduced ? 1 : min(max((t - stars[i].ripple) / 0.26, 0), 1), e = Sky.easeOut(prog)
        let s = (r + 13) * (1 + (1 - e) * 1.4) + (reduced ? 0 : sin(t * 3) * 1.2), l = 6.0
        var path = Path()
        for (sx, sy) in [(-1.0, -1.0), (1, -1), (1, 1), (-1, 1)] {
            let x = p.x + sx * s, y = p.y + sy * s
            path.move(to: CGPoint(x: x - sx * l, y: y)); path.addLine(to: CGPoint(x: x, y: y)); path.addLine(to: CGPoint(x: x, y: y - sy * l))
        }
        ctx.opacity = e
        var glow = ctx
        glow.addFilter(.shadow(color: Ink.hot, radius: 4))
        glow.stroke(path, with: .color(Ink.hot), lineWidth: 1.4)
        ctx.draw(Text("\(stars[i].nb) links").font(.read(10)).foregroundColor(Ink.hot), at: CGPoint(x: p.x + s + 3, y: p.y - s), anchor: .bottomLeading)
    }

    private func drawNebulae(_ ctx: inout GraphicsContext) {
        var sums: [Kind: (x: Double, y: Double, c: Double, v: Double)] = [:]
        for s in stars where s.vis > 0.05 {
            var acc = sums[s.kind] ?? (0, 0, 0, 0); acc.x += s.x; acc.y += s.y; acc.c += 1; acc.v += s.vis; sums[s.kind] = acc
        }
        ctx.blendMode = .plusLighter
        for (kind, s) in sums {
            let p = toScreen(s.x / s.c, s.y / s.c), R = (90 + sqrt(s.c) * 38) * cam.k
            ctx.opacity = s.v / s.c
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - R, y: p.y - R, width: R * 2, height: R * 2)),
                     with: .radialGradient(Gradient(colors: [kind.color.opacity(0.11), kind.color.opacity(0)]), center: p, startRadius: 0, endRadius: R))
        }
        ctx.blendMode = .normal; ctx.opacity = 1
    }

    /// Hubs earn a title further out than leaves; padded boxes and a screen-size budget keep the sky from filling with text.
    private func drawLabels(_ ctx: inout GraphicsContext, focus: Set<Int>?, lead: Int?, dt: Double, busy: inout Bool) {
        let k = cam.k, budget = Int(size.width * size.height / 20000)
        var boxes: [CGRect] = [], shown = 0
        let order = stars.indices.sorted { a, b in
            if (a == lead) != (b == lead) { return a == lead }
            if let f = focus, f.contains(a) != f.contains(b) { return f.contains(a) }
            return stars[a].deg > stars[b].deg
        }
        for i in order {
            let s = stars[i], must = focus?.contains(i) ?? false, big = must || s.deg >= 4
            let want = s.vis > 0.5 && (focus != nil ? must : shown < budget && k * (1 + 0.3 * sqrt(Double(s.deg))) >= 0.42)
            var ok = false
            // Resolving text is the costly part of a frame, so skip stars whose label is neither wanted nor fading out.
            guard want || s.la > 0.02 else { continue }
            let p = toScreen(s.x, s.y), y = p.y + s.r * s.grow * k + 5
            let title = s.title.count > 26 ? String(s.title.prefix(24)) + "…" : s.title
            let color: Color = i == lead ? .white : focus != nil ? s.kind.color : Ink.label
            let text = ctx.resolve(Text(title).font(.display(big ? 12 : 10)).foregroundColor(color))
            if want {
                let m = text.measure(in: CGSize(width: 400, height: 40))
                let box = CGRect(x: p.x - m.width / 2 - 5, y: y, width: m.width + 10, height: m.height)
                ok = box.maxX > 0 && box.minX < size.width && box.maxY > 0 && box.minY < size.height && !boxes.contains { $0.intersects(box) }
                if ok { boxes.append(box.insetBy(dx: -14, dy: -8)); if !must { shown += 1 } }
            }
            stars[i].la = approach(s.la, ok ? 1 : 0, dt, ok ? 110 : 60, &busy)
            guard stars[i].la > 0.02, ok || s.la > 0.02 else { continue }
            ctx.opacity = stars[i].la * (i == lead ? 1 : big ? 0.85 : 0.6) * s.f
            var shadow = ctx
            shadow.addFilter(.shadow(color: .black.opacity(0.9), radius: 2))
            shadow.draw(text, at: CGPoint(x: p.x, y: y), anchor: .top)
        }
        ctx.opacity = 1
    }
}

/// The sky as a view: frame loop, pan, pinch and tap.
struct SkyView: View {
    var sky: Sky
    var onTap: (Int?) -> Void
    @State private var lastDrag: CGSize = .zero
    @State private var lastScale: CGFloat = 1

    var body: some View {
        TimelineView(.animation(paused: !sky.animating)) { timeline in
            Canvas { ctx, size in
                sky.draw(&ctx, size: size, time: timeline.date.timeIntervalSinceReferenceDate)
            }
        }
        .background(.black)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    sky.pan(by: CGSize(width: v.translation.width - lastDrag.width, height: v.translation.height - lastDrag.height))
                    lastDrag = v.translation
                }
                .onEnded { v in
                    lastDrag = .zero
                    sky.fling(CGSize(width: v.predictedEndTranslation.width - v.translation.width, height: v.predictedEndTranslation.height - v.translation.height))
                }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { v in
                    sky.zoom(by: v.magnification / lastScale, at: v.startLocation)
                    lastScale = v.magnification
                }
                .onEnded { _ in lastScale = 1 }
        )
        .onTapGesture(coordinateSpace: .local) { p in onTap(sky.hit(p)) }
        .accessibilityLabel("Knowledge graph. Drag to pan, pinch to zoom, tap a star to read it.")
    }
}
