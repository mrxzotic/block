import SwiftUI

/// Pure, zero-text 120fps SwiftUI Canvas for the Obsidian + Rhizo Pearl hardware capsule:
/// - Idle: paused TimelineView (0.0% CPU!), single quiet warm-ivory dot
/// - Listening: amber pin + 3 voice styles (Bars / Braun LED Dots / Radial Pulse) + 5×7 dot timer
/// - Thinking: quiet ivory-mint wave (Offline) or Rhizo Iridescent Pearl wave + sheen (Online)
/// - Dropzone: clean dotted frame + center cross dot
/// - Success: Rhizo Iridescent Pearl ripple + 5×5 dot checkmark + 4-point star glint
/// - Error: Rhizo Deep Velvet Burgundy wash + 5×5 ruby cross
public struct MatrixCanvasView: View {
    @ObservedObject var vm: IslandViewModel
    let headerHeight: CGFloat

    private let cols = 28
    private let rows = 5
    private let step: CGFloat = 5.4

    private static let glyphs5x7: [Character: [String]] = [
        "0": ["01110","10001","10011","10101","11001","10001","01110"],
        "1": ["00100","01100","00100","00100","00100","00100","01110"],
        "2": ["01110","10001","00001","00110","01000","10000","11111"],
        "3": ["01110","10001","00001","00110","00001","10001","01110"],
        "4": ["00010","00110","01010","10010","11111","00010","00010"],
        "5": ["11111","10000","11110","00001","00001","10001","01110"],
        "6": ["00110","01000","10000","11110","10001","10001","01110"],
        "7": ["11111","00001","00010","00100","01000","01000","01000"],
        "8": ["01110","10001","10001","01110","10001","10001","01110"],
        "9": ["01110","10001","10001","01111","00001","00010","01100"],
        ":": ["00000","00100","00100","00000","00100","00100","00000"],
        "%": ["11001","11010","00010","00100","01000","01011","10011"]
    ]

    private static let check5x5 = ["00001","00010","10100","01000","00000"]
    private static let cross5x5 = ["10001","01010","00100","01010","10001"]
    private static let plus5x5  = ["00100","00100","11111","00100","00100"]

    private var isAgentNotify: Bool {
        if case .agentNotify = vm.state { return true }
        return false
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: vm.state == .idle || vm.state == .actionPicker || vm.state == .screenshotReflex || isAgentNotify || (vm.state == .dropzone && !vm.isDropTargetHovered) || (vm.state == .listening && vm.activeVoiceIntent != .dictation && vm.activeVoiceIntent != .bugReport))) { timeline in
            let now = timeline.date
            let nowSec = now.timeIntervalSinceReferenceDate
            let elapsed = max(0, now.timeIntervalSince(vm.stateStartedAt))

            Canvas { context, size in
                let w = size.width
                let h = size.height
                let cx = w / 2.0
                let cy = headerHeight / 2.0

                // 1) Rhizo Iridescent Pearl wash
                let pearlAlpha: Double
                switch vm.state {
                case .success: pearlAlpha = 0.95
                case .agentNotify(let note): pearlAlpha = (note.level == .error) ? 0 : 0.72
                case .screenshotReflex: pearlAlpha = 0.35
                case .thinking: pearlAlpha = vm.isOnline ? 0.90 : 0.28
                case .dropzone: pearlAlpha = vm.isDropTargetHovered ? 0.92 : 0.10
                default: pearlAlpha = 0
                }
                if pearlAlpha > 0.01 {
                    drawPearlWash(ctx: &context, w: w, h: h, nowSec: nowSec, alpha: pearlAlpha)
                }

                // 2) Rhizo Deep Velvet Burgundy wash
                if case .error = vm.state {
                    drawBurgundyWash(ctx: &context, w: w, h: h, nowSec: nowSec, alpha: 0.95)
                } else if case .agentNotify(let note) = vm.state, note.level == .error {
                    drawBurgundyWash(ctx: &context, w: w, h: h, nowSec: nowSec, alpha: 0.85)
                }

                // 3) Diagonal Pearl Sheen sweep
                if case .success = vm.state {
                    drawSheen(ctx: &context, w: w, h: h, phase: min(1.35, elapsed * 1.15))
                } else if case .thinking = vm.state, vm.isOnline {
                    let phase = (nowSec * 0.42).truncatingRemainder(dividingBy: 1.8)
                    if phase <= 1.25 {
                        drawSheen(ctx: &context, w: w, h: h, phase: phase)
                    }
                }

                // 4) Procedural 5×28 Dot-Matrix (zero text clutter!)
                let gridW = CGFloat(cols - 1) * step
                let gridH = CGFloat(rows - 1) * step
                let gx0 = cx - gridW / 2.0
                let gy0 = cy - gridH / 2.0

                switch vm.state {
                case .idle:
                    if !vm.meetingSession.isRecording {
                        for c in 0..<cols where c != 13 && c != 14 {
                            let pt = CGPoint(x: gx0 + CGFloat(c) * step, y: cy)
                            context.fill(circlePath(pt, r: 0.85), with: .color(Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.055)))
                        }
                        context.fill(circlePath(CGPoint(x: cx, y: cy), r: 2.15), with: .color(Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.54)))
                    }

                case .listening:
                    // Command mode renders its unified 3-zone hardware layout directly in IslandRootView (zero clutter).
                    guard vm.activeVoiceIntent == .dictation || vm.activeVoiceIntent == .bugReport else { break }

                    // Dictation mode: clean centered 24-column wave (left dot & right SF Mono timer live in SwiftUI overlay)
                    let vCols = 24
                    let vHalf = vCols / 2
                    let barStep: CGFloat = 5.4
                    let waveCenterX = cx - 10
                    let vx0 = waveCenterX - (CGFloat(vCols - 1) * barStep) / 2.0

                    for i in 0..<vHalf {
                        let live = i < vm.audioBands.count ? Double(vm.audioBands[i]) : 0.0
                        let breath = 0.045 + 0.035 * (0.5 + 0.5 * sin(nowSec * 3.2 + Double(i) * 0.55))
                        let lvl = min(1.0, max(breath, live))

                        for colIdx in [vHalf - 1 - i, vHalf + i] {
                            let bx = vx0 + CGFloat(colIdx) * barStep
                            switch vm.voiceStyle {
                            case .bars:
                                let barH = 3.0 + CGFloat(lvl) * 16.0
                                let rect = CGRect(x: bx - 1.0, y: cy - barH / 2.0, width: 2.0, height: barH)
                                context.fill(Path(roundedRect: rect, cornerRadius: 1.0), with: .color(Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.28 + lvl * 0.72)))

                            case .dots:
                                let reach = lvl * 2.35
                                for row in 0..<rows {
                                    let distR = abs(row - 2)
                                    let ry = cy + CGFloat(row - 2) * 4.5
                                    var alpha = 0.07
                                    var rad: CGFloat = 0.95
                                    var dotColor = Color(red: 0.95, green: 0.94, blue: 0.92)
                                    if distR == 0 {
                                        alpha = 0.28 + lvl * 0.72
                                        rad = 1.1 + CGFloat(lvl) * 0.28
                                    } else if reach >= Double(distR) - 0.15 {
                                        let fill = min(1.0, (reach - (Double(distR) - 0.55)) / 0.55)
                                        alpha = 0.12 + fill * 0.88
                                        rad = 1.05 + CGFloat(fill) * 0.30
                                        if distR == 2 && fill > 0.72 {
                                            dotColor = vm.isOnline
                                                ? Color(red: 0.78, green: 0.88, blue: 0.96)
                                                : Color(red: 0.88, green: 0.63, blue: 0.29)
                                        }
                                    }
                                    context.fill(circlePath(CGPoint(x: bx, y: ry), r: rad), with: .color(dotColor.opacity(alpha)))
                                }

                            case .pulse:
                                let phase = (nowSec * 10.5 - Double(i) * 0.55)
                                let wave = max(0, sin(phase)) * max(0.14, Double(vm.audioLoudness) * 1.15)
                                let edgeFade = 1.0 - (Double(i) / Double(vHalf)) * 0.35
                                for row in 0..<rows {
                                    let distR = abs(row - 2)
                                    let ry = cy + CGFloat(row - 2) * 4.5
                                    let rowE = max(0, wave * edgeFade - Double(distR) * 0.22)
                                    let alpha = (distR == 0 ? 0.18 : 0.05) + rowE * 0.88
                                    let rad: CGFloat = 0.95 + CGFloat(rowE) * 0.80
                                    let dotColor = (rowE > 0.55 && vm.isOnline)
                                        ? Color(red: 0.78, green: 0.88, blue: 0.96)
                                        : Color(red: 0.95, green: 0.94, blue: 0.92)
                                    context.fill(circlePath(CGPoint(x: bx, y: ry), r: rad), with: .color(dotColor.opacity(alpha)))
                                }
                            }
                        }
                    }

                case .actionPicker, .screenshotReflex, .agentNotify:
                    if vm.state == .actionPicker && vm.pendingDropTitle.isEmpty {
                        for c in 0..<cols where c != 13 && c != 14 {
                            let pt = CGPoint(x: gx0 + CGFloat(c) * step, y: cy)
                            context.fill(circlePath(pt, r: 0.9), with: .color(Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.14)))
                        }
                        context.fill(circlePath(CGPoint(x: cx, y: cy), r: 2.3), with: .color(Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.88)))
                    }

                case .thinking:
                    if let pct = vm.processingProgress {
                        // Crisp hardware dot-matrix progress meter (left -> right) + 5x7 dot percentage!
                        let barCols = 22
                        let bx0: CGFloat = 20
                        let filledCols = Int(round(pct * Double(barCols)))
                        for c in 0..<barCols {
                            let isFilled = c < filledCols
                            for row in 1..<4 {
                                let pt = CGPoint(x: bx0 + CGFloat(c) * 6.0, y: cy + CGFloat(row - 2) * 4.5)
                                let col = isFilled
                                    ? Color(red: 0.780, green: 0.878, blue: 0.965).opacity(row == 2 ? 0.96 : 0.62)
                                    : Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.10)
                                context.fill(circlePath(pt, r: isFilled ? 1.35 : 0.95), with: .color(col))
                            }
                        }
                        let pctStr = String(format: "%3d%%", min(100, max(0, Int(round(pct * 100)))))
                        drawDotText(ctx: &context, text: pctStr, origin: CGPoint(x: w - 62, y: cy - 5), pitch: 1.5, r: 0.68, color: Color(red: 0.96, green: 0.95, blue: 0.93).opacity(0.88))
                    } else {
                        let wavePos = ((nowSec * 26.0).truncatingRemainder(dividingBy: Double(cols + 8))) - 4.0
                        let pearlCols: [Color] = [
                            Color(red: 0.945, green: 0.788, blue: 0.867),
                            Color(red: 0.827, green: 0.796, blue: 0.961),
                            Color(red: 0.780, green: 0.878, blue: 0.965),
                            Color(red: 0.765, green: 0.925, blue: 0.875)
                        ]
                        for c in 0..<cols {
                            let dist = Double(c) - wavePos
                            let boost = exp(-(dist * dist) / 10.0)
                            let palColor = pearlCols[min(pearlCols.count - 1, (c * pearlCols.count) / cols)]
                            for row in 0..<rows {
                                let rowW = 1.0 - Double(abs(row - 2)) * 0.22
                                let alpha = 0.08 + boost * rowW * 0.90
                                let rad: CGFloat = 1.1 * CGFloat(0.82 + boost * 0.48)
                                let col: Color = vm.isOnline
                                    ? palColor
                                    : (boost > 0.65 ? Color(red: 0.765, green: 0.925, blue: 0.875) : Color(red: 0.95, green: 0.94, blue: 0.92))
                                context.fill(circlePath(CGPoint(x: gx0 + CGFloat(c) * step, y: gy0 + CGFloat(row) * step), r: rad), with: .color(col.opacity(alpha)))
                            }
                        }
                    }

                case .dropzone:
                    // When multi-slot magnetic UI is active for video/audio, SwiftUI renders the crisp slot tiles cleanly
                    if !vm.activeDropSlots.isEmpty {
                        break
                    }
                    let hovered = vm.isDropTargetHovered
                    let bx0: CGFloat = 18, by0: CGFloat = 14, bx1 = w - 18, by1 = h - 14
                    let s: CGFloat = hovered ? 10.5 : 11.5
                    let frameDotColor = hovered
                        ? Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.88)
                        : Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.32)
                    let dotR: CGFloat = hovered ? 1.55 : 1.15

                    var x = bx0
                    while x <= bx1 {
                        context.fill(circlePath(CGPoint(x: x, y: by0), r: dotR), with: .color(frameDotColor))
                        context.fill(circlePath(CGPoint(x: x, y: by1), r: dotR), with: .color(frameDotColor))
                        x += s
                    }
                    var y = by0 + s
                    while y <= by1 - s {
                        context.fill(circlePath(CGPoint(x: bx0, y: y), r: dotR), with: .color(frameDotColor))
                        context.fill(circlePath(CGPoint(x: bx1, y: y), r: dotR), with: .color(frameDotColor))
                        y += s
                    }

                    // Crisp dot-matrix '+' emblem sitting cleanly above the caption text
                    let emblemStep: CGFloat = hovered ? 6.2 : 5.4
                    let p0x = cx - 2 * emblemStep
                    let p0y = (h * 0.39) - 2 * emblemStep
                    let plusColor = hovered
                        ? Color(red: 0.985, green: 0.980, blue: 0.965)
                        : Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.82)
                    for r in 0..<5 {
                        for c in 0..<5 where Self.charAt(Self.plus5x5[r], c) == "1" {
                            context.fill(circlePath(CGPoint(x: p0x + CGFloat(c) * emblemStep, y: p0y + CGFloat(r) * emblemStep), r: hovered ? 1.85 : 1.45), with: .color(plusColor))
                        }
                    }

                case .success:
                    let rippleR = elapsed * 28.0
                    let midC = cols / 2
                    let checkStart = midC - 2
                    let palette: [Color] = [
                        Color(red: 0.765, green: 0.925, blue: 0.875),
                        Color(red: 0.780, green: 0.878, blue: 0.965),
                        Color(red: 0.827, green: 0.796, blue: 0.961),
                        Color(red: 0.945, green: 0.788, blue: 0.867)
                    ]
                    for c in 0..<cols {
                        let dCenter = Double(abs(c - midC))
                        let ring = exp(-pow(dCenter - rippleR, 2) / 5.5)
                        let pal = palette[min(palette.count - 1, Int((dCenter / Double(midC)) * Double(palette.count)))]
                        for row in 0..<rows {
                            let inCheck = (c >= checkStart && c < checkStart + 5) && Self.charAt(Self.check5x5[row], c - checkStart) == "1"
                            let pt = CGPoint(x: gx0 + CGFloat(c) * step, y: gy0 + CGFloat(row) * step)
                            if inCheck {
                                context.fill(circlePath(pt, r: 1.55), with: .color(Color(red: 0.969, green: 0.961, blue: 0.945)))
                            } else {
                                context.fill(circlePath(pt, r: 1.0 + CGFloat(ring) * 0.55), with: .color(pal.opacity(0.06 + ring * 0.74)))
                            }
                        }
                    }
                    let glintPhase = max(0, sin(min(.pi, max(0, (elapsed - 0.14) * 3.2))))
                    if glintPhase > 0.02 {
                        drawGlint(ctx: &context, center: CGPoint(x: w - 20, y: cy), size: CGFloat(7.5 * glintPhase), rot: elapsed * 1.4, alpha: glintPhase)
                    }

                case .error:
                    let midC = cols / 2
                    let crossStart = midC - 2
                    let pulse = 0.65 + 0.35 * sin(elapsed * 11.0)
                    for c in 0..<cols {
                        let dCenter = Double(abs(c - midC))
                        let falloff = exp(-(dCenter * dCenter) / 48.0)
                        for row in 0..<rows {
                            let inCross = (c >= crossStart && c < crossStart + 5) && Self.charAt(Self.cross5x5[row], c - crossStart) == "1"
                            let isLine = row == 2 && !inCross && dCenter > 3 && dCenter < 11
                            let pt = CGPoint(x: gx0 + CGFloat(c) * step, y: gy0 + CGFloat(row) * step)
                            if inCross {
                                context.fill(circlePath(pt, r: 1.5), with: .color(Color(red: 0.992, green: 0.643, blue: 0.686).opacity(0.85 + 0.15 * pulse)))
                            } else if isLine {
                                context.fill(circlePath(pt, r: 1.0), with: .color(Color(red: 0.624, green: 0.071, blue: 0.224).opacity(0.55 * falloff + 0.2 * pulse)))
                            } else {
                                context.fill(circlePath(pt, r: 1.0), with: .color(Color(red: 0.882, green: 0.114, blue: 0.282).opacity(0.06 * falloff)))
                            }
                        }
                    }
                }
            }
        }
    }

    private func drawPearlWash(ctx: inout GraphicsContext, w: CGFloat, h: CGFloat, nowSec: Double, alpha: Double) {
        let drift = CGFloat(sin(nowSec * 0.9) * 0.12)
        let spots: [(CGPoint, CGFloat, Color)] = [
            (CGPoint(x: w * (0.12 + drift), y: h * 0.15), w * 0.50, Color(red: 0.945, green: 0.788, blue: 0.867).opacity(0.36 * alpha)),
            (CGPoint(x: w * (0.88 - drift), y: h * 0.20), w * 0.48, Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.34 * alpha)),
            (CGPoint(x: w * (0.78 + drift), y: h * 0.95), w * 0.46, Color(red: 0.765, green: 0.925, blue: 0.875).opacity(0.32 * alpha)),
            (CGPoint(x: w * (0.22 - drift), y: h * 0.92), w * 0.48, Color(red: 0.827, green: 0.796, blue: 0.961).opacity(0.34 * alpha))
        ]
        for (center, radius, color) in spots {
            let grad = Gradient(colors: [color, color.opacity(0)])
            ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .radialGradient(grad, center: center, startRadius: 0, endRadius: radius))
        }
    }

    private func drawBurgundyWash(ctx: inout GraphicsContext, w: CGFloat, h: CGFloat, nowSec: Double, alpha: Double) {
        let shift = CGFloat(sin(nowSec * 2.2) * 0.08)
        let g1 = Gradient(colors: [
            Color(red: 0.624, green: 0.071, blue: 0.224).opacity(0.58 * alpha),
            Color(red: 0.227, green: 0.059, blue: 0.098).opacity(0.50 * alpha),
            Color.clear
        ])
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .radialGradient(g1, center: CGPoint(x: w * (0.25 + shift), y: h * 0.95), startRadius: 2, endRadius: w * 0.62))
        let g2 = Gradient(colors: [
            Color(red: 0.882, green: 0.114, blue: 0.282).opacity(0.28 * alpha),
            Color(red: 0.290, green: 0.055, blue: 0.110).opacity(0.42 * alpha),
            Color.clear
        ])
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .radialGradient(g2, center: CGPoint(x: w * (0.82 - shift), y: h * 0.15), startRadius: 2, endRadius: w * 0.55))
    }

    private func drawSheen(ctx: inout GraphicsContext, w: CGFloat, h: CGFloat, phase: Double) {
        let sx = -w * 0.35 + CGFloat(phase) * w * 1.45
        let grad = Gradient(colors: [.clear, Color(red: 0.97, green: 0.96, blue: 0.94).opacity(0.24), .clear])
        ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h)), with: .linearGradient(grad, startPoint: CGPoint(x: sx - 42, y: 0), endPoint: CGPoint(x: sx + 42, y: h)))
    }

    private func drawGlint(ctx: inout GraphicsContext, center: CGPoint, size: CGFloat, rot: Double, alpha: Double) {
        var path = Path()
        for i in 0..<4 {
            let ang = Double(i) * (.pi / 2.0) + rot
            let mid = ang + .pi / 4.0
            let p1 = CGPoint(x: center.x + CGFloat(cos(ang)) * size, y: center.y + CGFloat(sin(ang)) * size)
            let p2 = CGPoint(x: center.x + CGFloat(cos(mid)) * size * 0.22, y: center.y + CGFloat(sin(mid)) * size * 0.22)
            if i == 0 { path.move(to: p1) } else { path.addLine(to: p1) }
            path.addLine(to: p2)
        }
        path.closeSubpath()
        ctx.fill(path, with: .color(Color(red: 0.97, green: 0.96, blue: 0.94).opacity(alpha)))
    }

    private func drawDotText(ctx: inout GraphicsContext, text: String, origin: CGPoint, pitch: CGFloat, r: CGFloat, color: Color) {
        var cx = origin.x
        for ch in text {
            guard let rows = Self.glyphs5x7[ch] else { cx += pitch * 3; continue }
            for (rIdx, line) in rows.enumerated() {
                for (cIdx, bit) in line.enumerated() where bit == "1" {
                    let pt = CGPoint(x: cx + CGFloat(cIdx) * pitch, y: origin.y + CGFloat(rIdx) * pitch)
                    ctx.fill(circlePath(pt, r: r), with: .color(color))
                }
            }
            cx += (ch == ":" ? 3.5 : 6.3) * pitch
        }
    }

    private func circlePath(_ center: CGPoint, r: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
    }

    private static func charAt(_ str: String, _ idx: Int) -> Character {
        str[str.index(str.startIndex, offsetBy: idx)]
    }
}
