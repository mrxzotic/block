import JarvisCore
import SwiftUI
import UniformTypeIdentifiers

/// Canonical zero-jump hardware overlay:
/// - Lives inside a FIXED transparent NSPanel canvas (`NotchPanelController` never resizes on state change).
/// - Detached mode: bottom-anchored capsule (`0.0px` X/Y drift!) with toast appearing cleanly ABOVE it.
/// - Docked mode: top-anchored capsule (`0.0px` X/Y drift!) flush with notch, toast appearing BELOW it.
/// - Constant `42px` capsule height across all active states + critically damped spring (`0.94`, zero overshoot).
/// - `.compositingGroup()` flattens fill + stroke + canvas before fading so borders NEVER bleed through.
public struct IslandRootView: View {
    @ObservedObject var vm: IslandViewModel
    let onDragTearChanged: (CGSize) -> Void
    let onDragTearEnded: (CGSize) -> Void

    @FocusState private var inputFocused: Bool

    private var capsuleWidth: CGFloat {
        switch vm.state {
        case .idle: return vm.meetingSession.isRecording ? 236 : 196
        case .listening: return 296
        case .thinking, .success, .error: return 276
        case .actionPicker: return 364
        case .screenshotReflex: return 236
        case .agentNotify: return 388
        case .dropzone: return vm.isDetached ? 468 : 420
        }
    }

    private var capsuleHeight: CGFloat {
        switch vm.state {
        case .idle: return vm.isDetached ? 42 : 34
        case .listening, .thinking, .success, .error, .actionPicker, .screenshotReflex, .agentNotify: return 42
        case .dropzone: return vm.isDetached ? 142 : 122
        }
    }

    private var showCapsule: Bool {
        if !vm.isDetached { return true }
        // In detached mode: hide capsule when pure quick-capture bar is open
        return !(vm.isQuickCaptureOpen && vm.state == .idle)
    }

    private var rimGradient: LinearGradient {
        switch vm.state {
        case .error:
            return LinearGradient(
                colors: [Color(red: 0.624, green: 0.071, blue: 0.224).opacity(0.90), Color(red: 0.984, green: 0.443, blue: 0.522).opacity(0.58)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        case .success:
            return LinearGradient(
                colors: [
                    Color(red: 0.945, green: 0.788, blue: 0.867).opacity(0.58),
                    Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.58),
                    Color(red: 0.765, green: 0.925, blue: 0.875).opacity(0.58)
                ],
                startPoint: .leading, endPoint: .trailing
            )
        case .thinking where vm.isOnline:
            return LinearGradient(
                colors: [
                    Color(red: 0.945, green: 0.788, blue: 0.867).opacity(0.45),
                    Color(red: 0.827, green: 0.796, blue: 0.961).opacity(0.45),
                    Color(red: 0.765, green: 0.925, blue: 0.875).opacity(0.45)
                ],
                startPoint: .leading, endPoint: .trailing
            )
        case .dropzone where vm.isDropTargetHovered:
            return LinearGradient(
                colors: [
                    Color(red: 0.945, green: 0.788, blue: 0.867).opacity(0.92),
                    Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.95),
                    Color(red: 0.765, green: 0.925, blue: 0.875).opacity(0.92)
                ],
                startPoint: .leading, endPoint: .trailing
            )
        default:
            return LinearGradient(
                colors: [Color.white.opacity(0.12), Color.white.opacity(0.06)],
                startPoint: .top, endPoint: .bottom
            )
        }
    }

    public var body: some View {
        Group {
            if vm.isDetached {
                // Detached: BOTTOM-ANCHORED so the hardware capsule is nailed to an exact pixel baseline.
                // Toasts / errors appear ABOVE it -> capsule moves 0.0px vertically!
                VStack(spacing: 9) {
                    statusBanner
                    if vm.isQuickCaptureOpen && vm.state == .idle {
                        quickCaptureBar
                    } else if showCapsule {
                        hardwareCapsuleRow
                    }
                }
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .compositingGroup()
                .opacity(vm.overlayVisible ? 1 : 0)
                .scaleEffect(vm.overlayVisible ? 1.0 : 0.96, anchor: .bottom)
                .animation(.easeOut(duration: 0.18), value: vm.overlayVisible)
            } else {
                // Docked: TOP-ANCHORED flush with notch edge.
                // Toasts / quick-capture appear BELOW it -> capsule stays nailed to top edge!
                VStack(spacing: 9) {
                    hardwareCapsuleRow
                    statusBanner
                    if vm.isQuickCaptureOpen && vm.state == .idle {
                        quickCaptureBar
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        // Critically damped spring (dampingFraction 0.94) -> silky, authoritative, ZERO overshoot bounce!
        .animation(.spring(response: 0.28, dampingFraction: 0.94), value: vm.state)
        .animation(.spring(response: 0.26, dampingFraction: 0.94), value: vm.isQuickCaptureOpen)
        .animation(.spring(response: 0.28, dampingFraction: 0.90), value: vm.isOnline)
        .onChange(of: vm.state) { _, newState in
            if case .error = newState { triggerErrorRecoil() }
        }
        .onChange(of: vm.isQuickCaptureOpen) { _, open in
            if open {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { inputFocused = true }
            }
        }
    }

    // MARK: - Hardware Capsule Row

    private var hardwareCapsuleRow: some View {
        HStack(spacing: 9) {
            ZStack {
                let topRadius: CGFloat = vm.isDetached ? min(21, capsuleHeight / 2) : 0
                let botRadius: CGFloat = min(21, capsuleHeight / 2)
                let shape = UnevenRoundedRectangle(
                    topLeadingRadius: topRadius,
                    bottomLeadingRadius: botRadius,
                    bottomTrailingRadius: botRadius,
                    topTrailingRadius: topRadius,
                    style: .continuous
                )

                shape
                    .fill(vm.isDetached ? Color(red: 0.055, green: 0.055, blue: 0.063) : Color.black)

                MatrixCanvasView(vm: vm, headerHeight: capsuleHeight)
                    .clipShape(shape)

                if vm.state == .idle && vm.meetingSession.isRecording {
                    HStack(spacing: 8) {
                        TimelineView(.animation(minimumInterval: 0.5)) { tl in
                            let pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 4.2))
                            Circle()
                                .fill(Color(red: 0.92, green: 0.24, blue: 0.28).opacity(pulse))
                                .frame(width: 6.5, height: 6.5)
                        }
                        Text("Встреча")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(Color.white.opacity(0.86))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if let doc = vm.meetingSession.currentDocument {
                            LiveMeetingTimerText(
                                clock: vm.meetingSession.clock,
                                fallbackSeconds: doc.durationSeconds,
                                font: .system(size: 11, weight: .medium, design: .monospaced),
                                color: Color.white.opacity(0.62)
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .allowsHitTesting(false)
                }

                if vm.state == .listening {
                    if vm.activeVoiceIntent == .dictation || vm.activeVoiceIntent == .bugReport {
                        dictationListeningOverlay
                            .allowsHitTesting(false)
                    } else {
                        commandListeningOverlay
                            .allowsHitTesting(false)
                    }
                }

                if vm.state == .screenshotReflex {
                    HStack(spacing: 7) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965))
                        Text("Скриншот")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(Color(red: 0.96, green: 0.96, blue: 0.95))
                        Spacer(minLength: 4)
                        Text("2.5с")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.45))
                    }
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
                }

                if case .agentNotify(let note) = vm.state {
                    HStack(spacing: 9) {
                        Circle()
                            .fill(agentLevelColor(note.level))
                            .frame(width: 7, height: 7)
                        Text(note.agentName)
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(agentLevelColor(note.level))
                            .lineLimit(1)
                        Text(note.title == note.agentName ? note.message : "\(note.title) · \(note.message)")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Color(red: 0.96, green: 0.96, blue: 0.95))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.forward.app")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.62))
                    }
                    .padding(.horizontal, 15)
                    .allowsHitTesting(false)
                }

                if vm.state == .actionPicker && !vm.pendingDropTitle.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: actionPickerIcon)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965))
                        Text(vm.pendingDropTitle)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(Color(red: 0.955, green: 0.950, blue: 0.935))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let meta = vm.activeDragPreview?.headerMeta, !meta.isEmpty {
                            Spacer(minLength: 4)
                            Text(meta)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.84))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .padding(.horizontal, 16)
                    .allowsHitTesting(false)
                }

                // Dropzone content: either 2-3 magnetic slots (Mouse mode for video/audio/books) or single forgiving pad
                if vm.state == .dropzone {
                    if !vm.activeDropSlots.isEmpty {
                        VStack(spacing: 8) {
                            if let preview = vm.activeDragPreview {
                                HStack(spacing: 8) {
                                    Text(preview.extraCount > 0 ? "\(preview.fileName) +\(preview.extraCount)" : preview.fileName)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(Color.white.opacity(0.56))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    Text(preview.headerMeta)
                                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                        .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.86))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .padding(.horizontal, 4)
                            }

                            HStack(spacing: 8) {
                                ForEach(Array(vm.activeDropSlots.enumerated()), id: \.element.id) { idx, option in
                                    let isHot = vm.isDropTargetHovered && vm.hoveredSlotIndex == idx
                                    let sub = vm.subtitle(for: option, compact: false)
                                    VStack(spacing: 4) {
                                        Image(systemName: option.icon)
                                            .font(.system(size: 17, weight: isHot ? .semibold : .regular))
                                            .foregroundColor(isHot ? Color(red: 0.985, green: 0.985, blue: 0.99) : Color.white.opacity(0.76))
                                            .padding(.bottom, 2)
                                        Text(option.title)
                                            .font(vm.designKit == .mono
                                                  ? .system(size: 12, weight: .semibold, design: .monospaced)
                                                  : .system(size: 12.5, weight: .semibold))
                                            .foregroundColor(isHot ? Color(red: 0.985, green: 0.985, blue: 0.99) : Color.white.opacity(0.86))
                                            .lineLimit(1)
                                        if !sub.isEmpty {
                                            Text(sub)
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundColor(isHot ? Color(red: 0.780, green: 0.878, blue: 0.965) : Color.white.opacity(0.48))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.85)
                                        }
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(isHot ? Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.22) : Color.white.opacity(0.05))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .stroke(
                                                isHot ? Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.95) : Color.white.opacity(0.12),
                                                lineWidth: isHot ? 1.5 : 0.8
                                            )
                                    )
                                    .scaleEffect(isHot ? 1.03 : 1.0)
                                    .animation(.spring(response: 0.16, dampingFraction: 0.82), value: isHot)
                                }
                            }
                        }
                        .padding(11)
                        .allowsHitTesting(false)
                    } else {
                        VStack {
                            Spacer()
                            Text(dropzoneCaption)
                                .font(vm.designKit == .mono
                                      ? .system(size: 12.5, weight: vm.isDropTargetHovered ? .semibold : .regular, design: .monospaced)
                                      : .system(size: 13, weight: vm.isDropTargetHovered ? .semibold : .medium, design: .default))
                                .foregroundColor(vm.isDropTargetHovered
                                                 ? Color(red: 0.985, green: 0.980, blue: 0.965)
                                                 : Color(red: 0.945, green: 0.941, blue: 0.925).opacity(0.68))
                                .lineLimit(1)
                                .padding(.bottom, 22)
                        }
                        .allowsHitTesting(false)
                    }
                }

                shape
                    .strokeBorder(rimGradient, lineWidth: (vm.state == .dropzone && vm.isDropTargetHovered) ? 1.8 : 0.85)
            }
            .frame(width: capsuleWidth, height: capsuleHeight)
            .scaleEffect((vm.state == .dropzone && vm.isDropTargetHovered) ? 1.035 : 1.0)
            .animation(.spring(response: 0.18, dampingFraction: 0.80), value: vm.isDropTargetHovered)
            .compositingGroup()
            .shadow(color: capsuleShadowColor, radius: (vm.state == .dropzone && vm.isDropTargetHovered) ? 26 : (vm.isDetached ? 18 : 0), y: vm.isDetached ? 8 : 0)
            .contentShape(Rectangle())
            .onHover { hovering in
                if case .agentNotify = vm.state {
                    vm.setTransientCapsuleHovered(hovering)
                } else if vm.state == .screenshotReflex {
                    vm.setTransientCapsuleHovered(hovering)
                }
            }
            .onTapGesture {
                if vm.state == .listening {
                    vm.finishVoiceCapture()
                } else if case .agentNotify(let note) = vm.state {
                    vm.activateAgentNotification(note)
                } else if vm.meetingSession.isRecording {
                    vm.toggleMeetingCompanionOverlay()
                } else if !vm.isDetached {
                    vm.onOpenMainWindow?(nil)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 6)
                    .onChanged { value in onDragTearChanged(value.translation) }
                    .onEnded { value in onDragTearEnded(value.translation) }
            )

            if vm.isOnline {
                satellitePill
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .offset(x: vm.errorShakeOffset)
    }

    // MARK: - Unified Single-Capsule Listening Overlays (Zero Double-Pill Banners)

    private var commandListeningOverlay: some View {
        let live = vm.liveCommandTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let feedback = vm.liveCommandFeedback.trimmingCharacters(in: .whitespacesAndNewlines)
        let showingFeedback = live.isEmpty && !feedback.isEmpty
        let isErrorFeedback = showingFeedback && (feedback.hasPrefix("Не ") || feedback.hasPrefix("Нет "))

        let displayText: String = {
            if !live.isEmpty { return live }
            if showingFeedback { return feedback }
            return "Слушаю"
        }()

        let textColor: Color = {
            if !live.isEmpty { return Color.white.opacity(0.96) }
            if showingFeedback {
                return isErrorFeedback ? Color(red: 0.99, green: 0.64, blue: 0.69) : Color.white.opacity(0.96)
            }
            return Color.white.opacity(0.45)
        }()

        let displayKey: String = {
            if !live.isEmpty { return "live" }
            if showingFeedback { return "fb:\(feedback)" }
            return "idle"
        }()

        return HStack(spacing: 10) {
            // Zone 1 (Left): single 6px accent indicator (solid dot / hollow ring in Hold / checkmark or xmark on feedback)
            ZStack {
                if showingFeedback {
                    Image(systemName: isErrorFeedback ? "xmark" : "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(isErrorFeedback ? Color(red: 0.99, green: 0.64, blue: 0.69) : Color(red: 0.56, green: 0.92, blue: 0.78))
                } else if vm.isContinuousHoldMode {
                    Circle()
                        .stroke(Color(red: 0.62, green: 0.84, blue: 1.0), lineWidth: 1.5)
                        .frame(width: 6, height: 6)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
                        let pulse = 0.65 + 0.35 * (0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 4.2))
                        Circle()
                            .fill(Color(red: 0.62, green: 0.84, blue: 1.0).opacity(pulse))
                            .frame(width: 6, height: 6)
                    }
                }
            }
            .frame(width: 12, height: 12)
            .animation(.easeOut(duration: 0.14), value: showingFeedback)
            .animation(.easeOut(duration: 0.14), value: vm.isContinuousHoldMode)

            // Zone 2 (Center): calm live transcript / status with 140ms vertical crossfade
            ZStack(alignment: .leading) {
                Text(displayText)
                    .id(displayKey)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(textColor)
                    .lineLimit(1)
                    .truncationMode(live.isEmpty ? .tail : .head)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 4)),
                        removal: .opacity.combined(with: .offset(y: -4))
                    ))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 22)
            .clipped()
            .animation(.easeOut(duration: 0.14), value: displayKey)

            // Zone 3 (Right): 5 crisp ivory bars (2px wide, step 5px, 3...18px height) inside 24px slot
            CompactListeningBars(vm: vm)
                .frame(width: 24, height: 20)
        }
        .padding(.horizontal, 16)
    }

    private var dictationListeningOverlay: some View {
        let t = ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark)
        return HStack(spacing: 0) {
            if vm.activeVoiceIntent == .bugReport {
                HStack(spacing: 5) {
                    Image(systemName: "ladybug.fill")
                        .font(.system(size: 10.5))
                        .foregroundColor(t.recordingColor)
                    Text("Баг")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.88))
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { tl in
                    let pulse = 0.60 + 0.40 * (0.5 + 0.5 * sin(tl.date.timeIntervalSinceReferenceDate * 4.5))
                    Circle()
                        .fill(t.recordingColor.opacity(pulse))
                        .frame(width: 6, height: 6)
                }
                .frame(width: 12, height: 12)
            }

            Spacer(minLength: 0)

            TimelineView(.periodic(from: vm.stateStartedAt, by: 0.5)) { tl in
                let secs = max(0, Int(tl.date.timeIntervalSince(vm.stateStartedAt)))
                Text(String(format: "%02d:%02d", secs / 60, secs % 60))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .monospacedDigit()
                    .foregroundColor(Color.white.opacity(0.60))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: - Quiet Transcript Preview / Actionable Error Banner

    @ViewBuilder
    private var statusBanner: some View {
        if vm.state == .screenshotReflex {
            HStack(spacing: 6) {
                ForEach(ScreenshotQuickAction.allCases) { action in
                    Button(action: { vm.executeScreenshotQuickAction(action) }) {
                        HStack(spacing: 5) {
                            Image(systemName: action.icon)
                                .font(.system(size: 10.5, weight: .medium))
                            Text(action.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(Color(red: 0.96, green: 0.96, blue: 0.95))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: { vm.dismissScreenshotReflex() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.58))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(Color(red: 0.060, green: 0.060, blue: 0.068))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.9)
            )
            .compositingGroup()
            .shadow(color: Color.black.opacity(0.36), radius: 16, y: 6)
            .onHover { hovering in vm.setTransientBannerHovered(hovering) }
            .transition(.opacity)
        } else if vm.state == .actionPicker && !vm.pendingActionOptions.isEmpty {
            // Trackpad-friendly Action Pill (1 click after dropping anywhere on pad) with live estimates & format hints
            HStack(spacing: 6) {
                ForEach(vm.pendingActionOptions) { option in
                    let sub = vm.subtitle(for: option, compact: true)
                    Button(action: { vm.executeDropAction(option) }) {
                        VStack(spacing: 1.5) {
                            HStack(spacing: 4.5) {
                                Image(systemName: option.icon)
                                    .font(.system(size: 10.5, weight: .medium))
                                Text(option.title)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(Color(red: 0.96, green: 0.96, blue: 0.95))

                            if !sub.isEmpty {
                                Text(sub)
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.82))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.white.opacity(0.09))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: { vm.cancelPendingDropAction() }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.62))
                        .frame(width: 26, height: 26)
                        .background(Color.white.opacity(0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Отмена (Esc)")
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(Color(red: 0.060, green: 0.060, blue: 0.068))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(
                    LinearGradient(
                        colors: [
                            Color(red: 0.945, green: 0.788, blue: 0.867).opacity(0.45),
                            Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.45),
                            Color(red: 0.765, green: 0.925, blue: 0.875).opacity(0.45)
                        ],
                        startPoint: .leading, endPoint: .trailing
                    ),
                    lineWidth: 0.9
                )
            )
            .compositingGroup()
            .shadow(color: Color.black.opacity(0.36), radius: 16, y: 6)
            .transition(.opacity)
        } else if case .thinking(let label) = vm.state, !label.isEmpty {
            HStack(spacing: 8) {
                Text(label)
                    .font(vm.designKit == .mono
                          ? .system(size: 12, weight: .medium, design: .monospaced)
                          : .system(size: 12.5, weight: .medium, design: .default))
                    .foregroundColor(Color(red: 0.945, green: 0.941, blue: 0.925).opacity(0.88))
                    .lineLimit(1)
                if vm.processingProgress != nil {
                    Button(action: { vm.cancelActiveOperation() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.64))
                            .frame(width: 18, height: 18)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Отменить (Esc)")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6.5)
            .background(Color(red: 0.060, green: 0.060, blue: 0.068))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
            .compositingGroup()
            .shadow(color: Color.black.opacity(0.28), radius: 10, y: 4)
            .transition(.opacity)
        } else if case .success = vm.state, !vm.lastTranscriptPreview.isEmpty {
            HStack(spacing: 12) {
                Text(vm.lastTranscriptPreview)
                    .font(vm.designKit == .mono
                          ? .system(size: 13, weight: .regular, design: .monospaced)
                          : .system(size: 13.5, weight: .medium, design: .default))
                    .foregroundColor(Color(red: 0.955, green: 0.950, blue: 0.935))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if vm.lastExportedFileURL != nil {
                    Button("Finder") { vm.revealLastExportedInFinder() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965))
                        .lineLimit(1)
                } else if vm.lastSavedItemID != nil {
                    Button("Отменить") { vm.undoLastSave() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.780, green: 0.878, blue: 0.965))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(Color(red: 0.060, green: 0.060, blue: 0.068))
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(
                    LinearGradient(
                        colors: [
                            Color(red: 0.945, green: 0.788, blue: 0.867).opacity(0.45),
                            Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.45),
                            Color(red: 0.765, green: 0.925, blue: 0.875).opacity(0.45)
                        ],
                        startPoint: .leading, endPoint: .trailing
                    ),
                    lineWidth: 0.85
                )
            )
            .compositingGroup()
            .shadow(color: Color.black.opacity(0.32), radius: 14, y: 6)
            .frame(maxWidth: 480)
            .transition(.opacity)
        } else if case .error(let msg) = vm.state, !msg.isEmpty {
            HStack(spacing: 10) {
                Text(msg)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Color(red: 0.992, green: 0.643, blue: 0.686))
                if vm.micPermissionDenied {
                    Button("Настройки") { vm.openMicrophoneSettings() }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.969, green: 0.961, blue: 0.945))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Color(red: 0.14, green: 0.04, blue: 0.06))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color(red: 0.624, green: 0.071, blue: 0.224).opacity(0.75), lineWidth: 0.85))
            .compositingGroup()
            .shadow(color: Color.black.opacity(0.32), radius: 12, y: 5)
            .transition(.opacity)
        }
    }

    // MARK: - Single-line Quick Capture Bar (⌥N only, zero notes list!)

    private var quickCaptureBar: some View {
        let t = ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark)

        return HStack(spacing: 12) {
            TextField("Заметка или ⌘V картинку…", text: $vm.quickInputText)
                .textFieldStyle(.plain)
                .font(vm.designKit == .mono ? .system(size: 14.5, design: .monospaced) : .system(size: 15, weight: .regular))
                .foregroundColor(t.inkPrimary)
                .focused($inputFocused)
                .onSubmit { vm.submitQuickCapture() }

            Button(action: { vm.captureFromClipboard() }) {
                Image(systemName: "photo.on.rectangle")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(t.inkSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Сохранить картинку / буфер (⌥I)")

            Button(action: { vm.toggleVoiceCapture() }) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(t.inkSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Диктовка (\(vm.voiceShortcut.displayLabel))")

            Button(action: { vm.closeQuickCapture() }) {
                Image(systemName: "xmark")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(t.inkMuted)
                    .frame(width: 26, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Закрыть (Esc)")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .frame(width: 500)
        .background(t.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous).stroke(t.borderColor, lineWidth: 1))
        .compositingGroup()
        .shadow(color: Color.black.opacity(t.isLight ? 0.14 : 0.48), radius: 22, y: 10)
    }

    private var actionPickerIcon: String {
        switch vm.pendingDropMediaKind {
        case .book: return "book.closed"
        case .video: return "film"
        case .audio: return "waveform"
        case .image: return "photo"
        case .other: return "doc"
        }
    }

    private var dropzoneCaption: String {
        if !vm.isDropTargetHovered {
            switch vm.activeDragMediaKind {
            case .book(let fmt): return "Перетащи \(fmt.label) сюда"
            case .video: return "Перетащи видео сюда"
            case .audio: return "Перетащи аудио сюда"
            case .image, .other: return "Перетащи файл сюда"
            }
        }
        switch vm.activeDragMediaKind {
        case .book, .video, .audio:
            return "Отпусти, чтобы выбрать формат"
        case .image, .other:
            return "Отпусти, чтобы сохранить"
        }
    }

    private var capsuleShadowColor: Color {
        switch vm.state {
        case .error: return Color(red: 0.624, green: 0.071, blue: 0.224).opacity(0.40)
        case .success: return Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.24)
        case .dropzone where vm.isDropTargetHovered: return Color(red: 0.780, green: 0.878, blue: 0.965).opacity(0.42)
        default: return Color.black.opacity(0.52)
        }
    }

    private var satellitePill: some View {
        ZStack {
            Circle()
                .fill(Color(red: 0.055, green: 0.055, blue: 0.063))
                .frame(width: 24, height: 24)
                .overlay(Circle().stroke(Color.white.opacity(0.08), lineWidth: 0.6))
            Circle()
                .stroke(
                    LinearGradient(
                        colors: isErrorState
                            ? [Color(red: 0.624, green: 0.071, blue: 0.224), Color(red: 0.984, green: 0.443, blue: 0.522)]
                            : [Color(red: 0.945, green: 0.788, blue: 0.867), Color(red: 0.780, green: 0.878, blue: 0.965), Color(red: 0.765, green: 0.925, blue: 0.875)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.5
                )
                .frame(width: 11.5, height: 11.5)
            Circle()
                .fill(isErrorState ? Color(red: 0.984, green: 0.443, blue: 0.522) : Color(red: 0.97, green: 0.96, blue: 0.94))
                .frame(width: 3.4, height: 3.4)
        }
        .compositingGroup()
        .shadow(color: Color.black.opacity(0.40), radius: 8, y: 3)
        .onTapGesture { vm.toggleOnline() }
    }

    private var isErrorState: Bool {
        if case .error = vm.state { return true }
        return false
    }

    private func agentLevelColor(_ level: AgentNotificationLevel) -> Color {
        switch level {
        case .success: return Color(red: 0.36, green: 0.88, blue: 0.58)
        case .warning: return Color(red: 0.98, green: 0.68, blue: 0.24)
        case .error: return Color(red: 0.99, green: 0.48, blue: 0.54)
        case .question: return Color(red: 0.72, green: 0.56, blue: 0.98)
        case .info: return Color(red: 0.56, green: 0.80, blue: 0.99)
        }
    }

    private func triggerErrorRecoil() {
        let offsets: [(Double, CGFloat)] = [(0.0, -6), (0.055, 4), (0.11, -2), (0.165, 0)]
        for (delay, val) in offsets {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                withAnimation(.easeOut(duration: 0.05)) { vm.errorShakeOffset = val }
            }
        }
    }
}

/// 5-bar trailing audio meter for unified command capsule (2px width, 5px step, 3...18px height, breathing gently in silence).
private struct CompactListeningBars: View {
    @ObservedObject var vm: IslandViewModel

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { tl in
            let nowSec = tl.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                let count = 5
                let step: CGFloat = 5.0
                let barW: CGFloat = 2.0
                let startX = (size.width - CGFloat(count - 1) * step) / 2.0
                let cy = size.height / 2.0
                let sampleIndices = [1, 3, 5, 3, 1]

                for i in 0..<count {
                    let bIdx = sampleIndices[i]
                    let live = bIdx < vm.audioBands.count ? Double(vm.audioBands[bIdx]) : 0.0
                    let breath = 0.03 + 0.04 * (0.5 + 0.5 * sin(nowSec * 3.4 + Double(i) * 0.9))
                    let lvl = min(1.0, max(breath, live))
                    let h = 3.0 + CGFloat(lvl) * 15.0
                    let x = startX + CGFloat(i) * step
                    let rect = CGRect(x: x - barW / 2.0, y: cy - h / 2.0, width: barW, height: h)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: 1.0),
                        with: .color(Color(red: 0.95, green: 0.94, blue: 0.92).opacity(0.28 + lvl * 0.72))
                    )
                }
            }
        }
    }
}
