import JarvisCore
import SwiftUI

/// Hosted inside native `NSSplitViewItem(sidebarWithViewController:)`.
/// AppKit provides genuine full-height macOS vibrancy behind the traffic lights automatically;
/// single 12pt left gutter and 28pt fixed rows throughout.
public struct SidebarView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject private var pulse = AmbientPulseEngine.shared

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Content categories (primary product navigation)
            VStack(spacing: 2) {
                ForEach([SidebarDestination.stream, .meetings, .day, .photos, .voice, .notes]) { dest in
                    sidebarRow(dest)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            Spacer(minLength: 16)

            // Bottom subtle divider + single Settings entry
            VStack(spacing: 8) {
                KitDivider(tokens: t)
                    .padding(.horizontal, 4)

                sidebarRow(.settings)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sidebarRow(_ dest: SidebarDestination) -> some View {
        let selected = vm.destination == dest
        let count = vm.countFor(destination: dest)

        return Button(action: { vm.setDestination(dest) }) {
            HStack(spacing: 8) {
                Image(systemName: dest.icon)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundColor(selected ? (vm.designKit == .system ? t.accentColor : t.inkPrimary) : t.inkSecondary)
                    .frame(width: 18, alignment: .center)

                Text(dest.title)
                    .font(vm.designKit == .mono
                          ? .system(size: 12.5, weight: selected ? .medium : .regular, design: .monospaced)
                          : .system(size: 13, weight: selected ? .medium : .regular))
                    .foregroundColor(selected ? t.inkPrimary : t.inkSecondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                if dest == .meetings && vm.meetingSession.isRecording {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(t.recordingColor)
                            .frame(width: 6, height: 6)
                        if let doc = vm.meetingSession.currentDocument {
                            LiveMeetingTimerText(
                                clock: vm.meetingSession.clock,
                                fallbackSeconds: doc.durationSeconds,
                                font: .system(size: 10.5, weight: .semibold, design: .monospaced),
                                color: t.recordingColor
                            )
                        }
                    }
                } else if dest == .day && pulse.todayLedger.totalSeconds >= 60 {
                    Text(DayDurationFormatter.compact(pulse.todayLedger.totalSeconds))
                        .font(.system(size: 10.5, weight: .regular, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                        .lineLimit(1)
                } else if dest != .settings && dest != .day && count > 0 {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                        .lineLimit(1)
                }

                // Single deliberate accent dot on active sidebar item in Nothing kit
                if selected && vm.designKit == .nothing {
                    Circle()
                        .fill(t.accentColor)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(selected ? t.pillSelectedBG : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
