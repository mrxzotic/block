import Foundation

public enum ImageCaptureOutcome: Sendable {
    case saved(item: VaultItem, assetURL: URL, dimensions: String)
    case duplicate(existing: VaultItem)
}

/// High-level coordinator combining Markdown vault, SQLite FTS5+vector index, and Apple Vision image ingestion.
public final class JarvisEngine: @unchecked Sendable {
    public let paths: JarvisPaths
    public let store: VaultStore
    public let index: SearchIndex
    private let itemMutationLock = NSLock()

    public init(paths: JarvisPaths = JarvisPaths(), embedder: TextEmbedder = AppleHybridEmbedder()) throws {
        self.paths = paths
        self.store = try VaultStore(paths: paths)
        do {
            self.index = try SearchIndex(paths: paths, embedder: embedder)
        } catch {
            // Self-heal corrupted SQLite index: quarantine broken db files and rebuild cleanly from intact Markdown vault
            let fm = FileManager.default
            let dbPath = paths.indexFile.path
            for suffix in ["", "-wal", "-shm"] {
                let src = dbPath + suffix
                if fm.fileExists(atPath: src) {
                    let dst = dbPath + ".corrupt" + suffix
                    try? fm.removeItem(atPath: dst)
                    try? fm.moveItem(atPath: src, toPath: dst)
                }
            }
            self.index = try SearchIndex(paths: paths, embedder: embedder)
        }
        _ = try? index.syncVault(store)
    }

    @discardableResult
    public func captureText(
        _ rawText: String,
        kind: CaptureKind? = nil,
        title: String? = nil,
        tags: [String] = [],
        provenance: Provenance = .local
    ) throws -> VaultItem {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedKind: CaptureKind = kind ?? Self.inferKindFromPrefix(trimmed)
        let cleanBody = Self.stripCommandPrefix(trimmed)
        let item = try store.saveCapture(
            kind: resolvedKind,
            title: title,
            body: cleanBody,
            tags: tags,
            provenance: provenance
        )
        try index.upsert(item)
        return item
    }

    /// Stage 1 (Instant, ~15-40ms): visual-hash dedup check -> downscale + HEIC save + Markdown + SQLite insert.
    @discardableResult
    public func captureImageFast(
        from fileURL: URL,
        note: String? = nil,
        tags: [String] = [],
        provenance: Provenance = .local
    ) throws -> ImageCaptureOutcome {
        if let hash = VisionPipeline.computeVisualHash(from: fileURL),
           let existing = try index.findByImageHash(hash) {
            return .duplicate(existing: existing)
        }
        let fast = try VisionPipeline.saveImageFast(from: fileURL, paths: paths)
        if let existing = try index.findByImageHash(fast.imageHash) {
            try? FileManager.default.removeItem(at: fast.assetFullURL)
            return .duplicate(existing: existing)
        }
        let stem = Self.sanitizeImageTitle(fileURL.deletingPathExtension().lastPathComponent, fallback: "Изображение")
        let res = try saveFastImageItem(fast, fallbackTitle: stem, note: note, tags: tags, provenance: provenance)
        return .saved(item: res.item, assetURL: res.assetURL, dimensions: res.dimensions)
    }

    @discardableResult
    public func captureImageDataFast(
        _ data: Data,
        sourceHint: String = "Изображение",
        note: String? = nil,
        tags: [String] = [],
        provenance: Provenance = .local
    ) throws -> ImageCaptureOutcome {
        if let hash = VisionPipeline.computeVisualHash(data: data),
           let existing = try index.findByImageHash(hash) {
            return .duplicate(existing: existing)
        }
        let fast = try VisionPipeline.saveImageFast(data: data, paths: paths)
        if let existing = try index.findByImageHash(fast.imageHash) {
            try? FileManager.default.removeItem(at: fast.assetFullURL)
            return .duplicate(existing: existing)
        }
        let cleanHint = Self.sanitizeImageTitle(sourceHint, fallback: "Изображение")
        let res = try saveFastImageItem(fast, fallbackTitle: cleanHint, note: note, tags: tags, provenance: provenance)
        return .saved(item: res.item, assetURL: res.assetURL, dimensions: res.dimensions)
    }

    /// Replaces ugly Pinterest/CDN hex/UUID filenames (`52e0588a33e28646b0730e950a500938`) with clean human titles.
    private static func sanitizeImageTitle(_ raw: String, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        let hexLike = trimmed.range(of: #"^[0-9a-fA-F_-]{14,}$"#, options: .regularExpression) != nil
        let genericNumeric = trimmed.range(of: #"^(img|image|photo|screenshot|pasted)[_-]?[0-9a-fA-F_-]*$"#, options: [.regularExpression, .caseInsensitive]) != nil
        if hexLike || genericNumeric {
            return fallback
        }
        return trimmed
    }

    /// Stage 2 (Background, ~40-150ms): runs Apple Vision OCR + scene tags and enriches the saved Markdown & SQLite row in place.
    @discardableResult
    public func enrichImageItem(_ item: VaultItem, assetURL: URL, dimensions: String) throws -> VaultItem {
        let enriched = VisionPipeline.analyzeSavedImage(at: assetURL)
        return try itemMutationLock.withLock {
            // Guard against Undo/delete racing with background Vision OCR (never resurrect deleted items!)
            guard FileManager.default.fileExists(atPath: item.filePath),
                  (try? index.getItem(id: item.id)) != nil else {
                return item
            }

            var updated = item
            let firstOCRLine = enriched.ocrText.split(separator: "\n", maxSplits: 1).first.map(String.init)
            if let firstOCRLine, !firstOCRLine.isEmpty,
               (updated.title == "Изображение" || updated.title == "Скриншот" || updated.title == "Из браузера") {
                updated.title = firstOCRLine.count <= 84 ? firstOCRLine : String(firstOCRLine.prefix(81)) + "…"
            }

            var bodyParts: [String] = ["Сохранено изображение (\(dimensions))."]
            if !enriched.autoTags.isEmpty {
                bodyParts.append("Визуальные метки: " + enriched.autoTags.map { "#\($0)" }.joined(separator: " "))
            }
            updated.body = bodyParts.joined(separator: "\n\n")
            updated.ocrText = enriched.ocrText.isEmpty ? nil : enriched.ocrText
            updated.tags = Array(Set(updated.tags + enriched.autoTags + ["image"])).sorted()

            let persisted = try store.updateItem(updated)
            try index.upsert(persisted)
            return persisted
        }
    }

    private func saveFastImageItem(
        _ fast: FastImageSaveResult,
        fallbackTitle: String,
        note: String?,
        tags: [String],
        provenance: Provenance
    ) throws -> (item: VaultItem, assetURL: URL, dimensions: String) {
        let dimStr = "\(fast.width)×\(fast.height), \(max(1, fast.bytesSaved / 1024)) KB HEIC"
        let titleCandidate = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (titleCandidate?.isEmpty == false ? titleCandidate : nil) ?? fallbackTitle
        let body = "Сохранено изображение (\(dimStr))."
        let mergedTags = Array(Set(tags + ["image"])).sorted()
        let item = try store.saveCapture(
            kind: .image,
            title: title,
            body: body,
            tags: mergedTags,
            provenance: provenance,
            assetRelativePath: fast.assetRelativePath,
            imageHash: fast.imageHash,
            ocrText: nil
        )
        try index.upsert(item)
        return (item, fast.assetFullURL, dimStr)
    }

    @discardableResult
    public func captureImage(
        from fileURL: URL,
        note: String? = nil,
        tags: [String] = [],
        provenance: Provenance = .local
    ) throws -> VaultItem {
        let ingested = try VisionPipeline.ingestImage(from: fileURL, paths: paths)
        let fileStem = fileURL.deletingPathExtension().lastPathComponent
        return try saveIngestedImage(ingested, fallbackTitle: fileStem, note: note, tags: tags, provenance: provenance)
    }

    @discardableResult
    public func captureImageData(
        _ data: Data,
        sourceHint: String = "Изображение",
        note: String? = nil,
        tags: [String] = [],
        provenance: Provenance = .local
    ) throws -> VaultItem {
        let ingested = try VisionPipeline.ingestImage(data: data, paths: paths)
        return try saveIngestedImage(ingested, fallbackTitle: sourceHint, note: note, tags: tags, provenance: provenance)
    }

    private func saveIngestedImage(
        _ ingested: ImageIngestionResult,
        fallbackTitle: String,
        note: String?,
        tags: [String],
        provenance: Provenance
    ) throws -> VaultItem {
        let titleCandidate = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstOCRLine = ingested.ocrText.split(separator: "\n", maxSplits: 1).first.map(String.init)
        let title = (titleCandidate?.isEmpty == false ? titleCandidate : nil)
            ?? (firstOCRLine?.isEmpty == false ? firstOCRLine : nil)
            ?? fallbackTitle

        var bodyParts: [String] = []
        if let titleCandidate, !titleCandidate.isEmpty {
            bodyParts.append(titleCandidate)
        }
        bodyParts.append("Сохранено изображение (\(ingested.width)×\(ingested.height), \(max(1, ingested.bytesSaved / 1024)) KB HEIC).")
        if !ingested.autoTags.isEmpty {
            bodyParts.append("Визуальные метки: " + ingested.autoTags.map { "#\($0)" }.joined(separator: " "))
        }

        let mergedTags = Array(Set(tags + ingested.autoTags + ["image"])).sorted()
        let item = try store.saveCapture(
            kind: .image,
            title: title,
            body: bodyParts.joined(separator: "\n\n"),
            tags: mergedTags,
            provenance: provenance,
            assetRelativePath: ingested.assetRelativePath,
            ocrText: ingested.ocrText.isEmpty ? nil : ingested.ocrText
        )
        try index.upsert(item)
        return item
    }

    public func search(_ query: String, limit: Int = 12, kind: CaptureKind? = nil) throws -> [SearchHit] {
        try index.search(query: query, limit: limit, kind: kind)
    }

    public func recent(limit: Int = 12, kind: CaptureKind? = nil) throws -> [SearchHit] {
        try index.recent(limit: limit, kind: kind)
    }

    public func get(id: String) throws -> VaultItem? {
        try index.getItem(id: id)
    }

    public func delete(id: String) throws {
        try itemMutationLock.withLock {
            let fm = FileManager.default
            if let item = try index.getItem(id: id) {
                let url = URL(fileURLWithPath: item.filePath)
                if fm.fileExists(atPath: url.path) {
                    try? fm.trashItem(at: url, resultingItemURL: nil)
                }
                // Also trash associated HEIC/media asset safely if strictly inside vault assets directory
                if let rel = item.assetRelativePath, !rel.isEmpty {
                    let assetURL = paths.vaultRoot.appendingPathComponent(rel).standardizedFileURL
                    let assetsRoot = paths.assetsDirectory.standardizedFileURL.path + "/"
                    if assetURL.path.hasPrefix(assetsRoot), fm.fileExists(atPath: assetURL.path) {
                        try? fm.trashItem(at: assetURL, resultingItemURL: nil)
                    }
                }
            }
            try index.delete(id: id)
        }
    }

    @discardableResult
    public func reindex(forceFullScan: Bool = false) throws -> Int {
        try index.syncVault(store, forceFullScan: forceFullScan)
    }

    public func stats() throws -> VaultStats {
        try index.stats()
    }

    private static func inferKindFromPrefix(_ text: String) -> CaptureKind {
        let lower = text.lowercased()
        if lower.hasPrefix("todo:") || lower.hasPrefix("task:") || lower.hasPrefix("задача:") || lower.hasPrefix("[] ") || lower.hasPrefix("[ ] ") {
            return .task
        }
        return .note
    }

    private static func stripCommandPrefix(_ text: String) -> String {
        let prefixes = ["todo:", "task:", "задача:", "[] ", "[ ] "]
        for p in prefixes {
            if text.lowercased().hasPrefix(p) {
                return String(text.dropFirst(p.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }
}
