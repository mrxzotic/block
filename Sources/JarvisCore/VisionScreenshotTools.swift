import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

public struct SpatialTextCell: Equatable, Sendable {
    public let text: String
    /// Normalized left X in `0...1` (0 = left edge).
    public let minX: Double
    /// Normalized right X in `0...1`.
    public let maxX: Double
    /// Normalized top-down center Y in `0...1` (0 = top edge, 1 = bottom edge).
    public let centerY: Double
    /// Normalized height in `0...1`.
    public let height: Double

    public var centerX: Double { (minX + maxX) * 0.5 }
    public var width: Double { max(0.0001, maxX - minX) }

    public init(text: String, minX: Double, maxX: Double, centerY: Double, height: Double) {
        self.text = text
        self.minX = minX
        self.maxX = maxX
        self.centerY = centerY
        self.height = height
    }
}

public struct TableOCRResult: Equatable, Sendable {
    public let tsv: String
    public let rowCount: Int
    public let columnCount: Int
    public let grid: [[String]]

    public var isEmpty: Bool { rowCount == 0 || columnCount == 0 || tsv.isEmpty }
}

public struct PIIMatch: Equatable, Sendable {
    public let kind: String
    public let range: Range<String.Index>
    public let matchedText: String
}

public struct PIIRedactionResult: Sendable {
    public let pngData: Data
    public let cgImage: CGImage
    public let redactedCount: Int
    public let matchedKinds: Set<String>
}

public struct ScreenMathSummary: Equatable, Sendable {
    public let count: Int
    public let sum: Double
    public let average: Double
    public let min: Double
    public let max: Double
    public let values: [Double]
    public let formattedSum: String
    public let copyValue: String
}

/// 100% local Apple Vision & CoreImage screenshot intelligence:
/// 1) Spatial X/Y Table OCR -> TSV (Google Sheets / Excel `⌘V` ready, handles sparse cells & multi-space rows)
/// 2) Deterministic PII Redactor (API keys, JWTs, secrets, emails, phones, Luhn bank cards -> irreversible pixelate+block)
/// 3) Foreground Subject Cutout (`VNGenerateForegroundInstanceMaskRequest` -> cropped transparent 32-bit PNG)
/// 4) Screen Number Extractor & Sum Calculator ("посчитай сумму")
public enum VisionScreenshotTools {

    // MARK: - 1. Spatial Table OCR -> TSV

    public static func extractTableTSV(from cgImage: CGImage) -> TableOCRResult {
        let cells = recognizeSpatialCells(in: cgImage)
        return reconstructTable(from: cells)
    }

    public static func extractTableTSV(from url: URL) -> TableOCRResult {
        guard let cg = loadCGImage(from: url) else {
            return TableOCRResult(tsv: "", rowCount: 0, columnCount: 0, grid: [])
        }
        return extractTableTSV(from: cg)
    }

    public static func extractCleanOCRText(from cgImage: CGImage) -> String {
        let cells = recognizeSpatialCells(in: cgImage, splitMultiSpaceColumns: false)
        guard !cells.isEmpty else { return "" }
        let rows = clusterRows(cells)
        return rows.map { row in
            row.sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: " ")
        }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recognizes text observations and splits single observations that span multiple visual columns
    /// (e.g. `"Январь   120 000   84%"` or tab/pipe separated segments) using sub-range Vision bounding boxes.
    public static func recognizeSpatialCells(in cgImage: CGImage, splitMultiSpaceColumns: Bool = true) -> [SpatialTextCell] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let observations = request.results ?? []
        let aspectHeightOverWidth = CGFloat(cgImage.height) / CGFloat(max(1, cgImage.width))
        var cells: [SpatialTextCell] = []
        cells.reserveCapacity(observations.count * 2)

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }

            if splitMultiSpaceColumns, let splitRanges = splitColumnSubranges(in: top.string), splitRanges.count > 1 {
                for r in splitRanges {
                    let subText = sanitizeCellText(String(top.string[r]))
                    guard !subText.isEmpty else { continue }
                    if let subBox = try? top.boundingBox(for: r)?.boundingBox, subBox.width > 0 {
                        cells.append(makeCell(text: subText, visionBox: subBox))
                    } else {
                        cells.append(makeCell(text: subText, visionBox: obs.boundingBox))
                    }
                }
            } else if splitMultiSpaceColumns,
                      let gapSplit = splitByLargeCharacterGaps(
                          candidate: top,
                          fallbackBox: obs.boundingBox,
                          in: cgImage,
                          aspectHeightOverWidth: aspectHeightOverWidth
                      ),
                      gapSplit.count > 1 {
                cells.append(contentsOf: gapSplit)
            } else {
                let clean = sanitizeCellText(raw)
                if !clean.isEmpty {
                    cells.append(makeCell(text: clean, visionBox: obs.boundingBox))
                }
            }
        }
        return cells
    }

    private static func makeCell(text: String, visionBox: CGRect) -> SpatialTextCell {
        let topDownY = 1.0 - Double(visionBox.midY)
        return SpatialTextCell(
            text: text,
            minX: Double(visionBox.minX),
            maxX: Double(visionBox.maxX),
            centerY: topDownY,
            height: max(0.004, Double(visionBox.height))
        )
    }

    private static func splitColumnSubranges(in text: String) -> [Range<String.Index>]? {
        // Split on >=2 consecutive spaces, tabs, or explicit pipe separators ` | `
        guard let rx = try? NSRegularExpression(pattern: #"(?:\t+|\s{2,}|\s+\|\s+)"#) else { return nil }
        let ns = text as NSString
        let matches = rx.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }

        var out: [Range<String.Index>] = []
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                let segNS = NSRange(location: cursor, length: m.range.location - cursor)
                if let r = Range(segNS, in: text), !text[r].trimmingCharacters(in: .whitespaces).isEmpty {
                    out.append(r)
                }
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            let tailNS = NSRange(location: cursor, length: ns.length - cursor)
            if let r = Range(tailNS, in: text), !text[r].trimmingCharacters(in: .whitespaces).isEmpty {
                out.append(r)
            }
        }
        return out.count > 1 ? out : nil
    }

    private static func splitByLargeCharacterGaps(
        candidate: VNRecognizedText,
        fallbackBox: CGRect,
        in cgImage: CGImage? = nil,
        aspectHeightOverWidth: CGFloat = 1.0
    ) -> [SpatialTextCell]? {
        let s = candidate.string
        let words = s.split(omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
        guard words.count >= 2 && words.count <= 64 else { return nil }

        var wordBoxes: [(text: String, box: CGRect)] = []
        wordBoxes.reserveCapacity(words.count)
        for w in words {
            let r = w.startIndex..<w.endIndex
            guard let rect = try? candidate.boundingBox(for: r)?.boundingBox, rect.width > 0 else { return nil }
            wordBoxes.append((String(w), rect))
        }

        // Apple Vision's `boundingBox(for: wordRange)` stretches `word[i].maxX` across trailing whitespace right up to `word[i+1].minX`.
        // When `cgImage` is available, measure the true horizontal background-only pixel gap between `word[i].minX` and `word[i+1].minX`!
        let pixelSplitBeforeWord: [Bool]? = cgImage.flatMap { measureInterWordColumnSplits(wordBoxes: wordBoxes, obsBox: fallbackBox, cgImage: $0) }

        let totalChars = max(1, wordBoxes.reduce(0) { $0 + $1.text.count })
        let totalWordWidth = wordBoxes.reduce(CGFloat(0)) { $0 + $1.box.width }
        let avgCharW = max(0.002, totalWordWidth / CGFloat(totalChars))
        let boxHeightInNormX = fallbackBox.height * max(0.02, min(8.0, aspectHeightOverWidth))
        let columnGapThreshold = max(avgCharW * 1.65, boxHeightInNormX * 0.72)

        var groups: [(texts: [String], minX: CGFloat, maxX: CGFloat, midY: CGFloat, h: CGFloat)] = []
        for (idx, wb) in wordBoxes.enumerated() {
            if var last = groups.last {
                let gap = wb.box.minX - last.maxX
                let isPixelColumnSplit = (pixelSplitBeforeWord != nil && idx < pixelSplitBeforeWord!.count && pixelSplitBeforeWord![idx])
                if isPixelColumnSplit || gap >= columnGapThreshold {
                    groups.append(([wb.text], wb.box.minX, wb.box.maxX, wb.box.midY, wb.box.height))
                } else {
                    last.texts.append(wb.text)
                    last.maxX = max(last.maxX, wb.box.maxX)
                    groups[groups.count - 1] = last
                }
            } else {
                groups.append(([wb.text], wb.box.minX, wb.box.maxX, wb.box.midY, wb.box.height))
            }
        }

        guard groups.count > 1 else { return nil }
        return groups.map { g in
            SpatialTextCell(
                text: sanitizeCellText(g.texts.joined(separator: " ")),
                minX: Double(g.minX),
                maxX: Double(g.maxX),
                centerY: 1.0 - Double(g.midY),
                height: max(0.004, Double(g.h))
            )
        }
    }

    /// Polarity-invariant (Light & Dark mode) horizontal ink-gap analyzer over `obsBox` pixels:
    /// Distinguishes single-space thousands (`"450 000"`, blank run ~0.7..0.9x glyph ink height)
    /// from separate visual table columns (`"100   200"` or `"Пароль   Secret"`, blank run >= 1.18x glyph ink height).
    private static func measureInterWordColumnSplits(
        wordBoxes: [(text: String, box: CGRect)],
        obsBox: CGRect,
        cgImage: CGImage
    ) -> [Bool]? {
        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        guard imgW >= 16, imgH >= 8 else { return nil }

        // Convert Vision bottom-left normalized `obsBox` to top-left CGImage pixel rect
        let cropRect = CGRect(
            x: max(0, floor(obsBox.minX * imgW)),
            y: max(0, floor((1.0 - obsBox.maxY) * imgH)),
            width: min(imgW, ceil(obsBox.width * imgW)),
            height: min(imgH, ceil(obsBox.height * imgH))
        ).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))

        let cw = Int(cropRect.width)
        let ch = Int(cropRect.height)
        guard cw >= 12, ch >= 6, cw <= 4096, ch <= 512,
              let cropped = cgImage.cropping(to: cropRect) else {
            return nil
        }

        var gray = [UInt8](repeating: 0, count: cw * ch)
        let graySpace = CGColorSpaceCreateDeviceGray()
        let renderedOK: Bool = gray.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: cw,
                      height: ch,
                      bitsPerComponent: 8,
                      bytesPerRow: cw,
                      space: graySpace,
                      bitmapInfo: CGImageAlphaInfo.none.rawValue
                  ) else {
                return false
            }
            ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: cw, height: ch))
            return true
        }
        guard renderedOK else { return nil }

        var colContrast = [Int](repeating: 0, count: cw)
        var maxColContrast = 0
        for x in 0..<cw {
            var lo = 255
            var hi = 0
            var idx = x
            for _ in 0..<ch {
                let v = Int(gray[idx])
                if v < lo { lo = v }
                if v > hi { hi = v }
                idx += cw
            }
            let c = hi - lo
            colContrast[x] = c
            if c > maxColContrast { maxColContrast = c }
        }
        guard maxColContrast >= 24 else { return nil }

        let inkGate = max(18, Int(Double(maxColContrast) * 0.22))
        var hasInkCol = [Bool](repeating: false, count: cw)
        for x in 0..<cw {
            hasInkCol[x] = colContrast[x] >= inkGate
        }

        // Measure true vertical glyph ink height inside crop
        var topInkY = ch
        var botInkY = -1
        for y in 0..<ch {
            var lo = 255
            var hi = 0
            let rowStart = y * cw
            for x in 0..<cw {
                let v = Int(gray[rowStart + x])
                if v < lo { lo = v }
                if v > hi { hi = v }
            }
            if (hi - lo) >= inkGate {
                if y < topInkY { topInkY = y }
                if y > botInkY { botInkY = y }
            }
        }
        let inkHeight = (botInkY >= topInkY) ? max(6, botInkY - topInkY + 1) : max(6, Int(round(Double(ch) * 0.65)))
        let minColumnBlankPixels = max(6, Int(ceil(Double(inkHeight) * 1.18)))

        var splits = [Bool](repeating: false, count: wordBoxes.count)
        for i in 1..<wordBoxes.count {
            let prevStartX = max(0, min(cw - 1, Int(floor((wordBoxes[i - 1].box.minX * imgW) - cropRect.minX))))
            let nextStartX = max(0, min(cw - 1, Int(ceil((wordBoxes[i].box.minX * imgW) - cropRect.minX))))
            let scanHi = min(cw - 1, nextStartX + max(3, inkHeight / 3))
            guard scanHi > prevStartX + 2 else { continue }

            // Advance past at least one ink column of `prev` word, then find the widest continuous blank run before `next` word's ink
            var firstInk = prevStartX
            while firstInk < scanHi && !hasInkCol[firstInk] { firstInk += 1 }
            var bestBlankRun = 0
            var curBlank = 0
            var seenGapBeforeNextInk = 0
            for x in firstInk...scanHi {
                if !hasInkCol[x] {
                    curBlank += 1
                    if curBlank > bestBlankRun { bestBlankRun = curBlank }
                } else {
                    if curBlank > seenGapBeforeNextInk {
                        seenGapBeforeNextInk = curBlank
                    }
                    curBlank = 0
                }
            }
            let effectiveBlank = max(seenGapBeforeNextInk, (nextStartX > firstInk && !hasInkCol[nextStartX]) ? curBlank : seenGapBeforeNextInk)
            if effectiveBlank >= minColumnBlankPixels {
                splits[i] = true
            }
        }
        return splits
    }

    /// Pure deterministic X/Y table grid reconstructor:
    /// - Clusters cells into visual rows using adaptive median-height tolerance.
    /// - Infers global column X-intervals across multi-cell rows so sparse/empty cells stay aligned in their true column!
    public static func reconstructTable(from rawCells: [SpatialTextCell]) -> TableOCRResult {
        let cells = rawCells.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !cells.isEmpty else {
            return TableOCRResult(tsv: "", rowCount: 0, columnCount: 0, grid: [])
        }

        let rows = clusterRows(cells)
        guard !rows.isEmpty else {
            return TableOCRResult(tsv: "", rowCount: 0, columnCount: 0, grid: [])
        }

        // Build global column intervals from horizontal X spans
        let multiCellRows = rows.filter { $0.count >= 2 }
        let anchorCells = multiCellRows.isEmpty ? rows.flatMap { $0 } : multiCellRows.flatMap { $0 }

        struct ColAnchor {
            var minX: Double
            var maxX: Double
            var centerSum: Double
            var count: Int
            var centerX: Double { centerSum / Double(max(1, count)) }
        }

        var anchors: [ColAnchor] = []
        let sortedByX = anchorCells.sorted { $0.minX < $1.minX }
        let medianWidth: Double = {
            let ws = sortedByX.map(\.width).sorted()
            return ws[ws.count / 2]
        }()

        for cell in sortedByX {
            // Find best horizontally overlapping column anchor
            var bestIdx: Int? = nil
            var bestScore: Double = -Double.infinity
            for (idx, a) in anchors.enumerated() {
                let overlap = min(cell.maxX, a.maxX) - max(cell.minX, a.minX)
                let minW = min(cell.width, max(0.005, a.maxX - a.minX))
                let leftDiff = abs(cell.minX - a.minX)
                let centerDiff = abs(cell.centerX - a.centerX)
                let rightDiff = abs(cell.maxX - a.maxX) // right-aligned numeric columns!
                let alignTolerance = max(0.022, min(0.065, medianWidth * 0.45))

                if overlap > minW * 0.25 || min(leftDiff, min(centerDiff, rightDiff)) <= alignTolerance {
                    let score = overlap - min(leftDiff, min(centerDiff, rightDiff))
                    if score > bestScore {
                        bestScore = score
                        bestIdx = idx
                    }
                }
            }

            if let idx = bestIdx {
                anchors[idx].minX = min(anchors[idx].minX, cell.minX)
                anchors[idx].maxX = max(anchors[idx].maxX, cell.maxX)
                anchors[idx].centerSum += cell.centerX
                anchors[idx].count += 1
            } else {
                anchors.append(ColAnchor(minX: cell.minX, maxX: cell.maxX, centerSum: cell.centerX, count: 1))
            }
        }

        anchors.sort { $0.centerX < $1.centerX }

        // Merge any heavily overlapping adjacent anchors produced by wide header text
        var mergedAnchors: [ColAnchor] = []
        for a in anchors {
            if var prev = mergedAnchors.last {
                let overlap = min(prev.maxX, a.maxX) - max(prev.minX, a.minX)
                let smallerW = max(0.005, min(prev.maxX - prev.minX, a.maxX - a.minX))
                if overlap > smallerW * 0.55 {
                    prev.minX = min(prev.minX, a.minX)
                    prev.maxX = max(prev.maxX, a.maxX)
                    prev.centerSum += a.centerSum
                    prev.count += a.count
                    mergedAnchors[mergedAnchors.count - 1] = prev
                    continue
                }
            }
            mergedAnchors.append(a)
        }

        let colCount = max(1, mergedAnchors.count)
        var grid: [[String]] = []
        grid.reserveCapacity(rows.count)

        for row in rows {
            let sortedRow = row.sorted { $0.minX < $1.minX }
            var rowValues = Array(repeating: "", count: colCount)

            for cell in sortedRow {
                let targetCol = bestColumnIndex(for: cell, anchors: mergedAnchors.map { ($0.minX, $0.maxX, $0.centerX) })
                if rowValues[targetCol].isEmpty {
                    rowValues[targetCol] = sanitizeCellText(cell.text)
                } else {
                    rowValues[targetCol] += " " + sanitizeCellText(cell.text)
                }
            }
            grid.append(rowValues)
        }

        // Prune completely empty columns across all rows (keeps sparse interior empties when at least one row uses the column)
        var usedCols: [Int] = []
        for c in 0..<colCount {
            if grid.contains(where: { !$0[c].isEmpty }) {
                usedCols.append(c)
            }
        }

        let cleanGrid: [[String]] = grid.map { r in usedCols.map { r[$0] } }
        let finalColCount = usedCols.count
        let tsvLines = cleanGrid.map { row -> String in
            row.map { escapeTSVCellForSpreadsheet($0) }.joined(separator: "\t")
        }

        return TableOCRResult(
            tsv: tsvLines.joined(separator: "\n"),
            rowCount: cleanGrid.count,
            columnCount: finalColCount,
            grid: cleanGrid
        )
    }

    /// Prevents spreadsheet formula execution and `#NAME?` / `#ERROR!` paste breakage in Excel / Google Sheets
    /// when a cell starts with `=`, `@`, `+`, or `-` (e.g. `=== Итого`, `=CMD(...)`, `@handle`),
    /// while keeping genuine signed numbers, percentages, and currencies (`-120,50`, `+15%`, `-$40`) unescaped for math.
    public static func escapeTSVCellForSpreadsheet(_ cell: String) -> String {
        guard !cell.isEmpty else { return "" }
        let trimmed = cell.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return cell }
        if first == "=" || first == "@" {
            return "'" + cell
        }
        if first == "+" || first == "-" {
            if isSafeSignedSpreadsheetNumber(trimmed) {
                return cell
            }
            return "'" + cell
        }
        return cell
    }

    private static func isSafeSignedSpreadsheetNumber(_ trimmed: String) -> Bool {
        // E.164 & space-grouped international phone numbers (`+79991234567`, `+49 301 234 567`) should paste as text, never `4.93E+10`
        if trimmed.hasPrefix("+"),
           !trimmed.contains(where: { "$€£₽¥₸₴%.,".contains($0) }),
           trimmed.filter(\.isNumber).count >= 10 {
            return false
        }
        let pattern = #"^[+-][ \u00A0\u202F]*(?:[$€£₽¥₸₴][ \u00A0\u202F]*)?(?:\d{1,3}(?:[ \u00A0\u202F]\d{3})+(?:[.,]\d{1,4})?|\d{1,3}(?:,\d{3})+(?:\.\d{1,4})?|\d{1,3}(?:\.\d{3})+(?:,\d{1,4})?|\d+(?:[.,]\d{1,4})?)[ \u00A0\u202F]*(?:[%$€£₽¥₸₴])?$"#
        guard let rx = try? NSRegularExpression(pattern: pattern) else { return false }
        let ns = trimmed as NSString
        guard rx.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil else {
            return false
        }
        let withoutPct = trimmed.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard let parsed = parseLocaleNumber(withoutPct), parsed.isFinite else {
            return false
        }
        return true
    }

    private static func bestColumnIndex(for cell: SpatialTextCell, anchors: [(minX: Double, maxX: Double, centerX: Double)]) -> Int {
        guard !anchors.isEmpty else { return 0 }
        var bestIdx = 0
        var bestCost = Double.infinity
        for (idx, a) in anchors.enumerated() {
            let overlap = max(0, min(cell.maxX, a.maxX) - max(cell.minX, a.minX))
            let dist = min(abs(cell.minX - a.minX), min(abs(cell.centerX - a.centerX), abs(cell.maxX - a.maxX)))
            let cost = dist - overlap * 1.5
            if cost < bestCost {
                bestCost = cost
                bestIdx = idx
            }
        }
        return bestIdx
    }

    private static func clusterRows(_ cells: [SpatialTextCell]) -> [[SpatialTextCell]] {
        guard !cells.isEmpty else { return [] }
        let sorted = cells.sorted {
            if abs($0.centerY - $1.centerY) > 0.002 { return $0.centerY < $1.centerY }
            return $0.minX < $1.minX
        }
        let heights = sorted.map(\.height).sorted()
        let medianH = max(0.008, heights[heights.count / 2])
        let rowTolerance = max(0.009, medianH * 0.58)

        var rows: [[SpatialTextCell]] = []
        var rowMeanY: [Double] = []

        for cell in sorted {
            if let lastIdx = rows.indices.last, abs(cell.centerY - rowMeanY[lastIdx]) <= max(rowTolerance, cell.height * 0.52) {
                let oldCount = Double(rows[lastIdx].count)
                rows[lastIdx].append(cell)
                rowMeanY[lastIdx] = (rowMeanY[lastIdx] * oldCount + cell.centerY) / (oldCount + 1.0)
            } else {
                rows.append([cell])
                rowMeanY.append(cell.centerY)
            }
        }
        return rows
    }

    private static func sanitizeCellText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    // MARK: - 2. Deterministic Local PII Detector & Irreversible Redactor

    public static func findPIIMatches(in text: String) -> [PIIMatch] {
        guard !text.isEmpty else { return [] }
        let ns = text as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        var rawMatches: [(nsRange: NSRange, kind: String)] = []

        // 1) API Keys, Secret Tokens, Telegram Bot Tokens, Connection URI Passwords, JWTs, Bearer headers
        let secretPatterns: [(String, String)] = [
            (#"\bsk-(?:proj-|ant-|live-|test-|svcacct-)?[A-Za-z0-9_-]{12,}\b"#, "api_key"),
            (#"\bsk_(?:live|test)_[A-Za-z0-9_]{12,}\b"#, "api_key"),
            (#"\bpk_(?:live|test)_[A-Za-z0-9_]{12,}\b"#, "api_key"),
            (#"\brk_(?:live|test)_[A-Za-z0-9_]{12,}\b"#, "api_key"),
            (#"\brk-(?:live-|test-)?[A-Za-z0-9_-]{12,}\b"#, "api_key"),
            (#"\bwhsec_[A-Za-z0-9_]{16,}\b"#, "api_key"),
            (#"\blin_(?:api|oauth)_[A-Za-z0-9_]{20,}\b"#, "api_key"),
            (#"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{16,}\b"#, "api_key"),
            (#"\bgithub_pat_[A-Za-z0-9_]{16,}\b"#, "api_key"),
            (#"\bxox[baprse]-[A-Za-z0-9-]{10,}\b"#, "api_key"),
            (#"\bxapp-[0-9]+-[A-Za-z0-9-]{12,}\b"#, "api_key"),
            (#"\bxoxe\.xox[bp]-[A-Za-z0-9-]{12,}\b"#, "api_key"),
            (#"\bAIza[0-9A-Za-z_-]{20,}\b"#, "api_key"),
            (#"\bAKIA[0-9A-Z]{12,}\b"#, "api_key"),
            (#"\bhf_[A-Za-z0-9_]{20,}\b"#, "api_key"),
            (#"\bgsk_[A-Za-z0-9_]{20,}\b"#, "api_key"),
            (#"\bpplx-[A-Za-z0-9_-]{20,}\b"#, "api_key"),
            (#"\br8_[A-Za-z0-9_]{20,}\b"#, "api_key"),
            (#"\b\d{8,12}:AA[A-Za-z0-9_-]{30,40}\b"#, "api_key"),
            (#"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}(?:\.[A-Za-z0-9_-]{8,})?\b"#, "jwt"),
            (#"\bBearer\s+([A-Za-z0-9._~+/-]{14,}=*)"#, "token"),
            (#"(?i)\b(?:postgres(?:ql)?|mysql|mongodb(?:\+srv)?|redis(?:s)?|amqp(?:s)?)://[^:\s/@]*:([^@\s/]{4,})@"#, "secret"),
            (#"(?i)(?:^|[\s,;?&#{\[(]|["'])(?:api[ _-]?key|client[ _-]?secret|webhook[ _-]?secret|secret[ _-]?key|access[ _-]?token|auth[ _-]?token|bearer[ _-]?token|refresh[ _-]?token|private[ _-]?key|ключ[ _-]?api|секретный[ _-]?ключ|токен[ _-]?доступа|приватный[ _-]?ключ|secret|token|password|passwd|pwd|ключ|пароль|токен)["']?(?:\s*[:=]\s*|\t+|\s{2,})["']?([^\s"',;&\]\[})]{4,})["']?"#, "secret")
        ]

        let ignoredSecretLiterals: Set<String> = [
            "null", "true", "false", "none", "nil", "empty", "unset", "undefined",
            "string", "number", "boolean", "redacted", "redacted_secret"
        ]

        for (pat, kind) in secretPatterns {
            guard let rx = try? NSRegularExpression(pattern: pat) else { continue }
            for m in rx.matches(in: text, range: fullRange) {
                let targetRange = (m.numberOfRanges > 1 && m.range(at: 1).location != NSNotFound) ? m.range(at: 1) : m.range
                if kind == "secret" {
                    let valLower = ns.substring(with: targetRange).lowercased()
                    if ignoredSecretLiterals.contains(valLower) || isNonSecretPlaceholderOrAction(valLower) {
                        continue
                    }
                }
                rawMatches.append((targetRange, kind))
            }
        }

        // 2) Emails
        if let emailRx = try? NSRegularExpression(pattern: #"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,24}\b"#) {
            for m in emailRx.matches(in: text, range: fullRange) {
                rawMatches.append((m.range, "email"))
            }
        }

        // 3) Bank card numbers (13-19 digits with optional horizontal ASCII/Unicode spaces or dashes; NEVER across \t or \n!
        //    Requires Luhn, or explicit 4x4 visual card grouping with a valid card BIN to tolerate 1-digit Vision OCR noise without matching 16-digit order IDs)
        let sepClass = #"[ \u00A0\u202F\-\u2012\u2013\u2014\u2212]"#
        let grouped4x4Rx = try? NSRegularExpression(pattern: #"^\d{4}"# + sepClass + #"+\d{4}"# + sepClass + #"+\d{4}"# + sepClass + #"+\d{4}$"#)
        if let cardRx = try? NSRegularExpression(pattern: #"(?<!\d)(?:\d"# + sepClass + #"?){12,18}\d(?!\d)"#) {
            for m in cardRx.matches(in: text, range: fullRange) {
                let candidate = ns.substring(with: m.range)
                let digits = candidate.filter(\.isNumber)
                if (13...19).contains(digits.count) {
                    let isGrouped4x4 = grouped4x4Rx?.firstMatch(
                        in: candidate,
                        range: NSRange(location: 0, length: (candidate as NSString).length)
                    ) != nil
                    let isValidCardBin = digits.hasPrefix("4") || digits.hasPrefix("51") || digits.hasPrefix("52") ||
                        digits.hasPrefix("53") || digits.hasPrefix("54") || digits.hasPrefix("55") ||
                        digits.hasPrefix("22") || digits.hasPrefix("6")
                    if passesLuhn(digits) || (digits.count == 16 && isGrouped4x4 && isValidCardBin) {
                        rawMatches.append((m.range, "card"))
                    }
                }
            }
        }

        // 4) Phone numbers (Russian +7 / 8 (9xx) xxx-xx-xx & international +CC ..., horizontal spaces/NBSP/dashes only, never \t or \n)
        let phoneSep = #"[ \u00A0\u202F\-\u2012\u2013\u2014\u2212.]"#
        let phonePatterns = [
            #"(?<!\d)(?:\+7|8)"# + phoneSep + #"*\(?\d{3}\)?"# + phoneSep + #"*\d{3}"# + phoneSep + #"*\d{2}"# + phoneSep + #"*\d{2}(?!\d)"#,
            #"(?<!\d)\+\d{1,3}(?:"# + phoneSep + #"|\()+\d{2,4}(?:"# + phoneSep + #"|\))+\d{3}"# + phoneSep + #"*\d{2,4}(?:"# + phoneSep + #"*\d{2,4})?(?!\d)"#,
            #"(?<!\d)\+\d{10,15}(?!\d)"#
        ]
        for pat in phonePatterns {
            guard let rx = try? NSRegularExpression(pattern: pat) else { continue }
            for m in rx.matches(in: text, range: fullRange) {
                let digits = ns.substring(with: m.range).filter(\.isNumber)
                if (10...15).contains(digits.count) {
                    rawMatches.append((m.range, "phone"))
                }
            }
        }

        // Deduplicate & merge overlapping matches (prefer longer span)
        let sorted = rawMatches.sorted {
            if $0.nsRange.location != $1.nsRange.location { return $0.nsRange.location < $1.nsRange.location }
            return $0.nsRange.length > $1.nsRange.length
        }

        let secretPriorityKinds: Set<String> = ["api_key", "jwt", "token", "secret"]
        var merged: [(nsRange: NSRange, kind: String)] = []
        for item in sorted {
            if let last = merged.last {
                let lastEnd = last.nsRange.location + last.nsRange.length
                let itemEnd = item.nsRange.location + item.nsRange.length
                if item.nsRange.location < lastEnd {
                    if itemEnd > lastEnd {
                        merged[merged.count - 1].nsRange = NSRange(location: last.nsRange.location, length: itemEnd - last.nsRange.location)
                    }
                    // Never downgrade a secret/api_key match to `email` when `user:pass@host.tld` overlaps email regex!
                    if !secretPriorityKinds.contains(last.kind) && secretPriorityKinds.contains(item.kind) {
                        merged[merged.count - 1].kind = item.kind
                    }
                    continue
                }
            }
            merged.append(item)
        }

        return merged.compactMap { item in
            guard let r = Range(item.nsRange, in: text) else { return nil }
            return PIIMatch(kind: item.kind, range: r, matchedText: String(text[r]))
        }
    }

    public static func passesLuhn(_ digits: String) -> Bool {
        let nums = digits.compactMap { $0.wholeNumberValue }
        guard nums.count == digits.count, (13...19).contains(nums.count) else { return false }
        // Reject trivial all-zero or all-same digit runs
        if Set(nums).count <= 1 { return false }
        var sum = 0
        var shouldDouble = false
        for d in nums.reversed() {
            var v = d
            if shouldDouble {
                v *= 2
                if v > 9 { v -= 9 }
            }
            sum += v
            shouldDouble.toggle()
        }
        return sum % 10 == 0
    }

    public static func redactPII(in cgImage: CGImage, kindsFilter: Set<String>? = nil) throws -> PIIRedactionResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false // Exact raw character recognition for sk-... / emails / digits!

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []

        let imgW = CGFloat(cgImage.width)
        let imgH = CGFloat(cgImage.height)
        let padX = max(6.0, imgW * 0.004)
        let padY = max(4.0, imgH * 0.004)

        var pixelRects: [CGRect] = []
        var kinds = Set<String>()

        func appendVisionNormBox(_ normBox: CGRect, kind: String) {
            let rect = CGRect(
                x: max(0, normBox.minX * imgW - padX),
                y: max(0, normBox.minY * imgH - padY),
                width: min(imgW, normBox.width * imgW + padX * 2),
                height: min(imgH, normBox.height * imgH + padY * 2)
            ).integral
            guard rect.width >= 2 && rect.height >= 2 else { return }
            kinds.insert(kind)
            // Deduplicate heavily overlapping pixel rects when both inline regex and spatial cell matching hit the same box
            for idx in pixelRects.indices {
                let inter = pixelRects[idx].intersection(rect)
                if !inter.isNull {
                    let interArea = inter.width * inter.height
                    let minArea = max(1, min(pixelRects[idx].width * pixelRects[idx].height, rect.width * rect.height))
                    if interArea / minArea >= 0.60 {
                        pixelRects[idx] = pixelRects[idx].union(rect)
                        return
                    }
                }
            }
            pixelRects.append(rect)
        }

        let aspectHeightOverWidth = imgH / max(1.0, imgW)
        var spatialCells: [SpatialTextCell] = []
        spatialCells.reserveCapacity(observations.count * 2)

        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let raw = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }

            let matches = findPIIMatches(in: top.string).filter { kindsFilter == nil || kindsFilter!.contains($0.kind) }
            for m in matches {
                let normBox: CGRect
                if let sub = try? top.boundingBox(for: m.range)?.boundingBox, sub.width > 0 && sub.height > 0 {
                    normBox = sub
                } else {
                    normBox = obs.boundingBox
                }
                appendVisionNormBox(normBox, kind: m.kind)
            }

            if let splitRanges = splitColumnSubranges(in: top.string), splitRanges.count > 1 {
                for r in splitRanges {
                    let subText = sanitizeCellText(String(top.string[r]))
                    guard !subText.isEmpty else { continue }
                    if let subBox = try? top.boundingBox(for: r)?.boundingBox, subBox.width > 0 {
                        spatialCells.append(makeCell(text: subText, visionBox: subBox))
                    } else {
                        spatialCells.append(makeCell(text: subText, visionBox: obs.boundingBox))
                    }
                }
            } else if let gapSplit = splitByLargeCharacterGaps(
                candidate: top,
                fallbackBox: obs.boundingBox,
                in: cgImage,
                aspectHeightOverWidth: aspectHeightOverWidth
            ), gapSplit.count > 1 {
                spatialCells.append(contentsOf: gapSplit)
            } else {
                let clean = sanitizeCellText(raw)
                if !clean.isEmpty {
                    spatialCells.append(makeCell(text: clean, visionBox: obs.boundingBox))
                }
            }
        }

        // Spatial neighbor-cell & wrapped multi-line secret detection:
        // 1) Adjacent right-hand cell on the same visual row after a credential label cell (`Пароль`, `API Key`, `Secret`, `Token`, etc.)
        //    (including when separated by a standalone `:` / `=` / `-` punctuation cell!)
        // 2) Wrapped continuation line immediately below a line ending in an API key / JWT / secret token
        let allowsSecrets = (kindsFilter == nil) || !kindsFilter!.isDisjoint(with: ["secret", "api_key", "token", "jwt"])
        if allowsSecrets && !spatialCells.isEmpty {
            let rows = clusterRows(spatialCells).map { $0.sorted { $0.minX < $1.minX } }
            var rowEndedWithToken = Array(repeating: false, count: rows.count)

            for (rIdx, row) in rows.enumerated() {
                for i in 0..<row.count {
                    let cell = row[i]
                    if isCredentialLabelCell(cell.text), i + 1 < row.count {
                        var valIdx = i + 1
                        let sepTrim = row[valIdx].text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if [":", "=", "-", "—", "–"].contains(sepTrim), valIdx + 1 < row.count {
                            valIdx += 1
                        }
                        let valueCell = row[valIdx]
                        let horizGap = valueCell.minX - cell.maxX
                        if horizGap >= -0.025 && horizGap <= 0.65 && !isNonSecretPlaceholderOrAction(valueCell.text) {
                            appendVisionNormBox(visionBox(from: valueCell), kind: "secret")
                            if valIdx == row.count - 1 && looksLikeWrappedTokenFragment(valueCell.text) {
                                rowEndedWithToken[rIdx] = true
                            }
                        }
                    }
                }

                if let lastCell = row.last {
                    let tailMatches = findPIIMatches(in: lastCell.text)
                        .filter { ["api_key", "jwt", "token", "secret"].contains($0.kind) }
                    if let lastMatch = tailMatches.last,
                       lastCell.text.distance(from: lastMatch.range.upperBound, to: lastCell.text.endIndex) <= 2 {
                        rowEndedWithToken[rIdx] = true
                    }
                }

                if rIdx > 0 && rowEndedWithToken[rIdx - 1],
                   let prevLast = rows[rIdx - 1].last,
                   let firstCell = row.first,
                   row.count == 1 {
                    let vertDist = firstCell.centerY - prevLast.centerY
                    let maxWrapVert = max(0.045, max(prevLast.height, firstCell.height) * 2.1)
                    if vertDist > 0 && vertDist <= maxWrapVert && looksLikeWrappedTokenContinuation(firstCell.text) {
                        appendVisionNormBox(visionBox(from: firstCell), kind: "api_key")
                        rowEndedWithToken[rIdx] = true
                    }
                }
            }
        }

        let outImage = try applyIrreversibleRedaction(to: cgImage, rects: pixelRects)
        guard let png = encodePNG(outImage) else {
            throw VisionOCRError.encodeFailed
        }
        return PIIRedactionResult(
            pngData: png,
            cgImage: outImage,
            redactedCount: pixelRects.count,
            matchedKinds: kinds
        )
    }

    private static func visionBox(from cell: SpatialTextCell) -> CGRect {
        let midY = 1.0 - cell.centerY
        let minY = max(0.0, midY - cell.height * 0.5)
        return CGRect(x: cell.minX, y: minY, width: cell.width, height: cell.height)
    }

    private static func isCredentialLabelCell(_ raw: String) -> Bool {
        var norm = foldVisualHomoglyphsToLatin(raw.lowercased())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = norm.last, [":", "=", "-", "—", "–", "*"].contains(last) {
            norm.removeLast()
            norm = norm.trimmingCharacters(in: .whitespaces)
        }
        guard !norm.isEmpty && norm.count <= 34 else { return false }

        // Store all reference labels through the exact same homoglyph folder so mixed Russian+English Vision OCR
        // (e.g. "АРІ Key" where Vision recognized A, P, I as Cyrillic U+0410, U+0420, U+0406!) matches 100% reliably!
        return normalizedCredentialLabels.contains(norm)
    }

    private static let normalizedCredentialLabels: Set<String> = {
        let rawLabels = [
            "пароль", "ваш пароль", "текущий пароль", "новый пароль", "пароль бд",
            "password", "passwd", "pwd", "db password", "user password",
            "api key", "api-key", "api_key", "apikey", "ключ api", "api ключ", "api-ключ",
            "secret", "secret key", "secret-key", "secret_key", "client secret", "client_secret",
            "webhook secret", "signing secret", "app secret", "секрет", "секретный ключ",
            "token", "access token", "access_token", "auth token", "bearer token", "refresh token",
            "api token", "bot token", "токен", "токен доступа", "ключ доступа",
            "private key", "private_key", "приватный ключ", "закрытый ключ",
            "pin", "пин", "пин-код", "cvv", "cvc"
        ]
        return Set(rawLabels.map { foldVisualHomoglyphsToLatin($0) })
    }()

    private static func foldVisualHomoglyphsToLatin(_ lower: String) -> String {
        let map: [Character: Character] = [
            "\u{0451}": "e", // ё
            "\u{0430}": "a", // а
            "\u{0435}": "e", // е
            "\u{0456}": "i", // і (Ukrainian i, common in Vision OCR for Latin I)
            "\u{0457}": "i", // ї
            "\u{043E}": "o", // о
            "\u{0440}": "p", // р
            "\u{0441}": "c", // с
            "\u{0443}": "y", // у
            "\u{0445}": "x", // х
            "\u{043A}": "k", // к
            "\u{043C}": "m", // м
            "\u{0442}": "t", // т
            "\u{0432}": "b", // в
            "\u{043D}": "h"  // н
        ]
        return String(lower.map { map[$0] ?? $0 })
    }

    private static func isNonSecretPlaceholderOrAction(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 3 else { return true }
        let lower = t.lowercased().replacingOccurrences(of: "\u{0451}", with: "е")
        if isCredentialLabelCell(lower) { return true }

        let nonSecrets: Set<String> = [
            "нет", "не задан", "не указан", "пусто", "скрыто", "изменить", "показать", "скопировать",
            "сбросить", "удалить", "создать", "обновить", "сохранить", "отмена",
            "none", "null", "empty", "unset", "hidden", "edit", "show", "copy", "reset", "change", "delete", "active", "enabled", "disabled"
        ]
        if nonSecrets.contains(lower) { return true }
        // Already masked bullets/asterisks (`••••••••` or `********`) need no re-masking
        let bulletChars = CharacterSet(charactersIn: "•*·-—–_")
        if t.unicodeScalars.allSatisfy({ bulletChars.contains($0) || CharacterSet.whitespaces.contains($0) }) {
            return true
        }
        return false
    }

    private static func looksLikeWrappedTokenFragment(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count >= 12 && !t.contains(" ")
    }

    private static func looksLikeWrappedTokenContinuation(_ raw: String) -> Bool {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count >= 8 && t.count <= 140 && !t.contains(" ") else { return false }
        guard let rx = try? NSRegularExpression(pattern: #"^[A-Za-z0-9._~+/-]{8,}=*$"#) else { return false }
        guard rx.firstMatch(in: t, range: NSRange(location: 0, length: (t as NSString).length)) != nil else {
            return false
        }
        let hasDigitOrSymbol = t.contains(where: { $0.isNumber || ["_", "-", ".", "/", "+", "="].contains($0) })
        let hasMixedCase = t.contains(where: { $0.isUppercase }) && t.contains(where: { $0.isLowercase })
        return hasDigitOrSymbol || hasMixedCase
    }

    /// Destroys underlying secret pixels irreversibly: fills solid averaged frosted dark/light block + mosaic texture
    /// (zero original high-frequency pixel data survives, immune to blur deconvolution attacks!).
    /// Throws `VisionOCRError.encodeFailed` if bitmap rendering fails so an unredacted original is NEVER returned silently.
    public static func applyIrreversibleRedaction(to cgImage: CGImage, rects: [CGRect]) throws -> CGImage {
        guard !rects.isEmpty else { return cgImage }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0 else { throw VisionOCRError.unreadableImage }
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw VisionOCRError.encodeFailed
        }

        let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.draw(cgImage, in: fullRect)

        for r in rects {
            let clamped = r.intersection(fullRect)
            guard !clamped.isNull && clamped.width >= 2 && clamped.height >= 2 else { continue }
            let radius = min(6.0, min(clamped.width, clamped.height) * 0.28)
            let path = CGPath(roundedRect: clamped, cornerWidth: radius, cornerHeight: radius, transform: nil)

            // 1) Completely overwrite underlying glyph pixels with opaque charcoal pill
            ctx.saveGState()
            ctx.addPath(path)
            ctx.setFillColor(red: 0.11, green: 0.11, blue: 0.13, alpha: 1.0)
            ctx.fillPath()

            // 2) Subtle deterministic frosted mosaic pattern inside clipped pill for clear visual affordance
            ctx.addPath(path)
            ctx.clip()
            let cell: CGFloat = max(5.0, round(min(clamped.height * 0.36, 10.0)))
            var row = 0
            var y = clamped.minY
            while y < clamped.maxY {
                var col = 0
                var x = clamped.minX
                while x < clamped.maxX {
                    let shade: CGFloat = ((row + col) % 2 == 0) ? 0.18 : 0.13
                    ctx.setFillColor(red: shade, green: shade, blue: shade + 0.02, alpha: 1.0)
                    ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
                    x += cell
                    col += 1
                }
                y += cell
                row += 1
            }
            ctx.restoreGState()
        }

        guard let rendered = ctx.makeImage() else {
            throw VisionOCRError.encodeFailed
        }
        return rendered
    }

    // MARK: - 3. Foreground Subject Cutout (Neural Engine `VNGenerateForegroundInstanceMaskRequest`)

    public static func extractForegroundCutoutPNG(from cgImage: CGImage) -> Data? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first, !obs.allInstances.isEmpty else {
                return nil
            }
            let pixelBuffer = try obs.generateMaskedImage(
                ofInstances: obs.allInstances,
                from: handler,
                croppedToInstancesExtent: true
            )
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let ciContext = CIContext(options: [.useSoftwareRenderer: false])
            guard let outCG = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
                return nil
            }
            return encodePNG(outCG)
        } catch {
            return nil
        }
    }

    // MARK: - 4. Screen Number Extractor & Sum Calculator ("посчитай сумму")

    /// Spatial column-aware screen number extractor:
    /// Splits multi-column rows into distinct `SpatialTextCell`s and separates cells with `\t`
    /// BEFORE number parsing so adjacent columns (`100` and `200`) NEVER coalesce into `100200`,
    /// while space-grouped thousands inside a single cell (`450 000`) remain `450000`.
    public static func extractAndSumNumbers(from cgImage: CGImage) -> ScreenMathSummary? {
        let cells = recognizeSpatialCells(in: cgImage, splitMultiSpaceColumns: true)
        if let summary = extractAndSumNumbers(from: cells) {
            return summary
        }
        return nil
    }

    public static func extractAndSumNumbers(from cells: [SpatialTextCell]) -> ScreenMathSummary? {
        let nonEmpty = cells.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else { return nil }
        let rows = clusterRows(nonEmpty)
        let tabSeparatedText = rows.map { row in
            row.sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: "\t")
        }.joined(separator: "\n")
        return extractAndSumNumbers(from: tabSeparatedText)
    }

    public static func extractAndSumNumbers(from ocrText: String) -> ScreenMathSummary? {
        guard !ocrText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        // Evaluate each cell independently (never allowing phone/card/minus regexes to cross `\n`, `\r`, `\t`, or `  ` column gaps!).
        // This guarantees 5 adjacent numeric cells like `100 \t 200 \t 300 \t 400 \t 500` are NEVER mistaken for a 15-digit card!
        let listMarkerRx = try? NSRegularExpression(pattern: #"^[ \t]*\d{1,2}[.)][ \t]+"#)
        let colSplitRx = try? NSRegularExpression(pattern: #"(?:\t+| {2,}| +\| +)"#)
        let cardSep = #"[ \u00A0\u202F\-\u2012\u2013\u2014\u2212]"#
        let phoneSep = #"[ \u00A0\u202F\-\u2012\u2013\u2014\u2212.]"#

        let cellScrubRegexes: [NSRegularExpression] = [
            #"\b\d{1,2}[./]\d{1,2}[./]\d{2,4}\b"#,
            #"\b\d{4}-\d{2}-\d{2}\b"#,
            #"\b\d{1,2}:\d{2}(?::\d{2})?\b"#,
            #"(?i)\bv\d+\.\d+(?:\.\d+)*\b"#,
            #"\b\d+\.(?:\d{1,2}\.\d+|\d+\.\d{1,2})\b"#,
            #"(?<!\d)(?:\+7|8)(?:"# + phoneSep + #"|\()*\d{3}(?:"# + phoneSep + #"|\))*\d{3}"# + phoneSep + #"*\d{2}"# + phoneSep + #"*\d{2}(?!\d)"#,
            // Bank card patterns: contiguous 13-19 digits, 4-4-4-4[-3], 4-6-5 Amex, or 4-4-4-1..3 (never 3-digit / 2-digit number lists!)
            #"(?<!\d)\d{13,19}(?!\d)"#,
            #"(?<!\d)\d{4}"# + cardSep + #"\d{4}"# + cardSep + #"\d{4}"# + cardSep + #"\d{4}(?:"# + cardSep + #"\d{1,3})?(?!\d)"#,
            #"(?<!\d)\d{4}"# + cardSep + #"\d{6}"# + cardSep + #"\d{5}(?!\d)"#,
            #"(?<!\d)\d{4}"# + cardSep + #"\d{4}"# + cardSep + #"\d{4}"# + cardSep + #"\d{1,3}(?!\d)"#
        ].compactMap { try? NSRegularExpression(pattern: $0) }

        let minusRx = try? NSRegularExpression(pattern: #"(?<![A-Za-z\p{Cyrillic}\d_])[\u2212\u2013](?=[ \u00A0\u202F]*[$€£₽¥₸₴]?[ \u00A0\u202F]*\d)"#)

        // Match formatted numbers across US/RU/EU locales inside a cell:
        // `-120 500,50`, `$1,250`, `$1,250.00`, `1.250,50`, `1.250.000`, `42 000 ₽`, `15.5`, `3000`
        let numPattern = #"(?<![A-Za-z\p{Cyrillic}\d_])([+-]?[ \u00A0\u202F]*(?:[$€£₽¥₸₴][ \u00A0\u202F]*)?(?:\d{1,3}(?:[ \u00A0\u202F]\d{3})+(?:[.,]\d{1,4})?|\d{1,3}(?:,\d{3})+(?:\.\d{1,4})?|\d{1,3}(?:\.\d{3})+(?:,\d{1,4})?|\d+(?:[.,]\d{1,4})?))(?:[ \u00A0\u202F]*[%$€£₽¥₸₴]|(?![A-Za-z\p{Cyrillic}\d_.,]))"#
        guard let numRx = try? NSRegularExpression(pattern: numPattern) else { return nil }

        var allNumbers: [(value: Double, isPercent: Bool)] = []
        for rawLine in ocrText.components(separatedBy: .newlines) {
            guard !rawLine.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            var line = rawLine
            if let listMarkerRx {
                line = listMarkerRx.stringByReplacingMatches(
                    in: line,
                    range: NSRange(location: 0, length: (line as NSString).length),
                    withTemplate: ""
                )
            }

            var cells: [String] = []
            if let colSplitRx {
                let nsLine = line as NSString
                let splits = colSplitRx.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
                if splits.isEmpty {
                    cells.append(line)
                } else {
                    var cursor = 0
                    for sp in splits {
                        if sp.range.location > cursor {
                            cells.append(nsLine.substring(with: NSRange(location: cursor, length: sp.range.location - cursor)))
                        }
                        cursor = sp.range.location + sp.range.length
                    }
                    if cursor < nsLine.length {
                        cells.append(nsLine.substring(with: NSRange(location: cursor, length: nsLine.length - cursor)))
                    }
                }
            } else {
                cells.append(line)
            }

            for rawCell in cells {
                var cell = rawCell.trimmingCharacters(in: .whitespaces)
                guard !cell.isEmpty else { continue }
                for srx in cellScrubRegexes {
                    cell = srx.stringByReplacingMatches(
                        in: cell,
                        range: NSRange(location: 0, length: (cell as NSString).length),
                        withTemplate: " ; "
                    )
                }
                if let minusRx {
                    cell = minusRx.stringByReplacingMatches(
                        in: cell,
                        range: NSRange(location: 0, length: (cell as NSString).length),
                        withTemplate: "-"
                    )
                }
                let nsCell = cell as NSString
                let matches = numRx.matches(in: cell, range: NSRange(location: 0, length: nsCell.length))
                for m in matches {
                    let fullTok = nsCell.substring(with: m.range)
                    let isPct = fullTok.contains("%")
                    let rawNum = nsCell.substring(with: m.range(at: 1))
                    if let parsed = parseLocaleNumber(rawNum), parsed.isFinite {
                        allNumbers.append((parsed, isPct))
                    }
                }
            }
        }

        guard !allNumbers.isEmpty else { return nil }
        // If there are non-percentage monetary/quantity numbers, exclude `%` ratios from the sum!
        let nonPct = allNumbers.filter { !$0.isPercent }.map(\.value)
        let values = nonPct.isEmpty ? allNumbers.map(\.value) : nonPct
        guard !values.isEmpty else { return nil }

        let sum = values.reduce(0, +)
        let avg = sum / Double(values.count)
        let minV = values.min() ?? 0
        let maxV = values.max() ?? 0

        let nf = NumberFormatter()
        nf.numberStyle = .decimal
        nf.groupingSeparator = " "
        nf.decimalSeparator = "."
        nf.minimumFractionDigits = 0
        nf.maximumFractionDigits = 2
        let fmtSum = nf.string(from: NSNumber(value: sum)) ?? String(format: "%.2f", sum)
        let copyStr = abs(sum.rounded() - sum) < 1e-6
            ? String(format: "%.0f", sum.rounded())
            : String(format: "%.2f", sum).replacingOccurrences(of: #"\.?0+$"#, with: "", options: .regularExpression)

        return ScreenMathSummary(
            count: values.count,
            sum: sum,
            average: avg,
            min: minV,
            max: maxV,
            values: values,
            formattedSum: fmtSum,
            copyValue: copyStr
        )
    }

    private static func parseLocaleNumber(_ raw: String) -> Double? {
        var s = raw
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: "\u{2212}", with: "-")
        for sym in ["$", "€", "£", "₽", "¥", "₸", "₴"] {
            s = s.replacingOccurrences(of: sym, with: "")
        }
        guard !s.isEmpty else { return nil }

        let hasComma = s.contains(",")
        let hasDot = s.contains(".")
        if hasComma && hasDot {
            // Whichever separator comes last is the decimal separator (`1,250.50` vs `1.250,50`)
            if let lastComma = s.lastIndex(of: ","), let lastDot = s.lastIndex(of: ".") {
                if lastComma > lastDot {
                    s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
                } else {
                    s = s.replacingOccurrences(of: ",", with: "")
                }
            }
        } else if hasComma {
            let parts = s.split(separator: ",", omittingEmptySubsequences: false)
            let leadDigits = parts.first.map { String($0.filter(\.isNumber)) } ?? ""
            // `1,250,000` or `$1,250` / `45,800` -> thousands; `120,50` or `0,125` -> decimal
            if parts.count > 2 && parts.dropFirst().allSatisfy({ $0.count == 3 }) {
                s = s.replacingOccurrences(of: ",", with: "")
            } else if parts.count == 2 && parts[1].count == 3 && (1...3).contains(leadDigits.count) && leadDigits != "0" {
                s = s.replacingOccurrences(of: ",", with: "")
            } else {
                s = s.replacingOccurrences(of: ",", with: ".")
            }
        } else if hasDot {
            let parts = s.split(separator: ".", omittingEmptySubsequences: false)
            // `1.250.000` -> dot-grouped thousands
            if parts.count > 2 && parts.dropFirst().allSatisfy({ $0.count == 3 }) {
                s = s.replacingOccurrences(of: ".", with: "")
            }
        }
        return Double(s)
    }

    // MARK: - Image IO Helpers

    public static func loadCGImage(from url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public static func loadCGImage(data: Data) -> CGImage? {
        guard !data.isEmpty, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    public static func encodePNG(_ cgImage: CGImage) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
