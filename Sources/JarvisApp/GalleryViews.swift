import AppKit
import ImageIO
import JarvisCore
import SwiftUI

/// Bounded in-memory thumbnail cache for Masonry & Deck galleries (never re-decodes HEIC/PNG from disk on SwiftUI redraws!).
public final class GalleryImageCache: @unchecked Sendable {
    public static let shared = GalleryImageCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 160
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    public func thumbnail(for url: URL, maxPixel: Int = 720) -> NSImage? {
        let key = "\(url.path)#\(maxPixel)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return NSImage(contentsOf: url)
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return NSImage(contentsOf: url)
        }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(img, forKey: key, cost: cg.width * cg.height * 4)
        return img
    }
}

// MARK: - 1. Spatial Masonry / Bento Stream (Cosmos / MyMind / Nothing Hardware)

public struct MasonryStreamView: View {
    @ObservedObject var vm: IslandViewModel

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public var body: some View {
        GeometryReader { geo in
            let availW = max(320, geo.size.width - Grid.pageMargin * 2)
            let cols = availW >= 960 ? 4 : (availW >= 620 ? 3 : 2)

            if vm.hits.isEmpty {
                emptyStage
            } else {
                ScrollView {
                    MasonryLayout(columns: cols, spacing: Grid.gutter) {
                        ForEach(vm.hits) { hit in
                            masonryCard(hit)
                        }
                    }
                    .padding(.horizontal, Grid.pageMargin)
                    .padding(.top, 20)
                    .padding(.bottom, 40)
                }
            }
        }
    }

    @ViewBuilder
    private func masonryCard(_ hit: SearchHit) -> some View {
        switch hit.kind {
        case .image:
            imageTile(hit)
        case .voice:
            voiceCassetteCard(hit)
        default:
            textIndexCard(hit)
        }
    }

    /// Pure full-bleed photo tile in natural aspect ratio (zero "Изображение" spam, zero hashtag clutter!)
    private func imageTile(_ hit: SearchHit) -> some View {
        let imgURL = hit.assetRelativePath.flatMap { vm.assetURL(forRelativePath: $0) }
        let nsImg = imgURL.flatMap { GalleryImageCache.shared.thumbnail(for: $0, maxPixel: 720) }
        let aspect: CGFloat = {
            guard let img = nsImg, img.size.height > 0 else { return 1.0 }
            let raw = img.size.width / img.size.height
            return min(1.75, max(0.62, raw))
        }()

        return Button(action: { vm.openQuickLook(for: hit) }) {
            Group {
                if let nsImg {
                    Color.clear
                        .aspectRatio(aspect, contentMode: .fit)
                        .overlay(
                            Image(nsImage: nsImg)
                                .resizable()
                                .scaledToFill()
                        )
                        .clipped()
                } else {
                    Rectangle()
                        .fill(t.cardBG)
                        .aspectRatio(1.0, contentMode: .fit)
                        .overlay(
                            Image(systemName: "photo")
                                .font(.system(size: 20))
                                .foregroundColor(t.inkMuted)
                        )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(t.borderColor, lineWidth: Grid.hairline)
            )
            .contentShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// Tactile hardware voice cassette slab (Teenage Engineering / Nothing aesthetic)
    private func voiceCassetteCard(_ hit: SearchHit) -> some View {
        let quote = cleanCardQuote(hit)
        return Button(action: { vm.openQuickLook(for: hit) }) {
            VStack(alignment: .leading, spacing: 14) {
                // Header: hardware pin + timestamp
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.designKit == .nothing ? t.accentColor : t.inkMuted.opacity(0.6))
                        .frame(width: 5.5, height: 5.5)
                    Text(Self.shortDate(hit.createdAt))
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                    Spacer()
                    Image(systemName: "waveform")
                        .font(.system(size: 10.5))
                        .foregroundColor(t.inkMuted)
                }

                // Deterministic procedural mini waveform silhouette
                ProceduralWaveformView(seed: hit.id, barCount: 22, color: t.inkPrimary.opacity(0.72), height: 22)

                // Spoken phrase
                Text(quote)
                    .font(vm.designKit == .mono
                          ? .system(size: 12.5, weight: .regular, design: .monospaced)
                          : .system(size: 13.5, weight: .regular))
                    .lineSpacing(3.5)
                    .foregroundColor(t.inkPrimary)
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(Grid.cardInset)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(t.borderColor, lineWidth: Grid.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Architectural typography index card (zero repeated title/body!)
    private func textIndexCard(_ hit: SearchHit) -> some View {
        let quote = cleanCardQuote(hit)
        return Button(action: { vm.openQuickLook(for: hit) }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(quote)
                    .font(vm.designKit == .mono
                          ? .system(size: 12.5, weight: .regular, design: .monospaced)
                          : .system(size: 13.5, weight: .regular))
                    .lineSpacing(4)
                    .foregroundColor(t.inkPrimary)
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack {
                    Text(Self.shortDate(hit.createdAt))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                    Spacer()
                    if hit.kind == .task {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 11))
                            .foregroundColor(t.inkMuted)
                    }
                }
            }
            .padding(Grid.cardInset)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(t.borderColor, lineWidth: Grid.hairline)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var emptyStage: some View {
        VStack(spacing: 8) {
            Spacer()
            Text(t.formatSectionLabel("Пусто"))
                .font(t.sectionLabelFont())
                .tracking(t.sectionLabelTracking())
                .foregroundColor(t.inkMuted)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func cleanCardQuote(_ hit: SearchHit) -> String {
        let sn = hit.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if sn.count > hit.title.count + 4 {
            return sn
        }
        return hit.title
    }

    private static let shortFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static func shortDate(_ d: Date) -> String { shortFmt.string(from: d) }
}

// MARK: - 2. Vinyl Record Crate / Cover-Flow Deck ("Пластинки")

public struct VinylDeckView: View {
    @ObservedObject var vm: IslandViewModel

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public var body: some View {
        if vm.hits.isEmpty {
            VStack {
                Spacer()
                Text(t.formatSectionLabel("Пусто"))
                    .font(t.sectionLabelFont())
                    .tracking(t.sectionLabelTracking())
                    .foregroundColor(t.inkMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let safeIdx = max(0, min(vm.hits.count - 1, vm.deckIndex))
            let activeHit = vm.hits[safeIdx]

            VStack(spacing: 0) {
                Spacer(minLength: 20)

                // Interactive 3D Record Crate Stage
                ZStack {
                    ForEach(visibleOffsets(center: safeIdx, total: vm.hits.count), id: \.index) { entry in
                        let hit = vm.hits[entry.index]
                        let rel = entry.offset
                        let absRel = abs(rel)
                        let scale: CGFloat = rel == 0 ? 1.0 : (absRel == 1 ? 0.84 : 0.70)
                        let xShift: CGFloat = CGFloat(rel) * (absRel == 1 ? 210 : 185)
                        let angle: Double = Double(rel) * -18.0
                        let alpha: Double = rel == 0 ? 1.0 : (absRel == 1 ? 0.62 : 0.28)

                        deckSleeve(hit, isCenter: rel == 0)
                            .scaleEffect(scale)
                            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.45)
                            .offset(x: xShift)
                            .opacity(alpha)
                            .zIndex(Double(10 - absRel))
                            .onTapGesture {
                                if rel == 0 {
                                    vm.openQuickLook(for: hit)
                                } else {
                                    vm.stepDeck(rel)
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 360)
                .animation(.spring(response: 0.30, dampingFraction: 0.86), value: safeIdx)

                Spacer(minLength: 16)

                // Minimal Bottom Transport Rail + Actions (strict 8pt grid)
                VStack(spacing: 14) {
                    // Counter & arrows
                    HStack(spacing: 20) {
                        deckStepButton("chevron.left", disabled: safeIdx <= 0) {
                            vm.stepDeck(-1)
                        }

                        Text(String(format: "%02d / %02d", safeIdx + 1, vm.hits.count))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(t.inkSecondary)
                            .frame(minWidth: 68)

                        deckStepButton("chevron.right", disabled: safeIdx >= vm.hits.count - 1) {
                            vm.stepDeck(1)
                        }
                    }

                    // Quiet action strip for active record
                    HStack(spacing: 8) {
                        deckActionPill("Открыть", icon: "arrow.up.left.and.arrow.down.right") {
                            vm.openQuickLook(for: activeHit)
                        }
                        deckActionPill("Копировать", icon: "doc.on.doc") {
                            if let full = try? vm.engine.get(id: activeHit.id) {
                                vm.copyTextToClipboard(full.ocrText ?? full.body)
                            } else {
                                vm.copyTextToClipboard(activeHit.snippet)
                            }
                        }
                        deckActionPill("Finder", icon: "folder") {
                            vm.openHitInFinder(activeHit)
                        }
                        deckActionPill("Удалить", icon: "trash", destructive: true) {
                            vm.deleteSelectedHit(activeHit)
                        }
                    }
                }
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct DeckEntry {
        let index: Int
        let offset: Int
    }

    private func visibleOffsets(center: Int, total: Int) -> [DeckEntry] {
        var list: [DeckEntry] = []
        for delta in [-2, -1, 2, 1, 0] {
            let idx = center + delta
            if idx >= 0 && idx < total {
                list.append(DeckEntry(index: idx, offset: delta))
            }
        }
        return list
    }

    @ViewBuilder
    private func deckSleeve(_ hit: SearchHit, isCenter: Bool) -> some View {
        let border = isCenter ? t.inkPrimary.opacity(0.32) : t.borderColor

        if hit.kind == .image,
           let rel = hit.assetRelativePath,
           let url = vm.assetURL(forRelativePath: rel),
           let nsImg = GalleryImageCache.shared.thumbnail(for: url, maxPixel: 720) {
            // Square Vinyl Art Sleeve
            ZStack(alignment: .bottomLeading) {
                Image(nsImage: nsImg)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 320, height: 320)
                    .clipped()

                // Crisp left vinyl spine highlight
                Rectangle()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.22), Color.clear],
                            startPoint: .leading, endPoint: .trailing
                        )
                    )
                    .frame(width: 10, height: 320)
            }
            .frame(width: 320, height: 320)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(border, lineWidth: isCenter ? 1 : Grid.hairline)
            )
        } else if hit.kind == .voice {
            // Tactile Hardware Cassette Slab
            let quote = hit.snippet.count > hit.title.count + 4 ? hit.snippet : hit.title
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.designKit == .nothing ? t.accentColor : t.inkPrimary)
                            .frame(width: 6, height: 6)
                        Text(t.formatSectionLabel("Голос"))
                            .font(t.sectionLabelFont())
                            .tracking(t.sectionLabelTracking())
                            .foregroundColor(t.inkMuted)
                    }
                    Spacer()
                    Text(Self.fullDate(hit.createdAt))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                }

                ProceduralWaveformView(seed: hit.id, barCount: 34, color: t.inkPrimary.opacity(0.85), height: 38)

                Text(quote)
                    .font(vm.designKit == .mono
                          ? .system(size: 14, weight: .regular, design: .monospaced)
                          : .system(size: 16, weight: .medium))
                    .lineSpacing(5)
                    .foregroundColor(t.inkPrimary)
                    .lineLimit(5)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(width: 340, height: 260)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(border, lineWidth: isCenter ? 1 : Grid.hairline)
            )
        } else {
            // Typography Record Card
            let quote = hit.snippet.count > hit.title.count + 4 ? hit.snippet : hit.title
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(t.formatSectionLabel("Текст"))
                        .font(t.sectionLabelFont())
                        .tracking(t.sectionLabelTracking())
                        .foregroundColor(t.inkMuted)
                    Spacer()
                    Text(Self.fullDate(hit.createdAt))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                }

                KitDivider(tokens: t)

                Text(quote)
                    .font(vm.designKit == .mono
                          ? .system(size: 14, weight: .regular, design: .monospaced)
                          : .system(size: 16, weight: .regular))
                    .lineSpacing(5)
                    .foregroundColor(t.inkPrimary)
                    .lineLimit(7)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(width: 340, height: 260)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                    .stroke(border, lineWidth: isCenter ? 1 : Grid.hairline)
            )
        }
    }

    private func deckStepButton(_ symbol: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(disabled ? t.inkMuted.opacity(0.4) : t.inkPrimary)
                .frame(width: 30, height: 30)
                .background(t.fieldBG)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func deckActionPill(_ title: String, icon: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(destructive ? t.burgundyError : t.inkPrimary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(t.fieldBG)
            .clipShape(RoundedRectangle(cornerRadius: min(8, t.controlRadius), style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private static let fullFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()
    private static func fullDate(_ d: Date) -> String { fullFmt.string(from: d) }
}

// MARK: - 3. Precision Compact List (Fixed 56pt Rows, Hairline Dividers, Zero Shadows)

public struct CompactListView: View {
    @ObservedObject var vm: IslandViewModel

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public var body: some View {
        if vm.hits.isEmpty {
            VStack {
                Spacer()
                Text(t.formatSectionLabel("Пусто"))
                    .font(t.sectionLabelFont())
                    .tracking(t.sectionLabelTracking())
                    .foregroundColor(t.inkMuted)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(vm.hits.enumerated()), id: \.element.id) { idx, hit in
                        compactRow(hit)
                        if idx < vm.hits.count - 1 {
                            KitDivider(tokens: t)
                                .padding(.leading, 56)
                        }
                    }
                }
                .padding(.horizontal, Grid.pageMargin)
                .padding(.vertical, 16)
                .frame(maxWidth: Grid.settingsMaxWidth)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func compactRow(_ hit: SearchHit) -> some View {
        let title = cleanTitle(hit.title, kind: hit.kind)
        return Button(action: { vm.openQuickLook(for: hit) }) {
            HStack(spacing: 12) {
                if hit.kind == .image,
                   let rel = hit.assetRelativePath,
                   let url = vm.assetURL(forRelativePath: rel),
                   let img = NSImage(contentsOf: url) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous).stroke(t.borderColor, lineWidth: Grid.hairline))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: vm.designKit == .mono ? 3 : 6, style: .continuous)
                            .fill(t.fieldBG)
                            .frame(width: 36, height: 36)
                        Image(systemName: kindIcon(hit.kind))
                            .font(.system(size: 13))
                            .foregroundColor(t.inkSecondary)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(t.bodyFont())
                        .foregroundColor(t.inkPrimary)
                        .lineLimit(1)

                    let tags = hit.tags.filter { $0 != "image" && !$0.contains(".") }.prefix(3).map { "#\($0)" }.joined(separator: " ")
                    if !tags.isEmpty {
                        Text(tags)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(t.inkMuted)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(Self.shortDate(hit.createdAt))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(t.inkMuted)
                    .lineLimit(1)
            }
            .frame(height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func cleanTitle(_ raw: String, kind: CaptureKind) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[0-9a-fA-F_-]{14,}$"#, options: .regularExpression) != nil {
            return kind == .image ? "Фото" : trimmed
        }
        return trimmed.isEmpty ? "Запись" : trimmed
    }

    private func kindIcon(_ kind: CaptureKind) -> String {
        switch kind {
        case .voice: return "waveform"
        case .note: return "doc.text"
        case .task: return "checkmark.circle"
        case .image: return "photo"
        case .meeting: return "person.2"
        }
    }

    private static let shortFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()
    private static func shortDate(_ d: Date) -> String { shortFmt.string(from: d) }
}

// MARK: - 4. Quick Look Lightbox Overlay (Replaces Permanently Empty Right Pane!)

public struct QuickLookOverlay: View {
    @ObservedObject var vm: IslandViewModel
    let item: VaultItem

    private var t: ThemeTokens { ThemeTokens(kit: vm.designKit, surface: vm.surface, systemIsDark: vm.systemIsDark) }

    public var body: some View {
        let displayTitle = cleanTitle(item.title, kind: item.kind)
        let visibleTags = item.tags.filter { $0 != "image" && !$0.contains(".") }
        let cleanBody = cleanDetailBody(item)
        let matchingHit = vm.hits.first(where: { $0.id == item.id })

        ZStack {
            Color.black.opacity(t.isLight ? 0.28 : 0.62)
                .ignoresSafeArea()
                .onTapGesture { vm.closeQuickLook() }

            VStack(spacing: 0) {
                // Header strip
                HStack(spacing: 10) {
                    Text(Self.fullDate(item.createdAt))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(t.inkMuted)
                        .lineLimit(1)

                    Spacer()

                    HStack(spacing: 6) {
                        qlButton("doc.on.doc", help: "Копировать") {
                            vm.copyTextToClipboard(item.ocrText ?? item.body)
                        }
                        if let hit = matchingHit {
                            qlButton("folder", help: "В Finder") { vm.openHitInFinder(hit) }
                            qlButton("trash", help: "Удалить", destructive: true) { vm.deleteSelectedHit(hit) }
                        }
                        qlButton("xmark", help: "Закрыть (Esc)") { vm.closeQuickLook() }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)

                KitDivider(tokens: t)

                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if item.kind != .image || displayTitle != "Фото" {
                            Text(displayTitle)
                                .font(.system(size: 18, weight: .semibold, design: vm.designKit == .mono ? .monospaced : .default))
                                .foregroundColor(t.inkPrimary)
                                .textSelection(.enabled)
                        }

                        if let imgURL = vm.assetURL(for: item), let nsImg = NSImage(contentsOf: imgURL) {
                            Image(nsImage: nsImg)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(maxWidth: 540, maxHeight: 380)
                                .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous)
                                        .stroke(t.borderColor, lineWidth: Grid.hairline)
                                )
                        }

                        if !cleanBody.isEmpty && cleanBody != displayTitle {
                            Text(cleanBody)
                                .font(t.bodyFont())
                                .lineSpacing(5)
                                .foregroundColor(t.inkPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if let ocr = item.ocrText, !ocr.isEmpty {
                            VStack(alignment: .leading, spacing: Grid.labelGap) {
                                HStack {
                                    Text(t.formatSectionLabel("Текст на фото"))
                                        .font(t.sectionLabelFont())
                                        .tracking(t.sectionLabelTracking())
                                        .foregroundColor(t.inkMuted)
                                    Spacer()
                                    Button("Копировать") { vm.copyTextToClipboard(ocr) }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(t.inkPrimary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(t.fieldBG)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                }
                                Text(ocr)
                                    .font(t.bodyFont())
                                    .lineSpacing(4)
                                    .foregroundColor(t.inkSecondary)
                                    .textSelection(.enabled)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(t.fieldBG)
                                    .clipShape(RoundedRectangle(cornerRadius: t.cardRadius, style: .continuous))
                            }
                        }

                        if !visibleTags.isEmpty {
                            TagFlowLayout(hSpacing: 6, vSpacing: 6) {
                                ForEach(visibleTags, id: \.self) { tag in
                                    Text("#\(tag)")
                                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                                        .foregroundColor(t.inkSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(t.fieldBG)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                    }
                    .padding(24)
                }
            }
            .frame(maxWidth: 600, maxHeight: 540)
            .background(t.cardBG)
            .clipShape(RoundedRectangle(cornerRadius: t.cardRadius + 2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: t.cardRadius + 2, style: .continuous)
                    .stroke(t.borderColor, lineWidth: 1)
            )
            .padding(32)
        }
        .transition(.opacity)
    }

    private func qlButton(_ symbol: String, help: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundColor(destructive ? t.burgundyError : t.inkSecondary)
                .frame(width: 26, height: 26)
                .background(t.fieldBG)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func cleanTitle(_ raw: String, kind: CaptureKind) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"^[0-9a-fA-F_-]{14,}$"#, options: .regularExpression) != nil {
            return kind == .image ? "Фото" : trimmed
        }
        return trimmed.isEmpty ? "Фото" : trimmed
    }

    private func cleanDetailBody(_ item: VaultItem) -> String {
        let stripped = item.body
            .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]+\)\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*<!--[^>]*-->"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if item.kind == .image && stripped.hasPrefix("Сохранено изображение") {
            return ""
        }
        return stripped
    }

    private static let fullFmt: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()
    private static func fullDate(_ d: Date) -> String { fullFmt.string(from: d) }
}

// MARK: - Deterministic Procedural Voice Waveform Silhouette

public struct ProceduralWaveformView: View {
    let seed: String
    let barCount: Int
    let color: Color
    let height: CGFloat

    public var body: some View {
        let bars = computeBars()
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<bars.count, id: \.self) { i in
                Capsule(style: .continuous)
                    .fill(color)
                    .frame(width: 2.5, height: max(3, bars[i] * height))
            }
        }
        .frame(height: height, alignment: .center)
    }

    private func computeBars() -> [CGFloat] {
        var h: UInt64 = 14695981039346656037
        for b in seed.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        var out: [CGFloat] = []
        out.reserveCapacity(barCount)
        for i in 0..<barCount {
            h = h &* 6364136223846793005 &+ 1442695040888963407
            let rand = Double((h >> 33) & 0xFFFF) / 65535.0
            let pos = Double(i) / Double(max(1, barCount - 1))
            let envelope = sin(pos * .pi)
            let amp = 0.18 + (0.28 + 0.54 * rand) * (0.45 + 0.55 * envelope)
            out.append(CGFloat(min(1.0, amp)))
        }
        return out
    }
}
