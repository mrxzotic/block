import AppKit
import JarvisCore
import SwiftUI

/// Full-pane editorial Day % & Context Telemetry workspace (`SidebarDestination.day`).
/// Strictly adheres to 8pt Grid, ThemeTokens (Nothing / System / Mono), and zero `@State` macro.
public struct DayTelemetryWorkspaceView: View {
    @ObservedObject var vm: IslandViewModel
    @ObservedObject private var pulse = AmbientPulseEngine.shared

    private var t: ThemeTokens {
        ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark)
    }

    public init(vm: IslandViewModel) {
        self.vm = vm
    }

    public var body: some View {
        let ledger = pulse.selectedDayLedger
        let isToday = (pulse.selectedDayKey == pulse.todayLedger.dateKey)

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                headerRow(isToday: isToday)
                heroSummaryCard(ledger: ledger, isToday: isToday)

                HStack(alignment: .top, spacing: Grid.gutter) {
                    appsColumnCard(ledger: ledger)
                        .frame(maxWidth: 340)

                    visitedContextsColumnCard(ledger: ledger)
                        .frame(maxWidth: .infinity)
                }

                radarSignalsCard()
            }
            .padding(.horizontal, Grid.pageMargin)
            .padding(.top, 24)
            .padding(.bottom, Grid.pageMargin)
            .frame(maxWidth: 980, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    // MARK: - Header + Day Switcher

    private func headerRow(isToday: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(t.formatPageTitle("День"))
                .font(t.pageTitleFont())
                .tracking(vm.designKit == .nothing ? 1.2 : (vm.designKit == .system ? -0.3 : 0))
                .foregroundColor(t.inkPrimary)

            if isToday && !pulse.liveNowApp.isEmpty {
                HStack(spacing: 6) {
                    Circle()
                        .fill(pulse.isUserIdleAFK ? t.inkMuted : pulse.liveNowCategory.swiftUIColor)
                        .frame(width: 6, height: 6)
                    Text(pulse.isUserIdleAFK
                         ? "Пауза (AFK)"
                         : "\(pulse.liveNowApp) · \(pulse.liveNowCategory.shortTitle)")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(t.inkSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(t.fieldBG)
                .clipShape(Capsule())
            }

            Spacer()

            // Date selector pills (Сегодня / Вчера / recent days)
            let days = Array(pulse.availableDayKeys.prefix(4))
            if days.count > 1 {
                HStack(spacing: 3) {
                    ForEach(days, id: \.self) { key in
                        let active = (pulse.selectedDayKey == key)
                        Button(action: {
                            pulse.selectDay(key)
                            vm.sound.play(.capture)
                        }) {
                            Text(pulse.displayLabel(forDayKey: key))
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                .foregroundColor(active ? t.primaryButtonFG : t.inkSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 26)
                                .background(active ? t.primaryButtonBG : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
            }

            Button(action: {
                NSWorkspace.shared.open(LocalDashboardServer.dashboardURL)
            }) {
                HStack(spacing: 5) {
                    Text("Дашборд ⌘T")
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(t.inkSecondary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Hero Card: Total Time, 100% Stacked Context Bar, Category % Grid & 24h Ribbon

    private func heroSummaryCard(ledger: DayTelemetryLedger, isToday: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(DayDurationFormatter.hero(ledger.totalSeconds))
                    .font(.system(size: 28, weight: .semibold, design: vm.designKit == .mono ? .monospaced : .default))
                    .monospacedDigit()
                    .foregroundColor(t.inkPrimary)

                Text("Глубокий фокус \(ledger.deepFocusPercent)%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(t.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(t.fieldBG)
                    .clipShape(Capsule())

                Spacer()

                if isToday {
                    Button(action: {
                        vm.openCommandBar(startInWebMode: true)
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "globe")
                                .font(.system(size: 11, weight: .medium))
                            Text("Поиск в интернете ⇥")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(t.inkSecondary)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(t.fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            // Signature 14pt 100% Stacked Proportion Bar
            DayPercentBarView(ledger: ledger, barHeight: 14)

            // Context % Legend Chips
            let cats = ledger.sortedCategories
            if cats.isEmpty {
                Text("Активность собирается в реальном времени при переключении окон и вкладок (AFK паузы автоматически исключаются).")
                    .font(.system(size: 12.5))
                    .foregroundColor(t.inkMuted)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(minimum: 180), spacing: 12),
                        GridItem(.flexible(minimum: 180), spacing: 12),
                        GridItem(.flexible(minimum: 180), spacing: 12)
                    ],
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(cats, id: \.category.id) { item in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(item.category.swiftUIColor)
                                .frame(width: 8, height: 8)

                            Text(item.category.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundColor(t.inkPrimary)
                                .lineLimit(1)

                            Spacer(minLength: 4)

                            Text("\(Int(round(item.percent)))%")
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(t.inkPrimary)

                            Text(DayDurationFormatter.compact(item.seconds))
                                .font(.system(size: 11.5, design: .monospaced))
                                .monospacedDigit()
                                .foregroundColor(t.inkMuted)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(t.fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))
                    }
                }
            }

            KitDivider(tokens: t)

            // 24-Hour (48 Half-Hour) Activity Ribbon
            VStack(alignment: .leading, spacing: 6) {
                let maxSlotSec = max(60.0, ledger.slots.map { $0.values.reduce(0, +) }.max() ?? 60.0)
                HStack(alignment: .bottom, spacing: 2.5) {
                    ForEach(0..<min(48, ledger.slots.count), id: \.self) { idx in
                        let dict = ledger.slots[idx]
                        let slotTotal = dict.values.reduce(0, +)
                        let domCat = dict.max(by: { $0.value < $1.value }).flatMap { DayCategory(rawValue: $0.key) }
                        let frac = slotTotal > 0 ? max(0.22, min(1.0, slotTotal / maxSlotSec)) : 0.14
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(slotTotal > 0 ? (domCat?.swiftUIColor ?? t.inkSecondary) : t.fieldBG)
                            .frame(maxWidth: .infinity)
                            .frame(height: round(22.0 * CGFloat(frac)))
                    }
                }
                .frame(height: 22, alignment: .bottom)

                HStack {
                    Text("00:00")
                    Spacer()
                    Text("06:00")
                    Spacer()
                    Text("12:00")
                    Spacer()
                    Text("18:00")
                    Spacer()
                    Text("23:30")
                }
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(t.inkMuted)
            }
        }
        .padding(Grid.cardInset + 2)
        .background(t.cardBG)
        .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                .stroke(t.borderColor, lineWidth: Grid.hairline)
        )
    }

    // MARK: - Left Column: Applications (% of Day)

    private func appsColumnCard(ledger: DayTelemetryLedger) -> some View {
        let apps = Array(ledger.sortedApps.prefix(14))
        let total = max(1.0, ledger.totalSeconds)

        return VStack(alignment: .leading, spacing: Grid.labelGap) {
            HStack {
                Text(t.formatSectionLabel("Приложения"))
                    .font(t.sectionLabelFont())
                    .tracking(t.sectionLabelTracking())
                    .foregroundColor(t.inkMuted)
                Spacer()
                Text("% ДНЯ")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(t.inkMuted)
            }

            VStack(spacing: 0) {
                if apps.isEmpty {
                    Text("Нет активных приложений за выбранный день")
                        .font(.system(size: 12.5))
                        .foregroundColor(t.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 52)
                } else {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { idx, app in
                        let pct = min(100, Int(round((app.seconds / total) * 100.0)))
                        Button(action: {
                            if let p = app.appPath {
                                NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: p), configuration: NSWorkspace.OpenConfiguration())
                            }
                        }) {
                            VStack(spacing: 5) {
                                HStack(spacing: 9) {
                                    if let p = app.appPath {
                                        Image(nsImage: CommandIconCache.shared.appIcon(for: p))
                                            .resizable()
                                            .aspectRatio(contentMode: .fit)
                                            .frame(width: 20, height: 20)
                                    } else {
                                        Circle()
                                            .fill(app.dominantCategory.swiftUIColor)
                                            .frame(width: 8, height: 8)
                                            .frame(width: 20, height: 20)
                                    }

                                    Text(app.appName)
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundColor(t.inkPrimary)
                                        .lineLimit(1)

                                    Spacer(minLength: 6)

                                    Text("\(pct)%")
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundColor(t.inkPrimary)

                                    Text(DayDurationFormatter.compact(app.seconds))
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundColor(t.inkMuted)
                                        .frame(width: 58, alignment: .trailing)
                                }

                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule().fill(t.fieldBG).frame(height: 4)
                                        Capsule()
                                            .fill(app.dominantCategory.swiftUIColor)
                                            .frame(width: max(4, geo.size.width * CGFloat(pct) / 100.0), height: 4)
                                    }
                                }
                                .frame(height: 4)
                            }
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if idx < apps.count - 1 {
                            KitDivider(tokens: t)
                        }
                    }
                }
            }
            .padding(.horizontal, Grid.cardInset)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(t.borderColor, lineWidth: Grid.hairline)
            )
        }
    }

    // MARK: - Right Column: Visited Pages, Docs & Windows ("Куда заходил · Что читал")

    private func visitedContextsColumnCard(ledger: DayTelemetryLedger) -> some View {
        let contexts = Array(ledger.meaningfulContexts.prefix(20))
        let total = max(1.0, ledger.totalSeconds)

        return VStack(alignment: .leading, spacing: Grid.labelGap) {
            HStack {
                Text(t.formatSectionLabel("Куда заходил · Что читал"))
                    .font(t.sectionLabelFont())
                    .tracking(t.sectionLabelTracking())
                    .foregroundColor(t.inkMuted)
                Spacer()
                Text("ВРЕМЯ")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundColor(t.inkMuted)
            }

            VStack(spacing: 0) {
                if contexts.isEmpty {
                    Text("Открой статью в браузере, репозиторий или рабочий документ - здесь появятся страницы и время чтения.")
                        .font(.system(size: 12.5))
                        .foregroundColor(t.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 16)
                } else {
                    ForEach(Array(contexts.enumerated()), id: \.element.id) { idx, ctx in
                        let pct = min(100, Int(round((ctx.seconds / total) * 100.0)))
                        HStack(spacing: 10) {
                            Button(action: { vm.activateVisitedContext(ctx) }) {
                                HStack(spacing: 10) {
                                    if !ctx.domain.isEmpty {
                                        RadarFaviconTile(domain: ctx.domain, kind: .event, size: 20)
                                    } else if let p = ctx.appPath {
                                        Image(nsImage: CommandIconCache.shared.appIcon(for: p))
                                            .resizable()
                                            .aspectRatio(contentMode: .fit)
                                            .frame(width: 18, height: 18)
                                            .frame(width: 20, height: 20)
                                    } else {
                                        Circle()
                                            .fill(ctx.category.swiftUIColor)
                                            .frame(width: 7, height: 7)
                                            .frame(width: 20)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ctx.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundColor(t.inkPrimary)
                                            .lineLimit(1)

                                        HStack(spacing: 6) {
                                            Text(ctx.domain.isEmpty ? ctx.appName : "\(ctx.domain) · \(ctx.appName)")
                                                .font(.system(size: 11.5))
                                                .foregroundColor(t.inkMuted)
                                                .lineLimit(1)
                                            Text("· \(ctx.category.shortTitle)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(t.inkSecondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer(minLength: 8)

                                    Text("\(pct)%")
                                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundColor(t.inkSecondary)

                                    Text(DayDurationFormatter.compact(ctx.seconds))
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .monospacedDigit()
                                        .foregroundColor(t.inkMuted)
                                        .frame(width: 56, alignment: .trailing)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            // 1-click bookmark into ~/Block vault
                            Button(action: {
                                let noteBody = ctx.urlString.map { "\(ctx.title)\n\($0)\nКонтекст: \(ctx.category.title) (\(DayDurationFormatter.compact(ctx.seconds)))" }
                                    ?? "\(ctx.title) (\(ctx.appName) · \(DayDurationFormatter.compact(ctx.seconds)))"
                                vm.captureTextItem(noteBody, showOverlayFeedback: false)
                                vm.showSettingsToast("Сохранено в Block · \(String(ctx.title.prefix(24)))")
                            }) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(t.inkMuted)
                                    .frame(width: 24, height: 24)
                                    .background(t.fieldBG)
                                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Сохранить страницу в Block")
                        }
                        .frame(height: 52)

                        if idx < contexts.count - 1 {
                            KitDivider(tokens: t)
                        }
                    }
                }
            }
            .padding(.horizontal, Grid.cardInset)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(t.borderColor, lineWidth: Grid.hairline)
            )
        }
    }

    // MARK: - Full-Width Lively Builder Radar Card (Models, Tool Releases & Significant Events)

    private func radarSignalsCard() -> some View {
        let signals = Array(pulse.filteredRadarSignals.prefix(12))

        return VStack(alignment: .leading, spacing: Grid.labelGap) {
            HStack(spacing: 10) {
                Text(t.formatSectionLabel("Радар · Модели, тулзы и релизы"))
                    .font(t.sectionLabelFont())
                    .tracking(t.sectionLabelTracking())
                    .foregroundColor(t.inkMuted)

                Spacer()

                HStack(spacing: 3) {
                    ForEach(RadarFilterTab.allCases) { fTab in
                        let active = (pulse.radarFilter == fTab)
                        Button(action: {
                            pulse.radarFilter = fTab
                            vm.sound.play(.capture)
                        }) {
                            Text(fTab.title)
                                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                                .foregroundColor(active ? t.primaryButtonFG : t.inkSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 24)
                                .background(active ? t.primaryButtonBG : Color.clear)
                                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 4 : 8, style: .continuous))

                Button(action: {
                    pulse.refreshRadarNow()
                    vm.sound.play(.capture)
                }) {
                    Text(pulse.isRefreshingRadar ? "Обновляю…" : "Обновить")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(t.inkSecondary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(t.fieldBG)
                        .clipShape(RoundedRectangle(cornerRadius: min(7, t.controlRadius), style: .continuous))
                }
                .buttonStyle(.plain)
            }

            VStack(spacing: 0) {
                if signals.isEmpty {
                    Text(pulse.isRefreshingRadar
                         ? "Загружаю свежие выходы моделей, релизы тулзов и сигналы…"
                         : "Нет сигналов в выбранной категории. Добавь @канал, «gh owner/repo» или «следи https://…» через ⌘ Space.")
                        .font(.system(size: 12.5))
                        .foregroundColor(t.inkMuted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 18)
                } else {
                    ForEach(Array(signals.enumerated()), id: \.element.id) { idx, sig in
                        HStack(spacing: 12) {
                            Button(action: {
                                if let u = URL(string: sig.urlString) {
                                    vm.sound.play(.capture)
                                    NSWorkspace.shared.open(u)
                                }
                            }) {
                                HStack(spacing: 12) {
                                    RadarFaviconTile(domain: sig.domain, kind: sig.kind, size: 24)

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(sig.kind.badgeLabel)
                                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                                .foregroundColor(sig.kind.swiftUIColor)
                                                .padding(.horizontal, 5.5)
                                                .padding(.vertical, 1.5)
                                                .background(sig.kind.swiftUIColor.opacity(0.14))
                                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

                                            Text(sig.sourceLabel)
                                                .font(.system(size: 11.5, weight: .medium))
                                                .foregroundColor(t.inkSecondary)
                                                .lineLimit(1)

                                            if !sig.metricBadge.isEmpty {
                                                Text("· \(sig.metricBadge)")
                                                    .font(.system(size: 11, design: .monospaced))
                                                    .foregroundColor(t.inkMuted)
                                                    .lineLimit(1)
                                            }

                                            Spacer(minLength: 8)

                                            Text(SmartClipboardDecoder.relativeRussian(from: sig.publishedAt))
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(t.inkMuted)
                                                .lineLimit(1)
                                        }

                                        Text(sig.title)
                                            .font(.system(size: 13.5, weight: .medium))
                                            .foregroundColor(t.inkPrimary)
                                            .lineLimit(1)

                                        if !sig.summary.isEmpty {
                                            Text(sig.summary)
                                                .font(.system(size: 12))
                                                .foregroundColor(t.inkMuted)
                                                .lineLimit(1)
                                        }
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button(action: {
                                if vm.saveRadarSignalToVault(id: sig.id) {
                                    vm.showSettingsToast("Сохранено в Block · \(sig.sourceLabel)")
                                }
                            }) {
                                Image(systemName: sig.savedToVault ? "checkmark" : "plus")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(sig.savedToVault ? sig.kind.swiftUIColor : t.inkMuted)
                                    .frame(width: 24, height: 24)
                                    .background(t.fieldBG)
                                    .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .help("Сохранить сигнал в Block")
                        }
                        .padding(.vertical, 11)

                        if idx < signals.count - 1 {
                            KitDivider(tokens: t)
                        }
                    }
                }
            }
            .padding(.horizontal, Grid.cardInset)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(t.borderColor, lineWidth: Grid.hairline)
            )
        }
    }
}
