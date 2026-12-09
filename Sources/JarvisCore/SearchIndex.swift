import Accelerate
import Foundation
import NaturalLanguage
import SQLite3

private let SQLITE_TRANSIENT_BRIDGE = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public protocol TextEmbedder: Sendable {
    var modelID: String { get }
    var dimensions: Int { get }
    func embed(_ text: String) -> [Float]?
}

public final class AppleHybridEmbedder: TextEmbedder, @unchecked Sendable {
    public let modelID = "apple-nl-trigram-256-v1"
    public let dimensions = 256

    private let lock = NSLock()
    private var ruSentence: NLEmbedding?
    private var enSentence: NLEmbedding?
    private var loadedNL = false

    public init() {}

    private func ensureLoaded() {
        lock.lock()
        defer { lock.unlock() }
        if loadedNL { return }
        loadedNL = true
        ruSentence = NLEmbedding.sentenceEmbedding(for: .russian)
        enSentence = NLEmbedding.sentenceEmbedding(for: .english)
    }

    public func embed(_ text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        ensureLoaded()
        var out = [Float](repeating: 0, count: dimensions)

        let hasCyrillic = trimmed.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
        let nlModel: NLEmbedding? = hasCyrillic ? (ruSentence ?? enSentence) : (enSentence ?? ruSentence)

        if let model = nlModel, let vec = model.vector(for: String(trimmed.prefix(1200))) {
            for i in 0..<vec.count {
                out[i % dimensions] += Float(vec[i]) * 0.72
            }
        }

        let lowered = trimmed.lowercased()
        let tokens = lowered.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 }
        for tok in tokens.prefix(180) {
            let wHash = Self.fnv1a(tok)
            let idx = Int(wHash % UInt64(dimensions))
            let sign: Float = ((wHash >> 8) & 1) == 0 ? 1.0 : -1.0
            out[idx] += sign * 0.55

            if tok.count >= 3 {
                let chars = Array(tok)
                for i in 0...(chars.count - 3) {
                    let tri = String(chars[i..<(i + 3)])
                    let h = Self.fnv1a(tri)
                    let tIdx = Int(h % UInt64(dimensions))
                    let tSign: Float = ((h >> 8) & 1) == 0 ? 1.0 : -1.0
                    out[tIdx] += tSign * 0.22
                }
            }
        }

        var normSq: Float = 0
        vDSP_svesq(out, 1, &normSq, vDSP_Length(dimensions))
        let norm = sqrt(normSq)
        guard norm > 1e-6 else { return nil }
        var invNorm = 1.0 / norm
        vDSP_vsmul(out, 1, &invNorm, &out, 1, vDSP_Length(dimensions))
        return out
    }

    private static func fnv1a(_ s: String) -> UInt64 {
        var h: UInt64 = 14695981039346656037
        for b in s.utf8 {
            h ^= UInt64(b)
            h = h &* 1099511628211
        }
        return h
    }
}

public enum SearchIndexError: Error, LocalizedError {
    case openFailed(String)
    case sqlFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): return "SQLite open failed: \(msg)"
        case .sqlFailed(let msg): return "SQLite error: \(msg)"
        }
    }
}

/// Hardened local SQLite FTS5 + int8 vector store:
/// - 5s busy_timeout for safe concurrency between Jarvis.app and jarvis-mcp
/// - Atomic BEGIN IMMEDIATE transactions on upsert and syncVault
/// - Quoted FTS5 terms (`"tok"*`) immune to AND/OR/NOT/NEAR syntax crashes
/// - Content-hash + model_id gating for vector recomputation
public final class SearchIndex: @unchecked Sendable {
    public let paths: JarvisPaths
    private let embedder: TextEmbedder
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "dev.jarvis.search-index", qos: .userInitiated)
    private var knownFileSizes: [String: Int64] = [:]
    private var _lastSyncParsedFileCount: Int = 0
    private var _lastSyncWriteTransactionCount: Int = 0

    public var lastSyncParsedFileCount: Int {
        queue.sync { _lastSyncParsedFileCount }
    }

    public var lastSyncWriteTransactionCount: Int {
        queue.sync { _lastSyncWriteTransactionCount }
    }

    public init(paths: JarvisPaths = JarvisPaths(), embedder: TextEmbedder = AppleHybridEmbedder()) throws {
        self.paths = paths
        self.embedder = embedder
        try FileManager.default.createDirectory(at: paths.indexDirectory, withIntermediateDirectories: true)
        try openAndMigrate()
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    private func openAndMigrate() throws {
        var ptr: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(paths.indexFile.path, &ptr, flags, nil) != SQLITE_OK {
            let msg = ptr.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SearchIndexError.openFailed(msg)
        }
        self.db = ptr
        sqlite3_busy_timeout(db, 5000)

        try exec("""
        PRAGMA busy_timeout = 5000;
        PRAGMA journal_mode = WAL;
        PRAGMA synchronous = NORMAL;
        PRAGMA temp_store = MEMORY;
        PRAGMA foreign_keys = ON;

        CREATE TABLE IF NOT EXISTS items (
            id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            body TEXT NOT NULL,
            ocr_text TEXT NOT NULL DEFAULT '',
            tags TEXT NOT NULL DEFAULT '',
            provenance TEXT NOT NULL DEFAULT 'local',
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            asset_rel TEXT,
            image_hash TEXT,
            content_hash TEXT NOT NULL,
            file_path TEXT NOT NULL,
            file_size INTEGER NOT NULL DEFAULT 0
        );

        CREATE INDEX IF NOT EXISTS idx_items_created ON items(created_at DESC);
        CREATE INDEX IF NOT EXISTS idx_items_kind ON items(kind);

        CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
            id UNINDEXED,
            title,
            body,
            ocr_text,
            tags,
            tokenize = 'unicode61 remove_diacritics 2'
        );

        CREATE TABLE IF NOT EXISTS item_vectors (
            id TEXT PRIMARY KEY,
            model_id TEXT NOT NULL,
            dim INTEGER NOT NULL,
            scale REAL NOT NULL,
            vec_int8 BLOB NOT NULL,
            FOREIGN KEY(id) REFERENCES items(id) ON DELETE CASCADE
        );
        """)
        // Safe migration for existing databases created prior to `image_hash` / `file_size`
        try? exec("ALTER TABLE items ADD COLUMN image_hash TEXT;")
        try? exec("ALTER TABLE items ADD COLUMN file_size INTEGER NOT NULL DEFAULT 0;")
        try? exec("CREATE INDEX IF NOT EXISTS idx_items_image_hash ON items(image_hash);")
    }

    private static func canonicalFilePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func readFileSizeBytes(atPath path: String) -> Int64 {
        guard !path.isEmpty,
              let attrs = try? FileManager.default.attributesOfItem(atPath: path) else {
            return 0
        }
        if let sz = attrs[.size] as? Int64 { return sz }
        if let num = attrs[.size] as? NSNumber { return num.int64Value }
        return 0
    }

    private func exec(_ sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "SQL failed"
            sqlite3_free(errMsg)
            throw SearchIndexError.sqlFailed(msg)
        }
    }

    private func withImmediateTransaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try exec("COMMIT;")
            return value
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    public func currentBusyTimeoutMilliseconds() -> Int {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA busy_timeout;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(stmt, 0))
        }
    }

    public func upsert(_ item: VaultItem) throws {
        try queue.sync {
            let diskSize = Self.readFileSizeBytes(atPath: item.filePath)
            try withImmediateTransaction {
                try upsertInTransaction(item, fileSizeOverride: diskSize)
            }
            if diskSize > 0 {
                knownFileSizes[Self.canonicalFilePath(item.filePath)] = diskSize
            }
        }
    }

    private func upsertInTransaction(_ item: VaultItem, fileSizeOverride: Int64? = nil) throws {
        let (existingHash, existingModel) = fetchExistingHashAndModel(id: item.id)
        let tagsText = item.tags.joined(separator: " ")
        let diskSize = fileSizeOverride ?? Self.readFileSizeBytes(atPath: item.filePath)

        let sql = """
        INSERT INTO items (id, kind, title, body, ocr_text, tags, provenance, created_at, updated_at, asset_rel, image_hash, content_hash, file_path, file_size)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
        ON CONFLICT(id) DO UPDATE SET
            kind = excluded.kind,
            title = excluded.title,
            body = excluded.body,
            ocr_text = excluded.ocr_text,
            tags = excluded.tags,
            provenance = excluded.provenance,
            created_at = excluded.created_at,
            updated_at = excluded.updated_at,
            asset_rel = excluded.asset_rel,
            image_hash = excluded.image_hash,
            content_hash = excluded.content_hash,
            file_path = excluded.file_path,
            file_size = excluded.file_size;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SearchIndexError.sqlFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, 1, item.id)
        bindText(stmt, 2, item.kind.rawValue)
        bindText(stmt, 3, item.title)
        bindText(stmt, 4, item.body)
        bindText(stmt, 5, item.ocrText ?? "")
        bindText(stmt, 6, tagsText)
        bindText(stmt, 7, item.provenance.rawValue)
        sqlite3_bind_double(stmt, 8, item.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 9, item.updatedAt.timeIntervalSince1970)
        if let rel = item.assetRelativePath { bindText(stmt, 10, rel) } else { sqlite3_bind_null(stmt, 10) }
        if let ih = item.imageHash { bindText(stmt, 11, ih) } else { sqlite3_bind_null(stmt, 11) }
        bindText(stmt, 12, item.contentHash)
        bindText(stmt, 13, item.filePath)
        sqlite3_bind_int64(stmt, 14, diskSize)

        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SearchIndexError.sqlFailed(lastError())
        }

        let contentChanged = existingHash != item.contentHash
        let modelChanged = existingModel != embedder.modelID

        if contentChanged {
            try deleteFTSRow(id: item.id)
            try insertFTSRow(id: item.id, title: item.title, body: item.body, ocr: item.ocrText ?? "", tags: tagsText)
        }

        if contentChanged || modelChanged {
            let combined = [item.title, item.body, item.ocrText ?? "", tagsText].filter { !$0.isEmpty }.joined(separator: "\n")
            if let floats = embedder.embed(combined) {
                let (blob, scale) = Self.quantizeInt8(floats)
                try upsertVector(id: item.id, modelID: embedder.modelID, dim: floats.count, scale: scale, blob: blob)
            }
        }
    }

    @discardableResult
    public func syncVault(_ store: VaultStore, forceFullScan: Bool = false) throws -> Int {
        try queue.sync {
            if forceFullScan {
                let items = try store.scanAllItems()
                _lastSyncParsedFileCount = items.count
                _lastSyncWriteTransactionCount = 1
                return try withImmediateTransaction {
                    let liveIDs = Set(items.map(\.id))
                    for var item in items {
                        if item.imageHash == nil, let rel = item.assetRelativePath, !rel.isEmpty {
                            let assetURL = store.paths.vaultRoot.appendingPathComponent(rel)
                            if let computed = VisionPipeline.computeVisualHash(from: assetURL) {
                                item.imageHash = computed
                            }
                        }
                        let sz = Self.readFileSizeBytes(atPath: item.filePath)
                        try upsertInTransaction(item, fileSizeOverride: sz)
                        if sz > 0 {
                            knownFileSizes[Self.canonicalFilePath(item.filePath)] = sz
                        }
                    }
                    let indexedIDs = fetchAllIndexedIDs()
                    for staleID in indexedIDs where !liveIDs.contains(staleID) {
                        try deleteItemUnlocked(id: staleID)
                    }
                    return items.count
                }
            }

            // Incremental mtime + size sync (symlink-safe across `/var` -> `/private/var`, `/tmp` -> `/private/tmp`, & symlinked `~/Block`):
            // 1) Read lightweight indexed metadata snapshot WITHOUT acquiring a write lock (`BEGIN IMMEDIATE`).
            // 2) Stat `.md` files and parse ONLY new or modified files (`mtime` / `file_size` delta).
            // 3) Open `BEGIN IMMEDIATE` ONLY when at least one row genuinely changed or was deleted on disk!
            let fm = FileManager.default
            let indexedRows = fetchAllIndexedFileMetadataUnlocked()
            var indexedByCanonPath: [String: IndexedFileMetadata] = [:]
            indexedByCanonPath.reserveCapacity(indexedRows.count)
            for row in indexedRows {
                indexedByCanonPath[Self.canonicalFilePath(row.filePath)] = row
            }

            let diskStats = store.listMarkdownFileStats()
            var liveIDs = Set<String>()
            liveIDs.reserveCapacity(diskStats.count)
            var liveCanonPaths = Set<String>()
            liveCanonPaths.reserveCapacity(diskStats.count)
            var itemsToUpsert: [(item: VaultItem, size: Int64)] = []
            var parsedCount = 0

            for stat in diskStats {
                let canonPath = Self.canonicalFilePath(stat.url.path)
                liveCanonPaths.insert(canonPath)

                if let existing = indexedByCanonPath[canonPath] {
                    let needsBackfill = (existing.assetRel != nil && !existing.assetRel!.isEmpty && (existing.imageHash == nil || existing.imageHash!.isEmpty))
                    let mtimeChanged = abs(stat.mtime - existing.updatedAt) > 1e-5
                    let persistedSize: Int64? = existing.fileSize > 0 ? existing.fileSize : knownFileSizes[canonPath]
                    let sizeChanged = (persistedSize != nil && persistedSize! != stat.size)

                    if !needsBackfill && !mtimeChanged && !sizeChanged {
                        knownFileSizes[canonPath] = stat.size
                        liveIDs.insert(existing.id)
                        continue
                    }
                }

                parsedCount += 1
                guard var parsed = try? store.parseFile(at: stat.url) else {
                    if let existing = indexedByCanonPath[canonPath] {
                        liveIDs.insert(existing.id)
                    }
                    continue
                }
                if let existing = indexedByCanonPath[canonPath], fm.fileExists(atPath: existing.filePath) {
                    parsed.filePath = existing.filePath
                }

                if parsed.imageHash == nil, let rel = parsed.assetRelativePath, !rel.isEmpty {
                    let assetURL = store.paths.vaultRoot.appendingPathComponent(rel)
                    if let computed = VisionPipeline.computeVisualHash(from: assetURL) {
                        parsed.imageHash = computed
                    }
                }

                knownFileSizes[canonPath] = stat.size
                liveIDs.insert(parsed.id)

                if let existing = indexedByCanonPath[canonPath],
                   existing.id == parsed.id,
                   existing.contentHash == parsed.contentHash,
                   existing.imageHash == parsed.imageHash,
                   existing.modelID == embedder.modelID,
                   existing.fileSize == stat.size,
                   abs(stat.mtime - existing.updatedAt) <= 1e-5 {
                    continue
                }
                itemsToUpsert.append((parsed, stat.size))
            }

            let replacedCanonPaths = Set(itemsToUpsert.map { Self.canonicalFilePath($0.item.filePath) })
            let staleRows = indexedRows.filter { !liveIDs.contains($0.id) }
            var staleToDelete: [IndexedFileMetadata] = []
            for stale in staleRows {
                let staleCanon = Self.canonicalFilePath(stale.filePath)
                if !liveCanonPaths.contains(staleCanon) {
                    knownFileSizes.removeValue(forKey: staleCanon)
                }
                if !fm.fileExists(atPath: stale.filePath) || replacedCanonPaths.contains(staleCanon) {
                    staleToDelete.append(stale)
                }
            }

            _lastSyncParsedFileCount = parsedCount
            guard !itemsToUpsert.isEmpty || !staleToDelete.isEmpty else {
                _lastSyncWriteTransactionCount = 0
                return liveIDs.count
            }

            _lastSyncWriteTransactionCount = 1
            try withImmediateTransaction {
                for entry in itemsToUpsert {
                    try upsertInTransaction(entry.item, fileSizeOverride: entry.size)
                }
                for stale in staleToDelete {
                    try deleteItemUnlocked(id: stale.id)
                }
            }
            return liveIDs.count
        }
    }

    public func delete(id: String) throws {
        try queue.sync {
            if let existing = try? fetchFilePathUnlocked(id: id) {
                knownFileSizes.removeValue(forKey: Self.canonicalFilePath(existing))
            }
            try withImmediateTransaction {
                try deleteItemUnlocked(id: id)
            }
        }
    }

    public func recent(limit: Int = 20, kind: CaptureKind? = nil) throws -> [SearchHit] {
        try queue.sync {
            let sql = kind != nil
                ? "SELECT id, kind, title, body, tags, provenance, created_at, asset_rel, file_path FROM items WHERE kind = ?1 ORDER BY created_at DESC LIMIT ?2;"
                : "SELECT id, kind, title, body, tags, provenance, created_at, asset_rel, file_path FROM items ORDER BY created_at DESC LIMIT ?1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SearchIndexError.sqlFailed(lastError())
            }
            defer { sqlite3_finalize(stmt) }
            if let kind {
                bindText(stmt, 1, kind.rawValue)
                sqlite3_bind_int(stmt, 2, Int32(limit))
            } else {
                sqlite3_bind_int(stmt, 1, Int32(limit))
            }
            var hits: [SearchHit] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let hit = decodeRow(stmt, score: 1.0, source: "recent") { hits.append(hit) }
            }
            return hits
        }
    }

    public func getItem(id: String) throws -> VaultItem? {
        try queue.sync {
            let sql = "SELECT id, kind, title, body, ocr_text, tags, provenance, created_at, updated_at, asset_rel, image_hash, content_hash, file_path FROM items WHERE id = ?1 LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SearchIndexError.sqlFailed(lastError())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return decodeVaultItem(stmt)
        }
    }

    public func findByImageHash(_ hash: String) throws -> VaultItem? {
        try queue.sync {
            let sql = "SELECT id, kind, title, body, ocr_text, tags, provenance, created_at, updated_at, asset_rel, image_hash, content_hash, file_path FROM items WHERE image_hash = ?1 ORDER BY created_at DESC LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SearchIndexError.sqlFailed(lastError())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, hash)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            return decodeVaultItem(stmt)
        }
    }

    private func decodeVaultItem(_ stmt: OpaquePointer?) -> VaultItem {
        let tagsRaw = colText(stmt, 5)
        let ocrRaw = colText(stmt, 4)
        return VaultItem(
            id: colText(stmt, 0),
            kind: CaptureKind(rawValue: colText(stmt, 1)) ?? .note,
            title: colText(stmt, 2),
            body: colText(stmt, 3),
            tags: tagsRaw.split(separator: " ").map(String.init),
            provenance: Provenance(rawValue: colText(stmt, 6)) ?? .local,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
            assetRelativePath: sqlite3_column_type(stmt, 9) == SQLITE_NULL ? nil : colText(stmt, 9),
            imageHash: sqlite3_column_type(stmt, 10) == SQLITE_NULL ? nil : colText(stmt, 10),
            ocrText: ocrRaw.isEmpty ? nil : ocrRaw,
            contentHash: colText(stmt, 11),
            filePath: colText(stmt, 12)
        )
    }

    public func search(query: String, limit: Int = 12, kind: CaptureKind? = nil) throws -> [SearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return try recent(limit: limit, kind: kind) }

        return queue.sync {
            let ftsRanked = searchFTSUnlocked(query: trimmed, limit: limit * 3, kind: kind)
            let vecRanked = searchVectorUnlocked(query: trimmed, limit: limit * 3, kind: kind)
            let ftsSet = Set(ftsRanked)

            let rrfK = 60.0
            var scores: [String: Double] = [:]
            var sources: [String: Set<String>] = [:]

            for (rank, id) in ftsRanked.enumerated() {
                scores[id, default: 0] += 1.25 / (rrfK + Double(rank + 1))
                sources[id, default: []].insert("fts5")
            }
            for (rank, entry) in vecRanked.enumerated() {
                // Boost FTS hits with vector agreement; include vector-only hits only when FTS returned fewer than 3
                if ftsSet.contains(entry.id) || ftsRanked.count < 3 {
                    scores[entry.id, default: 0] += 1.0 / (rrfK + Double(rank + 1))
                    sources[entry.id, default: []].insert("vector")
                }
            }

            let topIDs = scores.sorted { $0.value > $1.value }.prefix(limit).map(\.key)
            var results: [SearchHit] = []
            for id in topIDs {
                let srcSet = sources[id] ?? []
                let srcLabel = srcSet.count > 1 ? "hybrid" : (srcSet.first ?? "fts5")
                if let hit = fetchHitUnlocked(id: id, score: scores[id] ?? 0, source: srcLabel) {
                    results.append(hit)
                }
            }
            return results
        }
    }

    public func stats() throws -> VaultStats {
        queue.sync {
            var total = 0
            var byKind: [String: Int] = [:]
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT kind, COUNT(*) FROM items GROUP BY kind;", -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let k = colText(stmt, 0)
                    let c = Int(sqlite3_column_int(stmt, 1))
                    byKind[k] = c
                    total += c
                }
                sqlite3_finalize(stmt)
            }
            var vecCount = 0
            if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM item_vectors;", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW { vecCount = Int(sqlite3_column_int(stmt, 0)) }
                sqlite3_finalize(stmt)
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: paths.indexFile.path)
            let bytes = (attrs?[.size] as? Int64) ?? 0
            return VaultStats(
                totalItems: total,
                byKind: byKind,
                vectorCount: vecCount,
                embeddingModel: embedder.modelID,
                vaultPath: paths.vaultRoot.path,
                indexPath: paths.indexFile.path,
                indexBytes: bytes
            )
        }
    }

    // MARK: - Private SQLite helpers

    private func searchFTSUnlocked(query: String, limit: Int, kind: CaptureKind?) -> [String] {
        let tokens = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }
        // Quote every token so FTS5 operators (AND/OR/NOT/NEAR) never cause syntax errors.
        // Try strict AND first for multi-term precision; if 0 hits and multiple tokens exist, fall back to BM25-ranked OR.
        let quotedTokens = tokens.enumerated().map { idx, tok -> String in
            let safe = tok.replacingOccurrences(of: "\"", with: "\"\"")
            return idx == tokens.count - 1 ? "\"\(safe)\"*" : "\"\(safe)\""
        }
        let andExpr = quotedTokens.joined(separator: " AND ")
        let strictHits = executeFTSMatchUnlocked(matchExpr: andExpr, limit: limit, kind: kind)
        if !strictHits.isEmpty || quotedTokens.count <= 1 {
            return strictHits
        }
        let orExpr = quotedTokens.joined(separator: " OR ")
        return executeFTSMatchUnlocked(matchExpr: orExpr, limit: limit, kind: kind)
    }

    private func executeFTSMatchUnlocked(matchExpr: String, limit: Int, kind: CaptureKind?) -> [String] {
        let sql = kind != nil
            ? """
              SELECT f.id FROM items_fts f
              JOIN items i ON i.id = f.id
              WHERE items_fts MATCH ?1 AND i.kind = ?2
              ORDER BY bm25(items_fts, 4.0, 1.5, 1.0, 2.0)
              LIMIT ?3;
              """
            : """
              SELECT id FROM items_fts
              WHERE items_fts MATCH ?1
              ORDER BY bm25(items_fts, 4.0, 1.5, 1.0, 2.0)
              LIMIT ?2;
              """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, matchExpr)
        if let kind {
            bindText(stmt, 2, kind.rawValue)
            sqlite3_bind_int(stmt, 3, Int32(limit))
        } else {
            sqlite3_bind_int(stmt, 2, Int32(limit))
        }
        var ids: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW { ids.append(colText(stmt, 0)) }
        return ids
    }

    private func searchVectorUnlocked(query: String, limit: Int, kind: CaptureKind?) -> [(id: String, sim: Float)] {
        // Pure numeric strings or very short queries (<4 chars) have no reliable semantic embedding
        guard query.count >= 4, query.contains(where: { $0.isLetter }) else { return [] }
        guard let qVec = embedder.embed(query) else { return [] }
        let sql = kind != nil
            ? "SELECT v.id, v.dim, v.scale, v.vec_int8 FROM item_vectors v JOIN items i ON i.id = v.id WHERE v.model_id = ?1 AND i.kind = ?2;"
            : "SELECT id, dim, scale, vec_int8 FROM item_vectors WHERE model_id = ?1;"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, embedder.modelID)
        if let kind { bindText(stmt, 2, kind.rawValue) }

        var scored: [(id: String, sim: Float)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = colText(stmt, 0)
            let dim = Int(sqlite3_column_int(stmt, 1))
            let scale = Float(sqlite3_column_double(stmt, 2))
            guard dim == qVec.count,
                  let blobPtr = sqlite3_column_blob(stmt, 3),
                  sqlite3_column_bytes(stmt, 3) == dim else { continue }
            let int8Ptr = blobPtr.assumingMemoryBound(to: Int8.self)
            var dot: Float = 0
            for i in 0..<dim { dot += qVec[i] * (Float(int8Ptr[i]) * scale) }
            if dot >= 0.35 { scored.append((id: id, sim: dot)) }
        }
        guard !scored.isEmpty else { return [] }
        scored.sort { $0.sim > $1.sim }
        let floor = max(Float(0.35), scored[0].sim * 0.80)
        return Array(scored.filter { $0.sim >= floor }.prefix(limit))
    }

    private func fetchHitUnlocked(id: String, score: Double, source: String) -> SearchHit? {
        let sql = "SELECT id, kind, title, body, tags, provenance, created_at, asset_rel, file_path FROM items WHERE id = ?1 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return decodeRow(stmt, score: score, source: source)
    }

    private func decodeRow(_ stmt: OpaquePointer?, score: Double, source: String) -> SearchHit? {
        let rawBody = colText(stmt, 3)
        let stripped = rawBody
            .replacingOccurrences(of: #"!\[[^\]]*\]\([^)]+\)\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*<!--[^>]*-->"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = stripped.count <= 140 ? stripped : String(stripped.prefix(137)) + "…"
        let tags = colText(stmt, 4).split(separator: " ").map(String.init)
        return SearchHit(
            id: colText(stmt, 0),
            kind: CaptureKind(rawValue: colText(stmt, 1)) ?? .note,
            title: colText(stmt, 2),
            snippet: snippet,
            tags: tags,
            provenance: Provenance(rawValue: colText(stmt, 5)) ?? .local,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 6)),
            assetRelativePath: sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : colText(stmt, 7),
            filePath: colText(stmt, 8),
            score: score,
            matchSource: source
        )
    }

    private func fetchExistingHashAndModel(id: String) -> (String?, String?) {
        let sql = "SELECT i.content_hash, v.model_id FROM items i LEFT JOIN item_vectors v ON v.id = i.id WHERE i.id = ?1 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return (nil, nil) }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (nil, nil) }
        let hash = sqlite3_column_type(stmt, 0) == SQLITE_NULL ? nil : colText(stmt, 0)
        let model = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : colText(stmt, 1)
        return (hash, model)
    }

    private struct IndexedFileMetadata {
        let id: String
        let filePath: String
        let updatedAt: TimeInterval
        let fileSize: Int64
        let contentHash: String
        let assetRel: String?
        let imageHash: String?
        let modelID: String?
    }

    private func fetchAllIndexedFileMetadataUnlocked() -> [IndexedFileMetadata] {
        let sql = """
        SELECT i.id, i.file_path, i.updated_at, i.file_size, i.content_hash, i.asset_rel, i.image_hash, v.model_id
        FROM items i
        LEFT JOIN item_vectors v ON v.id = i.id;
        """
        var rows: [IndexedFileMetadata] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return rows }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(IndexedFileMetadata(
                id: colText(stmt, 0),
                filePath: colText(stmt, 1),
                updatedAt: sqlite3_column_double(stmt, 2),
                fileSize: sqlite3_column_int64(stmt, 3),
                contentHash: colText(stmt, 4),
                assetRel: sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil : colText(stmt, 5),
                imageHash: sqlite3_column_type(stmt, 6) == SQLITE_NULL ? nil : colText(stmt, 6),
                modelID: sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : colText(stmt, 7)
            ))
        }
        return rows
    }

    private func fetchFilePathUnlocked(id: String) throws -> String? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT file_path FROM items WHERE id = ?1 LIMIT 1;", -1, &stmt, nil) == SQLITE_OK else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return colText(stmt, 0)
    }

    private func fetchAllIndexedIDs() -> [String] {
        var ids: [String] = []
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id FROM items;", -1, &stmt, nil) == SQLITE_OK else { return ids }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW { ids.append(colText(stmt, 0)) }
        return ids
    }

    private func deleteItemUnlocked(id: String) throws {
        try deleteFTSRow(id: id)
        for sql in ["DELETE FROM item_vectors WHERE id = ?1;", "DELETE FROM items WHERE id = ?1;"] {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw SearchIndexError.sqlFailed(lastError())
            }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw SearchIndexError.sqlFailed(lastError())
            }
        }
    }

    private func deleteFTSRow(id: String) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM items_fts WHERE id = ?1;", -1, &stmt, nil) == SQLITE_OK else {
            throw SearchIndexError.sqlFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SearchIndexError.sqlFailed(lastError())
        }
    }

    private func insertFTSRow(id: String, title: String, body: String, ocr: String, tags: String) throws {
        var stmt: OpaquePointer?
        let sql = "INSERT INTO items_fts (id, title, body, ocr_text, tags) VALUES (?1, ?2, ?3, ?4, ?5);"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SearchIndexError.sqlFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, title)
        bindText(stmt, 3, body)
        bindText(stmt, 4, ocr)
        bindText(stmt, 5, tags)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SearchIndexError.sqlFailed(lastError())
        }
    }

    private func upsertVector(id: String, modelID: String, dim: Int, scale: Float, blob: Data) throws {
        let sql = """
        INSERT INTO item_vectors (id, model_id, dim, scale, vec_int8)
        VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT(id) DO UPDATE SET
            model_id = excluded.model_id,
            dim = excluded.dim,
            scale = excluded.scale,
            vec_int8 = excluded.vec_int8;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw SearchIndexError.sqlFailed(lastError())
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        bindText(stmt, 2, modelID)
        sqlite3_bind_int(stmt, 3, Int32(dim))
        sqlite3_bind_double(stmt, 4, Double(scale))
        _ = blob.withUnsafeBytes { rawBuf in
            sqlite3_bind_blob(stmt, 5, rawBuf.baseAddress, Int32(blob.count), SQLITE_TRANSIENT_BRIDGE)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw SearchIndexError.sqlFailed(lastError())
        }
    }

    public static func quantizeInt8(_ floats: [Float]) -> (Data, Float) {
        var maxAbs: Float = 0
        vDSP_maxmgv(floats, 1, &maxAbs, vDSP_Length(floats.count))
        let scale = max(maxAbs / 127.0, 1e-6)
        var bytes = [Int8](repeating: 0, count: floats.count)
        for i in 0..<floats.count {
            let q = Int32(round(floats[i] / scale))
            bytes[i] = Int8(max(-127, min(127, q)))
        }
        let data = bytes.withUnsafeBytes { Data($0) }
        return (data, scale)
    }

    private func bindText(_ stmt: OpaquePointer?, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT_BRIDGE)
    }

    private func colText(_ stmt: OpaquePointer?, _ idx: Int32) -> String {
        guard let c = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: c)
    }

    private func lastError() -> String {
        db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown sqlite error"
    }
}
