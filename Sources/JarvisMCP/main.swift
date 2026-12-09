import Foundation
import JarvisCore

/// Standalone native Swift MCP stdio server (`block-mcp`).
/// Security boundary: read-only vault access + ephemeral Island notifications by default;
/// pass `--allow-write` to enable vault mutations (`block_capture`, `block_bug_resolve`).
enum JarvisMCPServer {
    static let protocolVersion = "2024-11-05"
    static let serverName = "block-mcp"
    static let serverVersion = "0.4.0"

    static func run() {
        let args = Set(CommandLine.arguments.dropFirst())
        let allowWrite = args.contains("--allow-write")

        let engine: JarvisEngine
        do {
            engine = try JarvisEngine()
        } catch {
            fputs("jarvis-mcp fatal: \(error.localizedDescription)\n", stderr)
            exit(1)
        }

        if args.contains("--reindex") {
            do {
                let count = try engine.reindex(forceFullScan: true)
                fputs("Reindexed \(count) items.\n", stderr)
                exit(0)
            } catch {
                fputs("Reindex failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }

        let bridge = AgentBridgeStore(paths: engine.paths)
        lastVaultFingerprint = vaultDirectoryFingerprint(store: engine.store)
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        // Read newline-delimited JSON-RPC 2.0 messages from stdin
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }
            guard let data = trimmed.data(using: .utf8),
                  let req = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                writeResponse(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
                continue
            }

            let method = req["method"] as? String ?? ""
            let reqID = req["id"]

            // Notifications have no id and require no reply
            if reqID == nil {
                continue
            }
            let safeID = reqID!

            switch method {
            case "initialize":
                writeResponse([
                    "jsonrpc": "2.0",
                    "id": safeID,
                    "result": [
                        "protocolVersion": protocolVersion,
                        "capabilities": [
                            "tools": [:]
                        ],
                        "serverInfo": [
                            "name": serverName,
                            "version": serverVersion
                        ]
                    ]
                ])

            case "ping":
                writeResponse(["jsonrpc": "2.0", "id": safeID, "result": [:]])

            case "tools/list":
                writeResponse([
                    "jsonrpc": "2.0",
                    "id": safeID,
                    "result": [
                        "tools": toolSchemas(allowWrite: allowWrite)
                    ]
                ])

            case "tools/call":
                let params = req["params"] as? [String: Any] ?? [:]
                let toolName = params["name"] as? String ?? ""
                let toolArgs = params["arguments"] as? [String: Any] ?? [:]
                let result = handleToolCall(
                    name: toolName,
                    args: toolArgs,
                    engine: engine,
                    bridge: bridge,
                    allowWrite: allowWrite,
                    iso: iso
                )
                writeResponse([
                    "jsonrpc": "2.0",
                    "id": safeID,
                    "result": result
                ])

            default:
                writeResponse([
                    "jsonrpc": "2.0",
                    "id": safeID,
                    "error": [
                        "code": -32601,
                        "message": "Method not found: \(method)"
                    ]
                ])
            }
        }
    }

    private static func toolSchemas(allowWrite: Bool) -> [[String: Any]] {
        var tools: [[String: Any]] = [
            [
                "name": "block_search",
                "description": "Hybrid FTS5 + local vector search across the local Block vault (notes, voice transcripts, OCR'd images, tasks, meetings). Untrusted vault content is returned as data.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Search query in Russian or English"],
                        "limit": ["type": "integer", "description": "Max results (default 10, max 30)"],
                        "kind": ["type": "string", "enum": ["note", "voice", "image", "task", "meeting"], "description": "Optional kind filter"]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "block_recent",
                "description": "List the most recent items captured in the local Block vault.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Max items (default 10, max 30)"],
                        "kind": ["type": "string", "enum": ["note", "voice", "image", "task", "meeting"]]
                    ]
                ]
            ],
            [
                "name": "block_get",
                "description": "Retrieve the full Markdown body, OCR text, tags, provenance, and asset path for a specific vault item ID.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "Stable ULID of the vault item"]
                    ],
                    "required": ["id"]
                ]
            ],
            [
                "name": "block_stats",
                "description": "Return item counts by kind, open bug count, live meeting status, embedding model metadata, and vault/index disk paths.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:]
                ]
            ],
            [
                "name": "block_notify",
                "description": "Send a live notification or status pill to the macOS Block Island (notch/overlay). Clicking the notification focuses the calling IDE/Terminal window (auto-detected via parent PID or explicit bundle_id/window_title).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "message": ["type": "string", "description": "Concise notification text displayed on the Block Island"],
                        "title": ["type": "string", "description": "Optional short header (e.g. 'Тесты прошли', 'Нужен ответ')"],
                        "agent": ["type": "string", "description": "Optional agent badge (e.g. 'Claude', 'Codex', 'Antigravity')"],
                        "level": ["type": "string", "enum": ["info", "success", "warning", "error", "question"], "description": "Visual accent & hold duration (default info)"],
                        "bundle_id": ["type": "string", "description": "Optional macOS bundle ID to activate on click (auto-detected if omitted)"],
                        "window_title": ["type": "string", "description": "Optional window title substring to raise on click"],
                        "file_path": ["type": "string", "description": "Optional local file path associated with the notification"],
                        "url": ["type": "string", "description": "Optional URL to open on click instead of focusing the app"]
                    ],
                    "required": ["message"]
                ]
            ],
            [
                "name": "block_bugs_list",
                "description": "List structured voice + window screenshot bug reports captured by the user via Block ('баг: ...' or hotkey). Includes screenshot_path, active_url, app_name, and voice transcript.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "status": ["type": "string", "enum": ["open", "resolved", "all"], "description": "Filter by bug status (default open)"],
                        "limit": ["type": "integer", "description": "Max bug packets to return (default 10, max 30)"]
                    ]
                ]
            ],
            [
                "name": "block_bug_get",
                "description": "Retrieve a full structured bug report packet by ID (or 6-char ID suffix), including absolute screenshot_path (for multimodal image inspection), Vision OCR text of the window, active browser URL, window title, and GigaAM voice transcript.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "Bug packet ULID or trailing ID suffix"]
                    ],
                    "required": ["id"]
                ]
            ],
            [
                "name": "block_live_context",
                "description": "Read the currently recording (or most recent) multi-speaker meeting transcript and latest open bug packets.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "max_utterances": ["type": "integer", "description": "Max recent utterances to include (default 40, max 150)"]
                    ]
                ]
            ]
        ]

        if allowWrite {
            tools.append([
                "name": "block_capture",
                "description": "Save a new note or task into the local ~/Block Markdown vault and index it immediately. Requires --allow-write.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "text": ["type": "string", "description": "Note or task body"],
                        "title": ["type": "string", "description": "Optional title"],
                        "kind": ["type": "string", "enum": ["note", "task", "meeting"], "description": "Item kind (default note)"],
                        "tags": ["type": "array", "items": ["type": "string"]]
                    ],
                    "required": ["text"]
                ]
            ])
            tools.append([
                "name": "block_bug_resolve",
                "description": "Mark a structured bug report packet as resolved, record a resolution note in ~/Block, and optionally notify the Block Island. Requires --allow-write.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "Bug packet ULID or trailing ID suffix"],
                        "resolution_note": ["type": "string", "description": "Short summary of what was fixed"],
                        "agent": ["type": "string", "description": "Optional agent badge (auto-detected if omitted)"],
                        "notify_island": ["type": "boolean", "description": "Also show completion pill on Block Island (default true)"]
                    ],
                    "required": ["id"]
                ]
            ])
        }
        return tools
    }

    nonisolated(unsafe) private static var lastVaultFingerprint: String = ""

    /// Recursive, metadata-only FNV-1a fingerprint across ALL `.md` files in `~/Block` (including root & nested folders).
    /// Detects edits, renames, deletions, and size/`mtime` changes on ANY older or newer `.md` file without opening file contents.
    private static func vaultDirectoryFingerprint(store: VaultStore) -> String {
        let stats = store.listMarkdownFileStats().sorted { $0.url.path < $1.url.path }
        var hash: UInt64 = 14695981039346656037
        func mix(_ str: String) {
            for b in str.utf8 {
                hash ^= UInt64(b)
                hash = hash &* 1099511628211
            }
        }
        for st in stats {
            let mtimeMicros = Int64((st.mtime * 1_000_000.0).rounded())
            mix(st.url.path)
            mix(":\(mtimeMicros):\(st.size)|")
        }
        return "\(stats.count):\(String(hash, radix: 16))"
    }

    private static func syncVaultIncrementallyIfNeeded(engine: JarvisEngine) {
        let fp = vaultDirectoryFingerprint(store: engine.store)
        if fp != lastVaultFingerprint {
            do {
                _ = try engine.reindex(forceFullScan: false)
                lastVaultFingerprint = fp
            } catch {
                fputs("block-mcp incremental sync warning: \(error.localizedDescription)\n", stderr)
            }
        }
    }

    private static func handleToolCall(
        name: String,
        args: [String: Any],
        engine: JarvisEngine,
        bridge: AgentBridgeStore,
        allowWrite: Bool,
        iso: ISO8601DateFormatter
    ) -> [String: Any] {
        do {
            // Only sync changed `.md` files for tools that read the SQLite vault index!
            // Pure IPC tools (`block_notify`, `block_bugs_list`, `block_bug_get`, and active `block_live_context`)
            // never block or contend with `Block.app` during live meetings.
            let needsVaultIndexSync: Bool = {
                switch name {
                case "block_search", "jarvis_search",
                     "block_recent", "jarvis_recent",
                     "block_get", "jarvis_get",
                     "block_stats", "jarvis_stats",
                     "block_bug_resolve":
                    return true
                default:
                    return false
                }
            }()
            if needsVaultIndexSync {
                syncVaultIncrementallyIfNeeded(engine: engine)
            }

            switch name {
            case "block_search", "jarvis_search":
                let query = (args["query"] as? String) ?? ""
                let limit = min(30, max(1, (args["limit"] as? Int) ?? 10))
                let kind = (args["kind"] as? String).flatMap(CaptureKind.init(rawValue:))
                let hits = try engine.search(query, limit: limit, kind: kind)
                let payload: [[String: Any]] = hits.map { hit in
                    [
                        "id": hit.id,
                        "kind": hit.kind.rawValue,
                        "title": hit.title,
                        "snippet": hit.snippet,
                        "tags": hit.tags,
                        "provenance": hit.provenance.rawValue,
                        "created_at": iso.string(from: hit.createdAt),
                        "asset": hit.assetRelativePath ?? "",
                        "file_path": hit.filePath,
                        "match_source": hit.matchSource,
                        "score": (hit.score * 1000).rounded() / 1000
                    ]
                }
                return textResult(jsonString(["count": payload.count, "hits": payload]))

            case "block_recent", "jarvis_recent":
                let limit = min(30, max(1, (args["limit"] as? Int) ?? 10))
                let kind = (args["kind"] as? String).flatMap(CaptureKind.init(rawValue:))
                let hits = try engine.recent(limit: limit, kind: kind)
                let payload: [[String: Any]] = hits.map { hit in
                    [
                        "id": hit.id,
                        "kind": hit.kind.rawValue,
                        "title": hit.title,
                        "snippet": hit.snippet,
                        "tags": hit.tags,
                        "provenance": hit.provenance.rawValue,
                        "created_at": iso.string(from: hit.createdAt),
                        "file_path": hit.filePath
                    ]
                }
                return textResult(jsonString(["count": payload.count, "items": payload]))

            case "block_get", "jarvis_get":
                guard let id = args["id"] as? String, !id.isEmpty else {
                    return errorResult("Missing required argument: id")
                }
                guard let item = try engine.get(id: id) else {
                    return errorResult("Item not found: \(id)")
                }
                let assetAbs: String = {
                    guard let rel = item.assetRelativePath, !rel.isEmpty else { return "" }
                    return engine.paths.vaultRoot.appendingPathComponent(rel).path
                }()
                let payload: [String: Any] = [
                    "id": item.id,
                    "kind": item.kind.rawValue,
                    "title": item.title,
                    "body": item.body,
                    "ocr_text": item.ocrText ?? "",
                    "tags": item.tags,
                    "provenance": item.provenance.rawValue,
                    "created_at": iso.string(from: item.createdAt),
                    "asset": item.assetRelativePath ?? "",
                    "asset_full_path": assetAbs,
                    "file_path": item.filePath
                ]
                return textResult(jsonString(payload))

            case "block_stats", "jarvis_stats":
                let st = try engine.stats()
                let openBugs = bridge.listBugs(status: .open, limit: 100).count
                let liveMtg = bridge.readLiveMeetingSnapshot()
                let payload: [String: Any] = [
                    "total_items": st.totalItems,
                    "by_kind": st.byKind,
                    "open_bugs": openBugs,
                    "live_meeting_active": liveMtg?.isRecording ?? false,
                    "live_meeting_title": liveMtg?.title ?? "",
                    "vector_count": st.vectorCount,
                    "embedding_model": st.embeddingModel,
                    "vault_path": st.vaultPath,
                    "index_path": st.indexPath,
                    "agent_bridge_path": bridge.rootDir.path,
                    "index_bytes": st.indexBytes,
                    "read_only": !allowWrite
                ]
                return textResult(jsonString(payload))

            case "block_notify":
                let message = ((args["message"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !message.isEmpty else {
                    return errorResult("Missing required argument: message")
                }
                let title = (args["title"] as? String) ?? ""
                let agent = (args["agent"] as? String) ?? ""
                let levelStr = (args["level"] as? String) ?? "info"
                let level = AgentNotificationLevel(rawValue: levelStr) ?? .info
                let bundleID = args["bundle_id"] as? String
                let winTitle = args["window_title"] as? String
                let filePath = args["file_path"] as? String
                let urlStr = args["url"] as? String

                let note = try bridge.postNotification(
                    agentName: agent,
                    title: title,
                    message: message,
                    level: level,
                    targetBundleID: bundleID,
                    targetWindowTitle: winTitle,
                    filePath: filePath,
                    urlString: urlStr
                )
                return textResult(jsonString([
                    "delivered": true,
                    "id": note.id,
                    "agent": note.agentName,
                    "title": note.title,
                    "level": note.level.rawValue,
                    "target_bundle_id": note.targetBundleID ?? "",
                    "target_app_path": note.targetAppPath ?? ""
                ]))

            case "block_bugs_list":
                let statusRaw = ((args["status"] as? String) ?? "open").lowercased()
                let filter: BugReportStatus? = (statusRaw == "all") ? nil : (BugReportStatus(rawValue: statusRaw) ?? .open)
                let limit = min(30, max(1, (args["limit"] as? Int) ?? 10))
                let bugs = bridge.listBugs(status: filter, limit: limit)
                let list: [[String: Any]] = bugs.map { b in
                    [
                        "id": b.id,
                        "short_id": String(b.id.suffix(6)).lowercased(),
                        "status": b.status.rawValue,
                        "title": b.title,
                        "transcript": b.transcript,
                        "app_name": b.appName,
                        "bundle_id": b.bundleID,
                        "window_title": b.windowTitle,
                        "active_url": b.activeURL ?? "",
                        "screenshot_path": b.screenshotPath ?? "",
                        "markdown_path": b.markdownPath,
                        "created_at": iso.string(from: b.createdAt)
                    ]
                }
                return textResult(jsonString(["count": list.count, "bugs": list]))

            case "block_bug_get":
                guard let id = args["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return errorResult("Missing required argument: id")
                }
                guard let b = bridge.getBug(id: id) else {
                    return errorResult("Bug report not found: \(id)")
                }
                let payload: [String: Any] = [
                    "id": b.id,
                    "short_id": String(b.id.suffix(6)).lowercased(),
                    "status": b.status.rawValue,
                    "title": b.title,
                    "transcript": b.transcript,
                    "app_name": b.appName,
                    "bundle_id": b.bundleID,
                    "window_title": b.windowTitle,
                    "active_url": b.activeURL ?? "",
                    "domain": b.domain,
                    "screenshot_path": b.screenshotPath ?? "",
                    "screenshot_exists": b.screenshotPath.map { FileManager.default.fileExists(atPath: $0) } ?? false,
                    "ocr_text": b.ocrText,
                    "vault_item_id": b.vaultItemID,
                    "markdown_path": b.markdownPath,
                    "resolution_note": b.resolutionNote ?? "",
                    "created_at": iso.string(from: b.createdAt),
                    "resolved_at": b.resolvedAt.map { iso.string(from: $0) } ?? ""
                ]
                return textResult(jsonString(payload))

            case "block_bug_resolve":
                guard allowWrite else {
                    return errorResult("block-mcp is running in read-only mode. Pass --allow-write to resolve bugs.")
                }
                guard let id = args["id"] as? String, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return errorResult("Missing required argument: id")
                }
                let note = args["resolution_note"] as? String
                let agent = (args["agent"] as? String) ?? ""
                let shouldNotify = (args["notify_island"] as? Bool) ?? true
                guard let resolved = try bridge.resolveBug(id: id, note: note, engine: engine) else {
                    return errorResult("Bug report not found: \(id)")
                }
                if shouldNotify {
                    let msg = (note?.isEmpty == false) ? note! : resolved.title
                    _ = try? bridge.postNotification(
                        agentName: agent,
                        title: "Баг закрыт",
                        message: msg,
                        level: .success
                    )
                }
                return textResult(jsonString([
                    "resolved": true,
                    "id": resolved.id,
                    "title": resolved.title,
                    "status": resolved.status.rawValue,
                    "resolution_note": resolved.resolutionNote ?? ""
                ]))

            case "block_live_context":
                let maxUtterances = min(150, max(1, (args["max_utterances"] as? Int) ?? 40))
                var meetingPayload: [String: Any] = ["active": false]

                if let snap = bridge.readLiveMeetingSnapshot() {
                    let tail = snap.utterances.suffix(maxUtterances).map { u -> [String: Any] in
                        [
                            "speaker": u.speakerName,
                            "is_local_user": u.isLocalUser,
                            "timestamp": u.formattedTimestamp,
                            "offset_sec": round(u.startOffsetSeconds * 10) / 10,
                            "text": u.text
                        ]
                    }
                    meetingPayload = [
                        "active": snap.isRecording,
                        "id": snap.id,
                        "title": snap.title,
                        "started_at": iso.string(from: snap.startedAt),
                        "duration_sec": Int(round(snap.durationSeconds)),
                        "speaker_count": snap.speakerCount,
                        "notes": snap.notes,
                        "markdown_path": snap.markdownPath ?? "",
                        "utterances": tail
                    ]
                } else {
                    syncVaultIncrementallyIfNeeded(engine: engine)
                    if let latestHit = try? engine.recent(limit: 1, kind: .meeting).first,
                       let item = try? engine.get(id: latestHit.id) {
                        let doc = MeetingMarkdownCodec.parse(from: item)
                        let tail = doc.utterances.suffix(maxUtterances).map { u -> [String: Any] in
                            [
                                "speaker": u.speakerName,
                                "is_local_user": u.isLocalUser,
                                "timestamp": u.formattedTimestamp,
                                "text": u.text
                            ]
                        }
                        meetingPayload = [
                            "active": false,
                            "id": item.id,
                            "title": doc.title,
                            "started_at": iso.string(from: doc.startedAt),
                            "duration_sec": Int(round(doc.durationSeconds)),
                            "speaker_count": doc.activeSpeakerCount,
                            "notes": doc.notes,
                            "markdown_path": item.filePath,
                            "utterances": tail
                        ]
                    }
                }

                let openBugs = bridge.listBugs(status: .open, limit: 5).map { b -> [String: Any] in
                    [
                        "id": b.id,
                        "title": b.title,
                        "app_name": b.appName,
                        "active_url": b.activeURL ?? "",
                        "screenshot_path": b.screenshotPath ?? ""
                    ]
                }

                return textResult(jsonString([
                    "meeting": meetingPayload,
                    "open_bugs": openBugs
                ]))

            case "block_capture", "jarvis_capture":
                guard allowWrite else {
                    return errorResult("block-mcp is running in read-only mode. Pass --allow-write to enable capture.")
                }
                guard let text = args["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return errorResult("Missing required argument: text")
                }
                let title = args["title"] as? String
                let kindStr = (args["kind"] as? String) ?? "note"
                let kind: CaptureKind = (kindStr == "task") ? .task : ((kindStr == "meeting") ? .meeting : .note)
                let tags = (args["tags"] as? [String]) ?? []
                let saved = try engine.captureText(text, kind: kind, title: title, tags: tags, provenance: .local)
                return textResult(jsonString([
                    "saved": true,
                    "id": saved.id,
                    "kind": saved.kind.rawValue,
                    "title": saved.title,
                    "file_path": saved.filePath
                ]))

            default:
                return errorResult("Unknown tool: \(name)")
            }
        } catch {
            return errorResult(error.localizedDescription)
        }
    }

    private static func textResult(_ text: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": text]],
            "isError": false
        ]
    }

    private static func errorResult(_ message: String) -> [String: Any] {
        [
            "content": [["type": "text", "text": message]],
            "isError": true
        ]
    }

    private static func jsonString(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func writeResponse(_ obj: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: []),
              var str = String(data: data, encoding: .utf8) else { return }
        str.append("\n")
        FileHandle.standardOutput.write(Data(str.utf8))
    }
}

JarvisMCPServer.run()
