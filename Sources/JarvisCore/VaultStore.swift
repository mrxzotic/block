import CryptoKit
import Foundation

public final class VaultStore: @unchecked Sendable {
    public let paths: JarvisPaths
    private let fm = FileManager.default
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public init(paths: JarvisPaths = JarvisPaths()) throws {
        self.paths = paths
        try ensureDirectories()
    }

    public func ensureDirectories() throws {
        let dirs = [
            paths.vaultRoot,
            paths.folder(for: .note),
            paths.folder(for: .voice),
            paths.folder(for: .task),
            paths.folder(for: .meeting),
            paths.assetsDirectory,
            paths.indexDirectory
        ]
        for dir in dirs {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    @discardableResult
    public func saveCapture(
        kind: CaptureKind,
        title: String? = nil,
        body: String,
        tags: [String] = [],
        provenance: Provenance = .local,
        assetRelativePath: String? = nil,
        imageHash: String? = nil,
        ocrText: String? = nil
    ) throws -> VaultItem {
        let now = Date()
        let id = ULID.generate(date: now)
        let cleanBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let derivedTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.deriveTitle(from: cleanBody, fallback: kind.rawValue.capitalized)
        let normalizedTags = Self.extractTags(from: cleanBody, extra: tags)

        let slug = Self.slugify(derivedTitle)
        let stamp = Self.fileTimestamp(now)
        let fileName = "\(stamp)-\(slug)-\(id.suffix(6).lowercased()).md"
        let targetURL = paths.folder(for: kind).appendingPathComponent(fileName)

        let contentHash = Self.sha256("\(derivedTitle)\n\(cleanBody)\n\(ocrText ?? "")\n\(normalizedTags.joined(separator: ","))")
        var item = VaultItem(
            id: id,
            kind: kind,
            title: derivedTitle,
            body: cleanBody,
            tags: normalizedTags,
            provenance: provenance,
            createdAt: now,
            updatedAt: now,
            assetRelativePath: assetRelativePath,
            imageHash: imageHash,
            ocrText: ocrText,
            contentHash: contentHash,
            filePath: targetURL.path
        )

        let markdown = serialize(item)
        try markdown.write(to: targetURL, atomically: true, encoding: .utf8)
        item.filePath = targetURL.path
        if let diskMtime = (try? fm.attributesOfItem(atPath: targetURL.path)[.modificationDate]) as? Date {
            item.updatedAt = diskMtime
        }
        return item
    }

    @discardableResult
    public func updateItem(_ item: VaultItem) throws -> VaultItem {
        let now = Date()
        let hash = Self.sha256("\(item.title)\n\(item.body)\n\(item.ocrText ?? "")\n\(item.tags.joined(separator: ","))")
        var updated = item
        updated.updatedAt = now
        updated.contentHash = hash
        let markdown = serialize(updated)
        let fileURL = URL(fileURLWithPath: updated.filePath)
        try markdown.write(to: fileURL, atomically: true, encoding: .utf8)
        if let diskMtime = (try? fm.attributesOfItem(atPath: updated.filePath)[.modificationDate]) as? Date {
            updated.updatedAt = diskMtime
        }
        return updated
    }

    public struct MarkdownFileStat: Sendable {
        public let url: URL
        public let mtime: TimeInterval
        public let size: Int64
    }

    /// Lightweight metadata-only `.md` directory walk (reads filesystem `mtime` + `size` without opening file contents).
    public func listMarkdownFileStats() -> [MarkdownFileStat] {
        var out: [MarkdownFileStat] = []
        let resolvedRoot = paths.vaultRoot.resolvingSymlinksInPath()
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return out
        }

        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "md" else { continue }
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
            if vals?.isRegularFile == false { continue }
            let mtime = vals?.contentModificationDate?.timeIntervalSince1970
                ?? (((try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date)?.timeIntervalSince1970 ?? 0)
            let size = Int64(vals?.fileSize ?? (((try? fm.attributesOfItem(atPath: url.path)[.size]) as? Int) ?? 0))
            out.append(MarkdownFileStat(url: url, mtime: mtime, size: size))
        }
        return out
    }

    public func scanAllItems() throws -> [VaultItem] {
        var items: [VaultItem] = []
        let resolvedRoot = paths.vaultRoot.resolvingSymlinksInPath()
        guard let enumerator = fm.enumerator(
            at: resolvedRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return items
        }

        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "md" else { continue }
            if let parsed = try? parseFile(at: url) {
                items.append(parsed)
            }
        }
        return items.sorted { $0.createdAt > $1.createdAt }
    }

    public func parseFile(at url: URL) throws -> VaultItem {
        let raw = try String(contentsOf: url, encoding: .utf8)
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let mtime = (attrs?[.modificationDate] as? Date) ?? Date()

        var meta: [String: String] = [:]
        var content = raw

        if raw.hasPrefix("---\n") {
            let afterOpen = raw.dropFirst(4)
            if let range = afterOpen.range(of: "\n---\n") {
                let header = String(afterOpen[..<range.lowerBound])
                content = String(afterOpen[range.upperBound...])
                for line in header.split(separator: "\n", omittingEmptySubsequences: true) {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                    let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    meta[key] = Self.unquote(val)
                }
            }
        }

        let id = meta["id"].flatMap { $0.isEmpty ? nil : $0 } ?? Self.deterministicFallbackID(for: url.path)
        let kind = CaptureKind(rawValue: meta["kind"] ?? "") ?? Self.inferKind(from: url)
        let provenance = Provenance(rawValue: meta["provenance"] ?? "") ?? .local
        let createdAt = meta["created_at"].flatMap { iso.date(from: $0) } ?? mtime
        let tags = Self.parseTagList(meta["tags"] ?? "")
        let assetRel = meta["asset"].flatMap { $0.isEmpty ? nil : $0 }
        let imgHash = meta["image_hash"].flatMap { $0.isEmpty ? nil : $0 }

        var body = content
            .replacingOccurrences(of: #"^\s*!\[[^\]]*\]\([^)]+\)\s*\n*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var ocrText: String? = nil
        if let ocrMarker = body.range(of: "\n## OCR\n") {
            ocrText = String(body[ocrMarker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            body = String(body[..<ocrMarker.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let title = meta["title"].flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.deriveTitle(from: body, fallback: url.deletingPathExtension().lastPathComponent)
        let hash = Self.sha256("\(title)\n\(body)\n\(ocrText ?? "")\n\(tags.joined(separator: ","))")

        return VaultItem(
            id: id,
            kind: kind,
            title: title,
            body: body,
            tags: tags,
            provenance: provenance,
            createdAt: createdAt,
            updatedAt: mtime,
            assetRelativePath: assetRel,
            imageHash: imgHash,
            ocrText: ocrText,
            contentHash: hash,
            filePath: url.path
        )
    }

    public func serialize(_ item: VaultItem) -> String {
        var lines: [String] = [
            "---",
            "id: \(item.id)",
            "kind: \(item.kind.rawValue)",
            "title: \(Self.yamlQuote(item.title))",
            "provenance: \(item.provenance.rawValue)",
            "created_at: \(iso.string(from: item.createdAt))",
            "tags: [\(item.tags.map { Self.yamlQuote($0) }.joined(separator: ", "))]"
        ]
        if let asset = item.assetRelativePath, !asset.isEmpty {
            lines.append("asset: \(Self.yamlQuote(asset))")
        }
        if let ih = item.imageHash, !ih.isEmpty {
            lines.append("image_hash: \(Self.yamlQuote(ih))")
        }
        lines.append("---")
        lines.append("")
        if let asset = item.assetRelativePath, !asset.isEmpty {
            lines.append("![\(item.title)](../\(asset))")
            lines.append("")
        }
        lines.append(item.body)
        if let ocr = item.ocrText, !ocr.isEmpty {
            lines.append("")
            lines.append("## OCR")
            lines.append(ocr)
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    public static func sha256(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func deterministicFallbackID(for path: String) -> String {
        String(sha256(path).prefix(26)).uppercased()
    }

    private static func inferKind(from url: URL) -> CaptureKind {
        let folder = url.deletingLastPathComponent().lastPathComponent.lowercased()
        switch folder {
        case "tasks": return .task
        case "meetings": return .meeting
        case "captures": return .voice
        default: return .note
        }
    }

    private static func deriveTitle(from body: String, fallback: String) -> String {
        let firstLine = body
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map(String.init) ?? fallback
        let cleaned = firstLine
            .replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 84 { return cleaned.isEmpty ? fallback : cleaned }
        return String(cleaned.prefix(81)) + "…"
    }

    private static func extractTags(from text: String, extra: [String]) -> [String] {
        var result = Set(extra.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "#")) }.filter { !$0.isEmpty })
        let pattern = #"(?:^|\s)#([\p{L}\p{N}_-]{2,32})"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let ns = text as NSString
            for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                if match.numberOfRanges > 1 {
                    let tag = ns.substring(with: match.range(at: 1)).lowercased()
                    result.insert(tag)
                }
            }
        }
        return Array(result).sorted()
    }

    private static func parseTagList(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
        if trimmed.isEmpty { return [] }
        return trimmed
            .split(separator: ",")
            .map { unquote(String($0).trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }

    private static func yamlQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }

    private static func unquote(_ value: String) -> String {
        var s = value.trimmingCharacters(in: .whitespaces)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")) {
            s = String(s.dropFirst().dropLast())
        }
        return s.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func fileTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f.string(from: date)
    }

    private static func slugify(_ input: String) -> String {
        let lowered = input.lowercased()
        let allowed = CharacterSet.alphanumerics
        var out = ""
        var prevDash = false
        for scalar in lowered.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
            if out.count >= 36 { break }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "item" : trimmed
    }
}
