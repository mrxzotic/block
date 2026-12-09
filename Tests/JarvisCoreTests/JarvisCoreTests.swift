import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import JarvisCore

private func makeTempPaths() -> JarvisPaths {
    let base = FileManager.default.temporaryDirectory
        .appendingPathComponent("jarvis-test-\(UUID().uuidString)", isDirectory: true)
    return JarvisPaths(
        vaultRoot: base.appendingPathComponent("vault", isDirectory: true),
        indexDirectory: base.appendingPathComponent("index", isDirectory: true)
    )
}

@Test func captureAndHybridSearchCyrillicAndEnglish() throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let engine = try JarvisEngine(paths: paths)
    let saved1 = try engine.captureText("Перенести созвоны Acme с Granola на локальный Core Audio Tap #audio #mac")
    let saved2 = try engine.captureText("todo: Проверить перламутровый градиент для состояния успеха #design")

    #expect(saved1.kind == .note)
    #expect(saved2.kind == .task)
    #expect(saved1.tags.contains("audio"))
    #expect(saved2.tags.contains("design"))
    #expect(FileManager.default.fileExists(atPath: saved1.filePath))

    let ruHits = try engine.search("перламутровый")
    #expect(ruHits.first?.id == saved2.id)

    let enHits = try engine.search("Acme Granola")
    #expect(enHits.first?.id == saved1.id)

    let taskOnly = try engine.search("", kind: .task)
    #expect(taskOnly.count == 1)
    #expect(taskOnly.first?.id == saved2.id)

    let fetched = try engine.get(id: saved1.id)
    #expect(fetched?.title == saved1.title)
    #expect(fetched?.provenance == .local)

    // Regression: FTS5 reserved keywords / punctuation must never break MATCH syntax
    let opHits = try engine.search("Acme NOT OR NEAR \"Granola\" -test")
    #expect(opHits.first?.id == saved1.id)
}

@Test func externalMarkdownSyncAndPrune() throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let engine = try JarvisEngine(paths: paths)
    let item = try engine.captureText("Первая заметка в локальном хранилище")
    #expect(try engine.stats().totalItems == 1)

    let extURL = paths.folder(for: .note).appendingPathComponent("external-note.md")
    try "# Внешняя идея\nПроверка синхронизации FSEvents и SQLite".write(to: extURL, atomically: true, encoding: .utf8)

    let countAfterAdd = try engine.reindex()
    #expect(countAfterAdd == 2)
    #expect((try engine.search("FSEvents")).isEmpty == false)

    try FileManager.default.removeItem(atPath: item.filePath)
    let countAfterDelete = try engine.reindex()
    #expect(countAfterDelete == 1)
    #expect(try engine.get(id: item.id) == nil)
}

@Test func heicCompressionAndVisionOCR() throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let imgURL = paths.vaultRoot.deletingLastPathComponent().appendingPathComponent("sample.png")
    try FileManager.default.createDirectory(at: imgURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let width = 640, height = 200
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil, width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: 0, space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(red: 0.97, green: 0.97, blue: 0.95, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1)
    ctx.fill(CGRect(x: 40, y: 60, width: 560, height: 80))

    let cg = ctx.makeImage()!
    let dest = CGImageDestinationCreateWithURL(imgURL as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, cg, nil)
    #expect(CGImageDestinationFinalize(dest))

    let engine = try JarvisEngine(paths: paths)
    let saved = try engine.captureImage(from: imgURL, note: "Тестовый референс из Pinterest")
    #expect(saved.kind == .image)
    #expect(saved.assetRelativePath != nil)

    let fullAsset = paths.vaultRoot.appendingPathComponent(saved.assetRelativePath!)
    #expect(FileManager.default.fileExists(atPath: fullAsset.path))
    #expect(fullAsset.pathExtension == "heic" || fullAsset.pathExtension == "jpg")
}

// MARK: - Feature 1 Tests: Multi-Speaker Meeting Codec, Section Collapsing & Voiceprint Clustering

@Test func meetingMarkdownRoundTripSpeakerRenameAndMerging() throws {
    var doc = MeetingDocument(
        title: "Итоги пилота - компания «Acme»",
        startedAt: Date(timeIntervalSince1970: 1_776_775_800),
        durationSeconds: 0,
        notes: "Подготовить КП на 20 лицензий"
    )

    doc.addSection(title: "Как прошел пилот и обратная связь команды")
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user",
        speakerName: "Александр",
        colorIndex: 0,
        isLocalUser: true,
        startOffsetSeconds: 65,
        endOffsetSeconds: 69,
        text: "Так, а что у нас по незакрытому?"
    ))
    // Consecutive utterance by same speaker within 3.8s -> must merge seamlessly!
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user",
        speakerName: "Александр",
        colorIndex: 0,
        isLocalUser: true,
        startOffsetSeconds: 70.5,
        endOffsetSeconds: 72.5,
        text: "Интеграция с их CRM вроде висела."
    ))
    #expect(doc.utterances.count == 1)
    #expect(doc.utterances[0].text == "Так, а что у нас по незакрытому? Интеграция с их CRM вроде висела.")
    #expect(doc.sections[0].beforeUtteranceID == doc.utterances[0].id)

    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1",
        speakerName: "Спикер 1",
        colorIndex: 1,
        isLocalUser: false,
        startOffsetSeconds: 73,
        endOffsetSeconds: 82,
        text: "Да, на мне. Контакты уже синхронятся, базовое все работает."
    ))

    doc.addSection(title: "Договоренности и следующие шаги")
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_2",
        speakerName: "Сергей",
        colorIndex: 2,
        isLocalUser: false,
        startOffsetSeconds: 129,
        endOffsetSeconds: 136,
        text: "Они про двадцать говорили. Давайте от двадцати считать."
    ))

    // Rename Спикер 1 -> Виктор across all utterances
    doc.renameSpeaker(id: "remote_1", to: "Виктор")
    #expect(doc.utterances[1].speakerName == "Виктор")
    #expect(doc.activeSpeakerCount == 3)
    #expect(MeetingTimeFormatter.russianSpeakersCount(1) == "1 спикер")
    #expect(MeetingTimeFormatter.russianSpeakersCount(3) == "3 спикера")
    #expect(MeetingTimeFormatter.russianSpeakersCount(5) == "5 спикеров")
    #expect(MeetingTimeFormatter.russianSpeakersCount(12) == "12 спикеров")

    // Persist in real VaultStore + SearchIndex and round-trip parse back
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }
    let engine = try JarvisEngine(paths: paths)
    let serialized = MeetingMarkdownCodec.serializeBody(doc)
    let saved = try engine.store.saveCapture(kind: .meeting, title: doc.title, body: serialized, tags: ["meeting"])
    try engine.index.upsert(saved)

    let parsed = MeetingMarkdownCodec.parse(from: saved)
    #expect(parsed.title == doc.title)
    #expect(parsed.notes == "Подготовить КП на 20 лицензий")
    #expect(parsed.utterances.count == 3)
    #expect(parsed.utterances[0].speakerName == "Александр")
    #expect(parsed.utterances[0].isLocalUser == true)
    #expect(parsed.utterances[0].formattedTimestamp == "1:05")
    #expect(parsed.utterances[1].speakerName == "Виктор")
    #expect(parsed.utterances[1].colorIndex == 1)
    #expect(parsed.utterances[2].speakerName == "Сергей")
    #expect(parsed.utterances[2].formattedTimestamp == "2:09")
    #expect(parsed.sections.count == 2)
    #expect(parsed.sections[0].title == "Как прошел пилот и обратная связь команды")
    #expect(parsed.sections[1].title == "Договоренности и следующие шаги")
}

@Test func onlineVoiceprintClustererSeparatesDistinctSpeakersAndIgnoresGainAndShortInterjections() {
    func synthesizeVoice(f0: Double, formantPeakHz: Double, durationSec: Double, amplitude: Float) -> [Float] {
        let sr = 16_000.0
        let count = Int(sr * durationSec)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sr
            var sample = 0.0
            for h in 1...18 {
                let freq = f0 * Double(h)
                if freq >= 7_200 { break }
                let formantDiff = (freq - formantPeakHz) / 380.0
                let env = exp(-0.5 * formantDiff * formantDiff) + 0.18 / Double(h)
                sample += env * sin(2.0 * .pi * freq * t)
            }
            out[i] = Float(sample * 0.22) * amplitude
        }
        return out
    }

    let clusterer = OnlineVoiceprintClusterer(maxRemoteSpeakers: 6)

    // Speaker A: deep baritone (F0 = 108 Hz, low formant = 550 Hz)
    let voiceA1 = synthesizeVoice(f0: 108, formantPeakHz: 550, durationSec: 1.8, amplitude: 0.7)
    let cA1 = clusterer.assignRemoteSpeaker(samples16k: voiceA1)
    #expect(cA1.speakerID == "remote_1")

    // Speaker B: higher voice (F0 = 225 Hz, bright formant = 2100 Hz)
    let voiceB1 = synthesizeVoice(f0: 225, formantPeakHz: 2100, durationSec: 1.8, amplitude: 0.7)
    let cB1 = clusterer.assignRemoteSpeaker(samples16k: voiceB1)
    #expect(cB1.speakerID == "remote_2")

    // Speaker A returns much quieter (0.2x amplitude) -> must STILL match remote_1 (gain-invariant!)
    let voiceA2Quiet = synthesizeVoice(f0: 110, formantPeakHz: 560, durationSec: 1.6, amplitude: 0.2)
    let cA2 = clusterer.assignRemoteSpeaker(samples16k: voiceA2Quiet)
    #expect(cA2.speakerID == "remote_1")

    // Short 0.4s interjection ("Да") -> must attach to an existing speaker instead of spawning remote_3
    let shortAck = synthesizeVoice(f0: 170, formantPeakHz: 1200, durationSec: 0.4, amplitude: 0.5)
    let cShort = clusterer.assignRemoteSpeaker(samples16k: shortAck)
    #expect(cShort.speakerID == "remote_1" || cShort.speakerID == "remote_2")

    // Edge case: pure silence / empty array -> never crashes or divides by zero
    let silence = [Float](repeating: 0, count: 8000)
    let cSil = clusterer.assignRemoteSpeaker(samples16k: silence)
    #expect(cSil.speakerIndex >= 1)
    let cEmpty = clusterer.assignRemoteSpeaker(samples16k: [])
    #expect(cEmpty.speakerIndex >= 1)
}

// MARK: - Feature 2 & 4 Tests: Spatial Table OCR -> TSV, Irreversible PII Redaction, Screen Math Sum

@Test func spatialTableReconstructsDenseAndSparseGridsAndEndToEndVisionOCR() throws {
    // 1) Sparse table geometry test: Row 2 has NO cell in middle column (0.45..0.55) -> must emit empty tab `\t\t`!
    let sparseCells: [SpatialTextCell] = [
        SpatialTextCell(text: "Канал", minX: 0.08, maxX: 0.22, centerY: 0.15, height: 0.04),
        SpatialTextCell(text: "Лиды", minX: 0.44, maxX: 0.56, centerY: 0.15, height: 0.04),
        SpatialTextCell(text: "Выручка", minX: 0.76, maxX: 0.92, centerY: 0.15, height: 0.04),

        SpatialTextCell(text: "Telegram", minX: 0.08, maxX: 0.24, centerY: 0.32, height: 0.04),
        // Middle column intentionally blank on row 2!
        SpatialTextCell(text: "450 000", minX: 0.78, maxX: 0.92, centerY: 0.32, height: 0.04),

        SpatialTextCell(text: "Поиск", minX: 0.08, maxX: 0.20, centerY: 0.49, height: 0.04),
        SpatialTextCell(text: "128", minX: 0.46, maxX: 0.54, centerY: 0.49, height: 0.04),
        SpatialTextCell(text: "910 000", minX: 0.78, maxX: 0.92, centerY: 0.49, height: 0.04)
    ]

    let table = VisionScreenshotTools.reconstructTable(from: sparseCells)
    #expect(table.rowCount == 3)
    #expect(table.columnCount == 3)
    #expect(table.grid[0] == ["Канал", "Лиды", "Выручка"])
    #expect(table.grid[1] == ["Telegram", "", "450 000"])
    #expect(table.grid[2] == ["Поиск", "128", "910 000"])
    #expect(table.tsv.contains("Telegram\t\t450 000"))

    // Empty edge case
    let emptyTable = VisionScreenshotTools.reconstructTable(from: [])
    #expect(emptyTable.isEmpty)

    // 2) Real rendered image -> Apple Vision Neural Engine -> TSV
    let rendered = renderTextLinesImage(
        width: 960,
        height: 320,
        draws: [
            ("Product", CGPoint(x: 50, y: 240)),
            ("Qty", CGPoint(x: 420, y: 240)),
            ("Price", CGPoint(x: 720, y: 240)),
            ("Alpha", CGPoint(x: 50, y: 150)),
            ("12", CGPoint(x: 420, y: 150)),
            ("2400", CGPoint(x: 720, y: 150)),
            ("Beta", CGPoint(x: 50, y: 60)),
            ("35", CGPoint(x: 420, y: 60)),
            ("8900", CGPoint(x: 720, y: 60))
        ]
    )
    let ocrTable = VisionScreenshotTools.extractTableTSV(from: rendered)
    #expect(ocrTable.rowCount == 3)
    #expect(ocrTable.columnCount == 3)
    #expect(ocrTable.tsv.contains("\t"))
    #expect(ocrTable.tsv.contains("2400"))
    #expect(ocrTable.tsv.contains("8900"))
}

@Test func piiDetectorAndIrreversiblePixelRedactionDestroySecretsInOCR() throws {
    let openAIKey = ["sk", "proj", "AbCdEfGhIjKlMnOpQrStUv123456"].joined(separator: "-")
    let githubToken = ["ghp", "1234567890abcdefghijklmnopqr"].joined(separator: "_")
    let sample = """
    OPENAI_API_KEY=\(openAIKey)
    GitHub: \(githubToken)
    Email: founder@acme.example
    Тел: +7 (999) 123-45-67 и 8 916 555-44-33
    Карта: 4242 4242 4242 4242
    Обычный заказ № 202604 и сумма 150 000 руб.
    """
    let matches = VisionScreenshotTools.findPIIMatches(in: sample)
    let kinds = Set(matches.map(\.kind))
    #expect(kinds.contains("api_key") || kinds.contains("secret"))
    #expect(kinds.contains("email"))
    #expect(kinds.contains("phone"))
    #expect(kinds.contains("card"))
    // Normal order ID / ruble amount must NOT be matched as PII
    #expect(!matches.contains(where: { $0.matchedText.contains("202604") }))

    // Render an actual screenshot image containing a live-looking secret & email, redact it, and re-run Vision OCR!
    let renderedOpenAIKey = ["sk", "proj", "ZyXwVuTsRqPoNmLkJiHgFeDcBa9876"].joined(separator: "-")
    let secretImg = renderTextLinesImage(
        width: 1100,
        height: 280,
        draws: [
            ("PUBLIC HEADER REPORT 2026", CGPoint(x: 48, y: 205)),
            (renderedOpenAIKey, CGPoint(x: 48, y: 125)),
            ("user@acme-demo.com", CGPoint(x: 48, y: 50))
        ]
    )

    let beforeOCR = VisionPipeline.runOCR(cgImage: secretImg)
    #expect(beforeOCR.contains("sk-" + "proj-"))
    #expect(beforeOCR.lowercased().contains("acme-demo.com"))

    let redacted = try VisionScreenshotTools.redactPII(in: secretImg)
    #expect(redacted.redactedCount >= 2)
    #expect(!redacted.pngData.isEmpty)

    // Verify pixels were genuinely destroyed (not recoverable by OCR!) while public header remains readable!
    let afterOCR = VisionPipeline.runOCR(cgImage: redacted.cgImage)
    #expect(!afterOCR.contains("ZyXwVuTs"))
    #expect(!afterOCR.lowercased().contains("acme-demo.com"))
    #expect(afterOCR.uppercased().contains("PUBLIC"))
}

@Test func screenMathExtractorSumsFormattedNumbersAndIgnoresDatesTimesAndListIndices() {
    let ocr = """
    1. Итоги пилота 21.04.2026 15:30 (v0.4.0)
    2. Лицензии: 120 500,50 ₽
    3. Доп. трафик: $1,250.00
    Скидка: -500
    Конверсия: 24.5%
    Тел: +7 (999) 123-45-67
    """
    let summary = VisionScreenshotTools.extractAndSumNumbers(from: ocr)
    #expect(summary != nil)
    #expect(summary?.count == 3)
    #expect(abs((summary?.sum ?? 0) - 121_250.50) < 0.01)
    #expect(summary?.copyValue == "121250.5")

    // Edge case: no numbers at all
    #expect(VisionScreenshotTools.extractAndSumNumbers(from: "Просто текст без цифр") == nil)
}

// MARK: - Feature 3 Tests: AgentBridgeStore & Live `block-mcp` Subprocess JSON-RPC Integration

@Test func agentBridgeNotificationsBugLifecycleAndMCPSubprocessEndToEnd() throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let engine = try JarvisEngine(paths: paths)
    let bridge = AgentBridgeStore(paths: paths)

    // 1) Notification sanitization (forbidden `ё` and `—` stripped automatically!)
    let note = try bridge.postNotification(
        agentName: "Claude",
        title: "Всё готово — билд зелёный",
        message: "Проверил 14 тестов — ошибок нет",
        level: .success,
        targetBundleID: "com.mitchellh.ghostty",
        broadcastDistributed: false
    )
    #expect(!note.title.contains("ё"))
    #expect(!note.title.contains("\u{2014}"))
    #expect(bridge.listNotifications(unreadOnly: true).count == 1)
    bridge.markNotificationRead(id: note.id)
    #expect(bridge.listNotifications(unreadOnly: true).isEmpty)

    // 2) Structured bug packet save + short-ID lookup + live meeting snapshot
    let savedTask = try engine.captureText("Кнопка сохранения не реагирует при пустом поле ИНН #bug", kind: .task, title: "Баг: пустой ИНН")
    let bug = try bridge.saveBugPacket(BugReportPacket(
        title: "Баг: пустой ИНН",
        transcript: "Кнопка сохранения не реагирует при пустом поле ИНН",
        appName: "Aside",
        bundleID: "com.aside.browser",
        windowTitle: "Acme Desk - Сделка #42",
        activeURL: "http://localhost:3000/deals/42?tab=finance",
        domain: "localhost",
        screenshotPath: "/tmp/fake_bug.png",
        ocrText: "HTTP 500 Internal Server Error",
        vaultItemID: savedTask.id,
        markdownPath: savedTask.filePath
    ), broadcastDistributed: false)

    let shortSuffix = String(bug.id.suffix(6)).lowercased()
    #expect(bridge.getBug(id: shortSuffix)?.id == bug.id)

    bridge.writeLiveMeetingSnapshot(LiveMeetingSnapshot(
        id: "MTG01",
        isRecording: true,
        title: "Созвон по релизу",
        startedAt: Date(),
        durationSeconds: 185,
        speakerCount: 2,
        utterances: [
            MeetingUtterance(speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true, startOffsetSeconds: 12, endOffsetSeconds: 16, text: "Проверяем мост с агентами.")
        ],
        sections: [],
        notes: "",
        vaultItemID: nil,
        markdownPath: nil
    ))

    // 3) Spawn actual compiled `jarvis-mcp` (`block-mcp`) binary over stdio pipes!
    let mcpBin = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/debug/jarvis-mcp")

    if FileManager.default.isExecutableFile(atPath: mcpBin.path) {
        let proc = Process()
        proc.executableURL = mcpBin
        proc.arguments = ["--allow-write"]
        var env = ProcessInfo.processInfo.environment
        env["BLOCK_VAULT_DIR"] = paths.vaultRoot.path
        env["BLOCK_INDEX_DIR"] = paths.indexDirectory.path
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        try proc.run()

        // In-place external modification of an existing Markdown file (same file count in directory!)
        // must invalidate `vaultDirectoryFingerprint` and be picked up by the very next `block_search`!
        Thread.sleep(forTimeInterval: 0.02)
        var editedRaw = try String(contentsOfFile: savedTask.filePath, encoding: .utf8)
        editedRaw += "\nДополнение из внешнего редактора: UniqueInPlaceEditToken777\n"
        try editedRaw.write(toFile: savedTask.filePath, atomically: false, encoding: .utf8)

        let requests: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "tools/list"],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "block_bugs_list", "arguments": ["status": "open"]]],
            ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "block_bug_get", "arguments": ["id": shortSuffix]]],
            ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "block_live_context", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "block_bug_resolve", "arguments": ["id": shortSuffix, "resolution_note": "Добавлена валидация ИНН", "notify_island": false]]],
            ["jsonrpc": "2.0", "id": 6, "method": "tools/call", "params": ["name": "block_notify", "arguments": ["agent": "Codex", "title": "Готово", "message": "Патч применен", "level": "success"]]],
            ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "block_search", "arguments": ["query": "UniqueInPlaceEditToken777"]]]
        ]

        for req in requests {
            var data = try JSONSerialization.data(withJSONObject: req)
            data.append(0x0A)
            try inPipe.fileHandleForWriting.write(contentsOf: data)
        }
        try inPipe.fileHandleForWriting.close()

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)

        let outLines = String(decoding: outData, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        #expect(outLines.count == 7)

        func extractInnerToolJSON(_ rawLine: String) throws -> [String: Any] {
            let rpc = try JSONSerialization.jsonObject(with: Data(rawLine.utf8)) as? [String: Any]
            let res = rpc?["result"] as? [String: Any]
            let content = (res?["content"] as? [[String: Any]])?.first
            let innerText = (content?["text"] as? String) ?? "{}"
            return (try JSONSerialization.jsonObject(with: Data(innerText.utf8)) as? [String: Any]) ?? [:]
        }

        // Verify tools/list includes all new bidirectional bridge tools
        #expect(outLines[0].contains("block_notify"))
        #expect(outLines[0].contains("block_bugs_list"))
        #expect(outLines[0].contains("block_bug_get"))
        #expect(outLines[0].contains("block_bug_resolve"))
        #expect(outLines[0].contains("block_live_context"))

        // Verify bug_get returned exact OCR + localhost URL
        let bugGetJSON = try extractInnerToolJSON(outLines[2])
        #expect((bugGetJSON["active_url"] as? String) == "http://localhost:3000/deals/42?tab=finance")
        #expect((bugGetJSON["ocr_text"] as? String) == "HTTP 500 Internal Server Error")

        // Verify live_context returned active meeting utterance
        let liveCtxJSON = try extractInnerToolJSON(outLines[3])
        let mtgObj = liveCtxJSON["meeting"] as? [String: Any]
        #expect((mtgObj?["active"] as? Bool) == true)
        let utts = (mtgObj?["utterances"] as? [[String: Any]]) ?? []
        #expect((utts.first?["text"] as? String) == "Проверяем мост с агентами.")

        // Verify bug is now resolved on disk
        #expect(bridge.getBug(id: bug.id)?.status == .resolved)
        #expect(bridge.getBug(id: bug.id)?.resolutionNote == "Добавлена валидация ИНН")

        // Verify in-place external file edit was indexed by block-mcp
        let inPlaceSearchJSON = try extractInnerToolJSON(outLines[6])
        #expect((inPlaceSearchJSON["count"] as? Int) == 1)
    }
}

@Test func meetingChronologicalInsertionEchoDedupAndLosslessHourDuration() {
    var doc = MeetingDocument(
        title: "Стратегическая сессия",
        startedAt: Date(timeIntervalSince1970: 1_776_780_000),
        durationSeconds: 3_942 // 1 ч 5 мин 42 сек
    )

    // 1) Short mic utterance at 14.0s finishes ASR BEFORE longer remote utterance that started at 10.0s:
    // chronological insertion must place 10.0s ahead of 14.0s!
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user",
        speakerName: "Александр",
        colorIndex: 0,
        isLocalUser: true,
        startOffsetSeconds: 14.0,
        endOffsetSeconds: 15.2,
        text: "Да, понял."
    ))
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1",
        speakerName: "Виктор",
        colorIndex: 1,
        isLocalUser: false,
        startOffsetSeconds: 10.0,
        endOffsetSeconds: 13.8,
        text: "Смотри, мы выкатили обновление биллинга вчера вечером."
    ))
    #expect(doc.utterances.count == 2)
    #expect(doc.utterances[0].speakerID == "remote_1")
    #expect(doc.utterances[1].speakerID == "local_user")

    // 2) Loudspeaker acoustic echo deduplication: remote speaker speaks at 30.0s,
    // and laptop mic picks up the same phrase at 30.4s -> duplicate mic echo must be dropped!
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1",
        speakerName: "Виктор",
        colorIndex: 1,
        isLocalUser: false,
        startOffsetSeconds: 30.0,
        endOffsetSeconds: 35.0,
        text: "Давайте зафиксируем пилот на двадцать пять рабочих мест"
    ))
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user",
        speakerName: "Александр",
        colorIndex: 0,
        isLocalUser: true,
        startOffsetSeconds: 30.5,
        endOffsetSeconds: 34.8,
        text: "зафиксируем пилот на двадцать пять рабочих мест"
    ))
    #expect(doc.utterances.count == 3)
    #expect(doc.utterances.last?.speakerID == "remote_1")

    // Genuine distinct local reply right after remote speech must NOT be dropped
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user",
        speakerName: "Александр",
        colorIndex: 0,
        isLocalUser: true,
        startOffsetSeconds: 35.5,
        endOffsetSeconds: 39.0,
        text: "Договорились, сегодня пришлю договор\n### 1. Строка внутри текста не должна ломать секции"
    ))
    #expect(doc.utterances.count == 4)

    // 3) Lossless >1h duration round-trip + lossless startedAt (even when VaultItem.createdAt is 5 min later!) + multiline spoken `### 1.` safety
    let md = MeetingMarkdownCodec.serializeBody(doc)
    let delayedVaultCreatedAt = doc.startedAt.addingTimeInterval(315)
    let parsed = MeetingMarkdownCodec.parse(
        id: doc.id,
        title: doc.title,
        createdAt: delayedVaultCreatedAt,
        markdownBody: md
    )
    #expect(abs(parsed.durationSeconds - 3_942) <= 1.0)
    #expect(abs(parsed.startedAt.timeIntervalSince(doc.startedAt)) <= 1.0)
    #expect(parsed.sections.isEmpty)
    #expect(parsed.utterances.count == 4)

    // Hand-edited Markdown without <!--dur_sec:...--> or <!--start_ts:...--> still parses rounded "1 ч 6 мин" -> 3960s and "Дата: dd.MM.yyyy HH:mm"!
    let strippedCommentMD = md
        .replacingOccurrences(of: #"<!--dur_sec:\d+-->"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"<!--start_ts:\d+-->"#, with: "", options: .regularExpression)
    let parsedHumanDur = MeetingMarkdownCodec.parse(
        id: doc.id,
        title: doc.title,
        createdAt: delayedVaultCreatedAt,
        markdownBody: strippedCommentMD
    )
    #expect(parsedHumanDur.durationSeconds == 3_960)
    #expect(abs(parsedHumanDur.startedAt.timeIntervalSince(doc.startedAt)) < 60.0)
}

@Test func screenMathLocaleEdgeCasesAndSearchSnippetCommentScrubbing() throws {
    // 1) Comma-grouped integers without `.00` ($1,250 + $2,500) must equal 3750 (NOT 3.75!)
    let usInvoice = "Stripe: $1,250\nAWS: $2,500"
    let usSum = VisionScreenshotTools.extractAndSumNumbers(from: usInvoice)
    #expect(usSum?.count == 2)
    #expect(abs((usSum?.sum ?? 0) - 3_750.0) < 0.01)

    // 2) Typographic Unicode minus U+2212 (`−`) and en-dash U+2013 (`–`) must subtract, NOT add!
    let pnl = "Выручка: 100 000 ₽\nКомиссия: \u{2212}15 000 ₽\nВозврат: \u{2013}5 000 ₽"
    let pnlSum = VisionScreenshotTools.extractAndSumNumbers(from: pnl)
    #expect(pnlSum?.count == 3)
    #expect(abs((pnlSum?.sum ?? 0) - 80_000.0) < 0.01)

    // 3) European dot-grouped thousands (`1.250.000` and `1.250,50`) must NOT be deleted by semver scrubber or split!
    let euReport = "Контракт A (v1.4.2): 1.250.000\nДоплата: 1.250,50"
    let euSum = VisionScreenshotTools.extractAndSumNumbers(from: euReport)
    #expect(euSum?.count == 2)
    #expect(abs((euSum?.sum ?? 0) - 1_251_250.50) < 0.01)

    // 4) Leading-zero comma decimal (`0,125`) remains 0.125
    let fracSum = VisionScreenshotTools.extractAndSumNumbers(from: "Коэффициент: 0,125 и 0,375")
    #expect(abs((fracSum?.sum ?? 0) - 0.5) < 0.001)

    // 5) PII edge cases: Telegram Bot token, Postgres URI password, NBSP/en-dash phone & card, and non-Luhn 16-digit order ID rejection
    let tgBotToken = ["7123456789", "AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw"].joined(separator: ":")
    let dbURI = "postgresql" + "://acme:MyProdDbPass2026@db.internal:5432/core"
    let edgePII = """
    TG_BOT=\(tgBotToken)
    DB=\(dbURI)
    Тел: +7\u{00A0}(999)\u{00A0}123\u{2013}45\u{2013}67
    Карта с 1 ошибкой OCR в 4x4: 4276 3800 1234 5679
    Обычный 16-значный трек-номер заказа: 4000123456789015
    """
    let matches = VisionScreenshotTools.findPIIMatches(in: edgePII)
    #expect(matches.contains(where: { $0.matchedText.contains("AAHdqTcvCH1vGWJxfSeofSAs0K5PALDsaw") }))
    #expect(matches.contains(where: { $0.kind == "secret" && $0.matchedText.contains("MyProdDbPass2026") }))
    #expect(!AgentBridgeStore.redactAPIKeysInText(edgePII).contains("MyProdDbPass2026"))
    #expect(matches.contains(where: { $0.kind == "phone" }))
    #expect(matches.contains(where: { $0.kind == "card" && $0.matchedText.contains("4276 3800") }))
    #expect(!matches.contains(where: { $0.matchedText.contains("4000123456789015") }))

    // 6) Secret-only pixel redaction (`kindsFilter`) destroys API keys while preserving emails/UI text for bug debugging
    let bugWindowKey = ["sk", "proj", "BugWindowSecretKey9876543210"].joined(separator: "-")
    let bugWinImg = renderTextLinesImage(
        width: 1100,
        height: 260,
        draws: [
            (bugWindowKey, CGPoint(x: 44, y: 165)),
            ("customer@acme.example", CGPoint(x: 44, y: 65))
        ]
    )
    let secretOnly = try VisionScreenshotTools.redactPII(
        in: bugWinImg,
        kindsFilter: ["api_key", "jwt", "token", "secret"]
    )
    #expect(secretOnly.redactedCount == 1)
    let bugAfterOCR = VisionPipeline.runOCR(cgImage: secretOnly.cgImage)
    #expect(!bugAfterOCR.contains("BugWindowSecretKey"))
    #expect(bugAfterOCR.lowercased().contains("acme.example"))

    // 7) SearchIndex snippets for saved meetings must NEVER leak `<!--dur_sec:...-->` or `<!--spk:...-->` comments
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }
    let engine = try JarvisEngine(paths: paths)
    var mtg = MeetingDocument(title: "Созвон по воронке", durationSeconds: 1_240)
    mtg.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user",
        speakerName: "Александр",
        colorIndex: 0,
        isLocalUser: true,
        startOffsetSeconds: 10,
        endOffsetSeconds: 14,
        text: "Проверяем карточки потока без HTML комментариев."
    ))
    let savedMtg = try engine.store.saveCapture(
        kind: .meeting,
        title: mtg.title,
        body: MeetingMarkdownCodec.serializeBody(mtg),
        tags: ["meeting"]
    )
    try engine.index.upsert(savedMtg)

    let recentHits = try engine.recent(limit: 5, kind: .meeting)
    #expect(recentHits.count == 1)
    #expect(!recentHits[0].snippet.contains("<!--"))
    let searchHits = try engine.search("карточки потока")
    #expect(searchHits.first?.id == savedMtg.id)
    #expect(!(searchHits.first?.snippet.contains("<!--") ?? true))
}

@Test func agentBridgeSecurityURLSchemeGuardShortSuffixAndOCRSecretScrubbing() throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let bridge = AgentBridgeStore(paths: paths)

    // 1) Unsafe URL schemes must be rejected on notification creation
    let unsafeFileNote = try bridge.postNotification(
        agentName: "Agent",
        title: "Проверка",
        message: "Попытка открыть локальный файл",
        urlString: "file:///etc/passwd",
        broadcastDistributed: false
    )
    #expect(unsafeFileNote.urlString == nil)

    let unsafeSchemeNote = try bridge.postNotification(
        agentName: "Agent",
        title: "Проверка",
        message: "Кастомная схема",
        urlString: "x-apple.systempreferences:com.apple.preference.security",
        broadcastDistributed: false
    )
    #expect(unsafeSchemeNote.urlString == nil)

    let safeHTTPSNote = try bridge.postNotification(
        agentName: "Agent",
        title: "PR готов",
        message: "Открыть ревью",
        urlString: "https://github.com/org/repo/pull/12",
        broadcastDistributed: false
    )
    #expect(safeHTTPSNote.urlString == "https://github.com/org/repo/pull/12")

    // 2) Bug OCR text must scrub accidentally captured API keys, and `< 6` char suffix lookup must fail safely
    let ocrOpenAI = ["sk", "proj", "SuperSecretTokenValue123456789"].joined(separator: "-")
    let ocrGitHub = ["ghp", "abcdefghijklmnopqrstuvwxyz123456"].joined(separator: "_")
    let bug = try bridge.saveBugPacket(BugReportPacket(
        id: "01JRVSTESTBUG0000000ABCDEF",
        title: "Баг формы оплаты",
        transcript: "Падает при клике оплатить",
        appName: "Aside",
        bundleID: "com.aside.browser",
        windowTitle: "Checkout",
        activeURL: "https://app.example.com/pay",
        domain: "app.example.com",
        screenshotPath: nil,
        ocrText: "Error 500\nOPENAI_API_KEY=\(ocrOpenAI)\n\(ocrGitHub)",
        vaultItemID: "",
        markdownPath: ""
    ), broadcastDistributed: false)

    #expect(!bug.ocrText.contains("SuperSecretTokenValue"))
    #expect(!bug.ocrText.contains("ghp_" + "abcdef"))
    #expect(bug.ocrText.contains("[REDACTED_SECRET]"))

    // 1-char or 3-char suffix must return nil (prevents accidental collision!)
    #expect(bridge.getBug(id: "f") == nil)
    #expect(bridge.getBug(id: "def") == nil)
    // 6-char unique suffix succeeds
    #expect(bridge.getBug(id: "abcdef")?.id == bug.id)
}

// MARK: - Round 2 Adversarial Edge-Case Regression Suite

@Test func bugPacketBuilderNeverLeaksSecretsIntoVaultFTS5OrOnRedactorFailure() throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let engine = try JarvisEngine(paths: paths)
    let bridge = AgentBridgeStore(paths: paths)

    let liveOpenAIKey = ["sk", "proj", "LiveSecretKeyLeakTest99887766"].joined(separator: "-")
    let secretWinImg = renderTextLinesImage(
        width: 1180,
        height: 280,
        draws: [
            ("HTTP 502 Bad Gateway Checkout", CGPoint(x: 44, y: 195)),
            ("OPENAI_API_KEY=\(liveOpenAIKey)", CGPoint(x: 44, y: 115)),
            ("Пароль", CGPoint(x: 44, y: 42)),
            ("NeighborRowDbSecret2026", CGPoint(x: 380, y: 42))
        ]
    )

    // Confirm raw image genuinely contains all secrets before BugReportPacketBuilder runs
    let rawPreCheck = VisionPipeline.runOCR(cgImage: secretWinImg)
    #expect(rawPreCheck.contains("LiveSecretKeyLeakTest"))
    #expect(rawPreCheck.contains("NeighborRowDbSecret2026"))

    let dictatedGitHubToken = ["ghp", "DictatedVoiceToken998877665544"].joined(separator: "_")
    let pkt = try BugReportPacketBuilder.capture(
        transcript: "Падает оплата с токеном \(dictatedGitHubToken)",
        target: BugWindowMetadata(
            appName: "Aside",
            bundleID: "com.aside.browser",
            windowTitle: "Checkout Debug",
            activeURL: "http://localhost:3000/checkout",
            domain: "localhost"
        ),
        windowImage: secretWinImg,
        engine: engine,
        bridge: bridge,
        broadcastDistributed: false
    )

    // 1) Bridge packet must contain zero raw secrets in OCR or transcript
    #expect(!pkt.ocrText.contains("LiveSecretKeyLeakTest"))
    #expect(!pkt.ocrText.contains("NeighborRowDbSecret2026"))
    #expect(!pkt.transcript.contains("DictatedVoiceToken"))
    #expect(!pkt.title.contains("DictatedVoiceToken"))
    #expect(pkt.ocrText.contains("Bad Gateway"))

    // 2) Vault item on disk (accessible via `block_get`) and FTS5 index (`block_search`) must have ZERO secret leakage!
    let vaultItem = try #require(try engine.get(id: pkt.vaultItemID))
    #expect(!(vaultItem.ocrText ?? "").contains("LiveSecretKeyLeakTest"))
    #expect(!(vaultItem.ocrText ?? "").contains("NeighborRowDbSecret2026"))
    #expect(!vaultItem.body.contains("DictatedVoiceToken"))
    #expect(!vaultItem.title.contains("DictatedVoiceToken"))

    let rawMarkdownOnDisk = try String(contentsOfFile: vaultItem.filePath, encoding: .utf8)
    #expect(!rawMarkdownOnDisk.contains("LiveSecretKeyLeakTest"))
    #expect(!rawMarkdownOnDisk.contains("NeighborRowDbSecret2026"))
    #expect(!rawMarkdownOnDisk.contains("DictatedVoiceToken"))

    #expect((try engine.search("LiveSecretKeyLeakTest99887766")).isEmpty)
    #expect((try engine.search("NeighborRowDbSecret2026")).isEmpty)
    #expect((try engine.search("DictatedVoiceToken998877665544")).isEmpty)
    #expect((try engine.search("Bad Gateway")).first?.id == vaultItem.id)

    // 3) Saved PNG pixels must have destroyed both the sk-proj key AND the neighbor-cell password
    let savedPNGPath = try #require(pkt.screenshotPath)
    let savedCG = try #require(VisionScreenshotTools.loadCGImage(from: URL(fileURLWithPath: savedPNGPath)))
    let savedPNGOCR = VisionPipeline.runOCR(cgImage: savedCG)
    #expect(!savedPNGOCR.contains("LiveSecretKeyLeakTest"))
    #expect(!savedPNGOCR.contains("NeighborRowDbSecret2026"))

    // 4) Fail-closed invariant: if `redactPII` throws an encoding/rendering error, NEVER save raw PNG or raw OCR!
    let failedRedactionPkt = try BugReportPacketBuilder.capture(
        transcript: "Сбой рендера маскировки",
        target: BugWindowMetadata(appName: "Aside", bundleID: "com.aside.browser", windowTitle: "Debug"),
        windowImage: secretWinImg,
        engine: engine,
        bridge: bridge,
        broadcastDistributed: false,
        redactorOverride: { _ in throw VisionOCRError.encodeFailed }
    )
    #expect(failedRedactionPkt.screenshotPath == nil)
    #expect(failedRedactionPkt.ocrText.isEmpty)
    let failClosedVaultItem = try #require(try engine.get(id: failedRedactionPkt.vaultItemID))
    #expect(failClosedVaultItem.assetRelativePath == nil)
    #expect(failClosedVaultItem.ocrText == nil)
}

@Test func meetingTailPipelinePreservesPreStopQueuedSegmentsDrainsAndFormatsASRErrors() async {
    let tracker = MeetingTailPipelineTracker()
    let session = UUID()
    tracker.registerSession(session)

    // Simulate 2 segments sliced on audioQueue BEFORE stopMeeting() (when allowPostStopFlush was false)
    #expect(tracker.tryBeginSegment(for: session) == true)
    #expect(tracker.tryBeginSegment(for: session) == true)
    // Simulate 1 final flushRemaining segment queued during stopMeeting() after isRecording became false
    #expect(tracker.tryBeginSegment(for: session) == true)
    #expect(tracker.inFlightCount(for: session) == 3)
    #expect(tracker.totalInFlightCount == 3)

    // Unregistered random session is rejected
    #expect(tracker.tryBeginSegment(for: UUID()) == false)

    Task.detached {
        try? await Task.sleep(nanoseconds: 45_000_000)
        tracker.finishSegment(for: session)
        tracker.finishSegment(for: session)
        try? await Task.sleep(nanoseconds: 45_000_000)
        tracker.finishSegment(for: session)
    }

    let drained = await tracker.waitForDrain(timeoutSeconds: 1.5)
    #expect(drained == true)
    #expect(tracker.totalInFlightCount == 0)

    let warning = MeetingTailPipelineTracker.formatASRErrorWarning(
        startOffsetSeconds: 125.7,
        errorDescription: "Worker timeout — процесс ёжик завершился"
    )
    #expect(warning.contains("[2:05]"))
    #expect(!warning.contains("ё"))
    #expect(!warning.contains("\u{2014}"))
}

@Test func echoFilterPreservesRepliesRetrospectivelyCleansReverseOrderAndBypassesHeadphones() {
    var doc = MeetingDocument(title: "Проверка эхо-фильтра и наушников")

    // 1) Substring bug reproduction from Council: remote "Да" followed by local "Переносим задачу на завтра" ("задачу" contains "да"!)
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 10.0, endOffsetSeconds: 10.6, text: "Да"
    ))
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 10.8, endOffsetSeconds: 13.4, text: "Переносим задачу на завтра"
    ))
    #expect(doc.utterances.count == 2)
    #expect(doc.utterances[1].text == "Переносим задачу на завтра")

    // 2) Prefix word extension: remote "Хорошо" followed by local "Хорошо, делаем так" AND 1-word backchannel "Хорошо"
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 20.0, endOffsetSeconds: 20.6, text: "Хорошо"
    ))
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 20.8, endOffsetSeconds: 22.4, text: "Хорошо, делаем так"
    ))
    #expect(doc.utterances.count == 4)

    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 26.0, endOffsetSeconds: 26.5, text: "Хорошо"
    ))
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 26.7, endOffsetSeconds: 27.2, text: "Хорошо"
    ))
    #expect(doc.utterances.count == 6)

    // 3) Reverse arrival order: short `.mic` loudspeaker bleed finishes ASR BEFORE the full `.system` utterance!
    doc.addSection(title: "Финальные условия")
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 41.0, endOffsetSeconds: 42.9, text: "зафиксируем пилот на двадцать"
    ))
    #expect(doc.utterances.count == 7)
    // Now full `.system` utterance [40.0..45.2] arrives: phantom `.mic` echo must be retrospectively removed and section anchor preserved!
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 40.0, endOffsetSeconds: 45.2, text: "Давайте зафиксируем пилот на двадцать пять рабочих мест"
    ))
    #expect(doc.utterances.count == 7)
    #expect(doc.utterances.last?.speakerID == "remote_1")
    #expect(doc.sections.first?.beforeUtteranceID == doc.utterances.last?.id)

    // 4) Headphones route classification & `suppressAcousticEcho: false` simultaneous overlap preservation
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportBluetooth,
        dataSourceFourCC: nil,
        deviceUID: "AA-BB-CC:output",
        deviceName: "AirPods Pro"
    ) == true)
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportBuiltIn,
        dataSourceFourCC: AudioOutputRouteClassifier.dataSourceHeadphones,
        deviceUID: "BuiltInHeadphoneOutputDevice",
        deviceName: "Внешние наушники"
    ) == true)
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportUSB,
        dataSourceFourCC: nil,
        deviceUID: "USB-Headset-01",
        deviceName: "Jabra Evolve2 65"
    ) == true)
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportBuiltIn,
        dataSourceFourCC: AudioOutputRouteClassifier.dataSourceInternalSpeaker,
        deviceUID: "BuiltInSpeakerDevice",
        deviceName: "Динамики MacBook Pro"
    ) == false)
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportDisplayPort,
        dataSourceFourCC: nil,
        deviceUID: "AppleStudioDisplayAudio",
        deviceName: "Studio Display Speakers"
    ) == false)

    // With headphones connected (`suppressAcousticEcho: false`), simultaneous identical phrase is NOT dropped
    doc.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 41.2, endOffsetSeconds: 43.5, text: "зафиксируем пилот на двадцать пять"
    ), suppressAcousticEcho: false)
    #expect(doc.utterances.count == 8)
}

@Test func onlineVoiceprintClustererSeparatesMultipleMaleVoicesWithCloseF0() {
    func synthesizeMultiFormantMaleVoice(
        f0: Double,
        formantsHz: [(freq: Double, bw: Double, gain: Double)],
        durationSec: Double,
        amplitude: Float
    ) -> [Float] {
        let sr = 16_000.0
        let count = Int(sr * durationSec)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / sr
            // Proper phase-integrated 5.2 Hz natural vocal vibrato (+/- 1.2% pitch excursion)
            let vibratoPhaseTime = t + (0.012 / (2.0 * .pi * 5.2)) * sin(2.0 * .pi * 5.2 * t)
            var sample = 0.0
            for h in 1...38 {
                let freq = f0 * Double(h)
                if freq >= 7_100 { break }
                var env = 0.06 / Double(h)
                for fm in formantsHz {
                    let diff = (freq - fm.freq) / fm.bw
                    env += fm.gain * exp(-0.5 * diff * diff)
                }
                sample += env * sin(2.0 * .pi * freq * vibratoPhaseTime + Double(h) * 0.37)
            }
            out[i] = Float(sample * 0.18) * amplitude
        }
        return out
    }

    let clusterer = OnlineVoiceprintClusterer(maxRemoteSpeakers: 6)

    // Male Speaker 1 ("Виктор"): F0 = 108 Hz, deep chest/back-vowel vocal tract (F1=440, F2=1060, F3=2320)
    let male1A = synthesizeMultiFormantMaleVoice(
        f0: 108,
        formantsHz: [(440, 130, 1.0), (1060, 190, 0.85), (2320, 260, 0.45)],
        durationSec: 1.8,
        amplitude: 0.75
    )
    let c1A = clusterer.assignRemoteSpeaker(samples16k: male1A)
    #expect(c1A.speakerID == "remote_1")

    // Male Speaker 2 ("Сергей"): close male F0 = 116 Hz (only 8 Hz apart!), brighter vocal tract (F1=630, F2=1780, F3=2950)
    let male2A = synthesizeMultiFormantMaleVoice(
        f0: 116,
        formantsHz: [(630, 140, 0.95), (1780, 220, 1.0), (2950, 300, 0.72)],
        durationSec: 1.8,
        amplitude: 0.75
    )
    let c2A = clusterer.assignRemoteSpeaker(samples16k: male2A)
    #expect(c2A.speakerID == "remote_2")

    // Male Speaker 1 returns much quieter (0.22x amplitude, F0=110 Hz) -> must still match remote_1!
    let male1BQuiet = synthesizeMultiFormantMaleVoice(
        f0: 110,
        formantsHz: [(450, 135, 1.0), (1080, 195, 0.85), (2340, 260, 0.45)],
        durationSec: 1.7,
        amplitude: 0.22
    )
    let c1B = clusterer.assignRemoteSpeaker(samples16k: male1BQuiet)
    #expect(c1B.speakerID == "remote_1")

    // Male Speaker 2 returns (F0=114 Hz, 0.45x amplitude) -> must match remote_2!
    let male2B = synthesizeMultiFormantMaleVoice(
        f0: 114,
        formantsHz: [(620, 140, 0.95), (1760, 220, 1.0), (2930, 300, 0.72)],
        durationSec: 1.7,
        amplitude: 0.45
    )
    let c2B = clusterer.assignRemoteSpeaker(samples16k: male2B)
    #expect(c2B.speakerID == "remote_2")

    // Male Speaker 3 ("Дмитрий"): F0 = 121 Hz, distinct high-F2/F4 resonant timbre (F1=340, F2=2200, F3=3450, F4=4300) -> remote_3!
    let male3A = synthesizeMultiFormantMaleVoice(
        f0: 121,
        formantsHz: [(340, 110, 0.70), (2200, 230, 1.0), (3450, 290, 0.90), (4300, 340, 0.65)],
        durationSec: 1.8,
        amplitude: 0.65
    )
    let c3A = clusterer.assignRemoteSpeaker(samples16k: male3A)
    #expect(c3A.speakerID == "remote_3")
}

@Test func realtimeSpeechSegmenterPreRollOffsetCutsInsideSilenceValleyNeverMidWord() {
    let sr = 16_000.0
    let t0: CFAbsoluteTime = 1_000.0
    let segmenter = RealtimeSpeechSegmenter(role: .system, meetingStartedMonotonic: t0)

    // 1) Feed 0.60s of quiet room noise so the 260ms (`4,160` samples = 13 frames) pre-roll ring buffer is 100% full
    let noiseSamples = (0..<Int(0.60 * sr)).map { i -> Float in
        Float(0.0003 * sin(Double(i) * 0.13))
    }
    let warmSegs = segmenter.append(monoSamples: noiseSamples, sourceSampleRate: sr, nowMonotonic: t0 + 0.60)
    #expect(warmSegs.isEmpty)

    // 2) Build a 12.60s continuous monologue:
    //    - 0.00s .. 11.30s: loud continuous speech (RMS ~ 0.21, NO pauses!)
    //    - 11.30s .. 11.40s: single 100ms inter-word silence valley (amplitude ~ 0.0001)
    //    - 11.40s .. 12.60s: loud continuous speech resumes immediately (RMS ~ 0.21)
    // Note: with 260ms pre-roll prepended, `activeSamples` reaches 11.50s right at monologue offset 11.24s..11.54s!
    // With the old 260ms pre-roll bug, `bestFrame * 320` cut at 11.08s (right inside loud 0.21 RMS speech!).
    // With pre-roll alignment fixed, the cut MUST land inside the [11.30s..11.40s] silence valley!
    let monoCount = Int(12.60 * sr)
    var monologue = [Float](repeating: 0, count: monoCount)
    let valleyLo = Int(11.30 * sr)
    let valleyHi = Int(11.40 * sr)
    for i in 0..<monoCount {
        if i >= valleyLo && i < valleyHi {
            monologue[i] = 0.0001
        } else {
            let t = Double(i) / sr
            monologue[i] = Float(0.30 * sin(2.0 * .pi * 220.0 * t))
        }
    }

    var emitted: [RealtimeSpeechSegmenter.CompletedSegment] = []
    let chunkSize = 1_600 // 100ms chunks
    var cursor = 0
    while cursor < monoCount {
        let end = min(monoCount, cursor + chunkSize)
        let slice = Array(monologue[cursor..<end])
        let wallNow = t0 + 0.60 + Double(end) / sr
        emitted.append(contentsOf: segmenter.append(monoSamples: slice, sourceSampleRate: sr, nowMonotonic: wallNow))
        cursor = end
    }

    #expect(emitted.count == 1)
    let firstSeg = emitted[0]
    let tailWindow = Array(firstSeg.samples16k.suffix(320))
    let tailPeak = tailWindow.map { abs($0) }.max() ?? 1.0
    // Proof that the cut landed squarely inside the 0.0001 silence valley and NOT 260ms earlier inside 0.30 amplitude speech!
    #expect(tailPeak < 0.01)

    let flushed = segmenter.flushRemaining(nowMonotonic: t0 + 0.60 + 12.60)
    #expect(flushed != nil)
    if let flushed {
        #expect(abs(flushed.startOffsetSeconds - firstSeg.endOffsetSeconds) < 0.001)
    }
}

@Test func spatialColumnMathDoesNotMergeAdjacentColumnsAndNeighborCellRedactionWorks() throws {
    // 1) Regression for Council P2 bug: two adjacent columns `100` and `200` on the same row must sum to `300` (NEVER `100200`!),
    //    while single-cell space-grouped thousands `450 000` on row 2 must remain `450000` -> total `450300`!
    let tableImg = renderTextLinesImage(
        width: 980,
        height: 260,
        draws: [
            ("Январь", CGPoint(x: 48, y: 165)),
            ("100", CGPoint(x: 410, y: 165)),
            ("200", CGPoint(x: 700, y: 165)),
            ("Февраль", CGPoint(x: 48, y: 70)),
            ("450 000", CGPoint(x: 410, y: 70))
        ]
    )

    let sumResult = try #require(VisionScreenshotTools.extractAndSumNumbers(from: tableImg))
    #expect(sumResult.count == 3)
    #expect(abs(sumResult.sum - 450_300.0) < 0.01)
    #expect(sumResult.copyValue == "450300")

    // 2) Neighbor-cell credential redaction: label in left column (`Пароль` / `API Key`), raw value in right column without `=` or `:`
    let credTableImg = renderTextLinesImage(
        width: 1120,
        height: 300,
        draws: [
            ("Статус", CGPoint(x: 48, y: 215)),
            ("Активен", CGPoint(x: 430, y: 215)),
            ("Пароль", CGPoint(x: 48, y: 130)),
            ("ProdVaultPass7744!", CGPoint(x: 430, y: 130)),
            ("API Key", CGPoint(x: 48, y: 48)),
            ("cf_9876543210abcdef12345", CGPoint(x: 430, y: 48))
        ]
    )

    let red = try VisionScreenshotTools.redactPII(in: credTableImg)
    #expect(red.redactedCount >= 2)
    let afterOCR = VisionPipeline.runOCR(cgImage: red.cgImage)
    #expect(!afterOCR.contains("ProdVaultPass"))
    #expect(!afterOCR.contains("9876543210abcdef"))
    #expect(afterOCR.contains("Статус") || afterOCR.contains("Активен"))

    // 3) Clean image with zero PII returns `redactedCount == 0` so UI honestly reports "Совпадений не найдено (оригинал не изменен)"
    let cleanImg = renderTextLinesImage(
        width: 820,
        height: 160,
        draws: [("Квартальный план продаж 2026", CGPoint(x: 48, y: 68))]
    )
    let cleanRed = try VisionScreenshotTools.redactPII(in: cleanImg)
    #expect(cleanRed.redactedCount == 0)
}

@Test func windowSceneInterleavedZOrderAndLosslessClaudeCodexMCPConfigurator() throws {
    // 1) Interleaved multi-app window stack: Browser Win 1 (front, z=0) -> Editor Win 1 (middle, z=1) -> Browser Win 2 (back, z=2)
    let interleaved: [SavedWindowEntry] = [
        SavedWindowEntry(bundleID: "com.aside.browser", appName: "Aside", appPath: nil, windowTitleHint: "Docs Front", windowIndex: 0, displayIndex: 0, normX: 0, normY: 0, normW: 0.5, normH: 1, zOrder: 0),
        SavedWindowEntry(bundleID: "com.mitchellh.ghostty", appName: "Ghostty", appPath: nil, windowTitleHint: "Editor Mid", windowIndex: 0, displayIndex: 0, normX: 0.2, normY: 0.1, normW: 0.6, normH: 0.8, zOrder: 1),
        SavedWindowEntry(bundleID: "com.aside.browser", appName: "Aside", appPath: nil, windowTitleHint: "Ref Back", windowIndex: 1, displayIndex: 0, normX: 0.5, normY: 0, normW: 0.5, normH: 1, zOrder: 2)
    ]
    let restoreOrder = WindowSceneZOrder.sortBackToFront(interleaved)
    #expect(restoreOrder.count == 3)
    #expect(restoreOrder[0].windowTitleHint == "Ref Back")     // z=2 raised first (deepest)
    #expect(restoreOrder[1].windowTitleHint == "Editor Mid")   // z=1 raised second (middle)
    #expect(restoreOrder[2].windowTitleHint == "Docs Front")   // z=0 raised LAST (stays frontmost!)

    // 2) Lossless Claude Code (.claude.json) + Codex (.codex/config.toml) MCP configurator + 0600 permission preservation
    let paths = makeTempPaths()
    let sandboxDir = paths.vaultRoot.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: sandboxDir) }

    let claudeURL = sandboxDir.appendingPathComponent("home/.claude.json")
    let codexURL = sandboxDir.appendingPathComponent("home/.codex/config.toml")
    let symlinkURL = sandboxDir.appendingPathComponent("home/.local/bin/block-mcp")
    try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    let initialClaude = """
    {
      "machineID": "mac-m4-test",
      "oauthAccount": {
        "email": "dev@acme.example"
      },
      "mcpServers": {
        "aside": {
          "type": "stdio",
          "command": "/Users/dev/.local/bin/aside",
          "args": ["mcp"]
        }
      }
    }
    """
    try Data(initialClaude.utf8).write(to: claudeURL)
    try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: claudeURL.path)

    let initialCodex = """
    # Codex user configuration
    model = "gpt-5.4"

    [projects."/Users/dev"]
    trust_level = "trusted"

    [mcp_servers.aside]
    command = "/Users/dev/.local/bin/aside"
    args = ["mcp"]
    tool_timeout_sec = 150.0

    [plugins."browser@openai-bundled"]
    enabled = true
    """
    try Data(initialCodex.utf8).write(to: codexURL)
    try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: codexURL.path)

    let mcpBin = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/debug/jarvis-mcp")

    let status1 = try MCPClientConfigurator.configureAndVerifyAll(
        targetBinaryURL: mcpBin,
        symlinkURL: symlinkURL,
        claudeURL: claudeURL,
        codexURL: codexURL,
        vaultPaths: paths
    )
    // Run a second time to prove 100% idempotency (zero duplicate TOML sections!)
    let status2 = try MCPClientConfigurator.configureAndVerifyAll(
        targetBinaryURL: mcpBin,
        symlinkURL: symlinkURL,
        claudeURL: claudeURL,
        codexURL: codexURL,
        vaultPaths: paths
    )

    #expect(status1.claudeConfigured == true)
    #expect(status1.codexConfigured == true)
    #expect(status2.claudeConfigured == true)
    #expect(status2.codexConfigured == true)

    if FileManager.default.isExecutableFile(atPath: mcpBin.path) {
        #expect(status2.symlinkReady == true)
        #expect(status2.handshakeOK == true)
        #expect(status2.isFullyConnected == true)
        #expect(status2.toolCount == 10)
    }

    // Verify existing keys, comments, sections, and 0600 permissions were preserved untouched
    let claudePerms = (try FileManager.default.attributesOfItem(atPath: claudeURL.path)[.posixPermissions] as? NSNumber)?.intValue
    let codexPerms = (try FileManager.default.attributesOfItem(atPath: codexURL.path)[.posixPermissions] as? NSNumber)?.intValue
    #expect(claudePerms == 0o600)
    #expect(codexPerms == 0o600)

    let parsedClaude = try JSONSerialization.jsonObject(with: Data(contentsOf: claudeURL)) as? [String: Any]
    #expect((parsedClaude?["machineID"] as? String) == "mac-m4-test")
    let mcpObj = parsedClaude?["mcpServers"] as? [String: Any]
    #expect(mcpObj?["aside"] != nil)
    #expect(mcpObj?["block"] != nil)

    let updatedCodex = try String(contentsOf: codexURL, encoding: .utf8)
    #expect(updatedCodex.contains("# Codex user configuration"))
    #expect(updatedCodex.contains("[projects.\"/Users/dev\"]"))
    #expect(updatedCodex.contains("[mcp_servers.aside]"))
    #expect(updatedCodex.contains("[plugins.\"browser@openai-bundled\"]"))
    let blockHeaderOccurrences = updatedCodex.components(separatedBy: "[mcp_servers.block]").count - 1
    #expect(blockHeaderOccurrences == 1)
}

@Test func wideCroppedTableSumAndNeighborRedactionPlusURLAndJSONSecretScrubbing() throws {
    // 1) Wide 11.4:1 horizontal table crop (960x84) where Vision groups "100" and "200" into one observation:
    //    must split columns cleanly via aspect-ratio-normalized character gaps (`sum == 300`, NEVER `100200`!)
    let wideSumCrop = renderTextLinesImage(
        width: 960,
        height: 84,
        fontSize: 24,
        draws: [
            ("План", CGPoint(x: 24, y: 26)),
            ("100", CGPoint(x: 160, y: 26)),
            ("200", CGPoint(x: 230, y: 26))
        ]
    )
    let cropMath = try #require(VisionScreenshotTools.extractAndSumNumbers(from: wideSumCrop))
    #expect(cropMath.count == 2)
    #expect(abs(cropMath.sum - 300.0) < 0.01)

    // 2) Wide 11.4:1 horizontal credential crop (960x84) with narrow 40px gap between "Пароль" and "Winter2026!Corp"
    let wideCredCrop = renderTextLinesImage(
        width: 960,
        height: 84,
        fontSize: 24,
        draws: [
            ("Пароль", CGPoint(x: 24, y: 26)),
            ("Winter2026!Corp", CGPoint(x: 152, y: 26))
        ]
    )
    let credRed = try VisionScreenshotTools.redactPII(in: wideCredCrop)
    #expect(credRed.redactedCount >= 1)
    let credAfterOCR = VisionPipeline.runOCR(cgImage: credRed.cgImage)
    #expect(!credAfterOCR.contains("Winter2026"))

    // 3) URL query parameters (`?api_key=...&token=...`) and JSON secrets (`{"api_key": "...", "password": "..."}`)
    //    must be scrubbed idempotently across Vault, FTS5, and BugReportPacket!
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }
    let engine = try JarvisEngine(paths: paths)
    let bridge = AgentBridgeStore(paths: paths)

    let jsonImg = renderTextLinesImage(
        width: 1180,
        height: 160,
        fontSize: 24,
        draws: [(#"{"api_key": "jsonLiveSecret998877", "password": "DbJsonPassword2026!"}"#, CGPoint(x: 28, y: 64))]
    )
    let pkt = try BugReportPacketBuilder.capture(
        transcript: #"В ответе {"token": "voiceJsonToken554433"} ошибка"#,
        target: BugWindowMetadata(
            appName: "Aside",
            bundleID: "com.aside.browser",
            windowTitle: "Callback Debug",
            activeURL: "https://admin.acme.example/callback?api_key=urlQueryKey99887766&token=urlQueryTok112233&user=42",
            domain: "admin.acme.example"
        ),
        windowImage: jsonImg,
        engine: engine,
        bridge: bridge,
        broadcastDistributed: false
    )

    #expect(!(pkt.activeURL ?? "").contains("urlQueryKey99887766"))
    #expect(!(pkt.activeURL ?? "").contains("urlQueryTok112233"))
    #expect((pkt.activeURL ?? "").contains("user=42"))
    #expect(!pkt.transcript.contains("voiceJsonToken554433"))
    #expect(!pkt.ocrText.contains("jsonLiveSecret998877"))
    #expect(!pkt.ocrText.contains("DbJsonPassword2026"))

    let vaultItem = try #require(try engine.get(id: pkt.vaultItemID))
    #expect(!vaultItem.body.contains("urlQueryKey99887766"))
    #expect(!vaultItem.body.contains("urlQueryTok112233"))
    #expect(!vaultItem.body.contains("[[REDACTED_SECRET]]"))
    #expect((try engine.search("urlQueryKey99887766")).isEmpty)
    #expect((try engine.search("jsonLiveSecret998877")).isEmpty)
    #expect((try engine.search("DbJsonPassword2026")).isEmpty)
}

@Test func echoFilterPreservesSequentialRepliesAndSubchunkMergedLocalSpeech() {
    // 1) Sequential human reply 0.35s AFTER remote speaker finishes must NEVER be dropped as echo
    var doc1 = MeetingDocument(title: "Sequential Reply")
    doc1.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 10.0, endOffsetSeconds: 14.0,
        text: "Тогда созвонимся завтра в десять, хорошо, договорились?"
    ))
    doc1.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 14.35, endOffsetSeconds: 15.60,
        text: "Хорошо, договорились!"
    ))
    #expect(doc1.utterances.count == 2)
    #expect(doc1.utterances[1].text == "Хорошо, договорились!")

    // 2) Retrospective `.mic` bleed merged into a short genuine user turn ("Согласен"):
    //    must strip ONLY the bleed subchunk and preserve "Согласен"!
    var doc2 = MeetingDocument(title: "Merged Bleed 1")
    doc2.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 38.0, endOffsetSeconds: 39.2,
        text: "Согласен"
    ))
    doc2.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 41.0, endOffsetSeconds: 42.9,
        text: "зафиксируем пилот на двадцать пять"
    ))
    doc2.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 40.0, endOffsetSeconds: 45.2,
        text: "Давайте зафиксируем пилот на двадцать пять рабочих мест"
    ))
    #expect(doc2.utterances.count == 2)
    #expect(doc2.utterances[0].text == "Согласен")
    #expect(doc2.utterances[1].speakerID == "remote_1")

    // 3) Retrospective `.mic` bleed merged into a 3-word user turn ("Да, вижу экран"):
    //    must strip the trailing phantom bleed "зафиксируем пилот" cleanly!
    var doc3 = MeetingDocument(title: "Merged Bleed 2")
    doc3.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 38.0, endOffsetSeconds: 39.5,
        text: "Да, вижу экран"
    ))
    doc3.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 41.0, endOffsetSeconds: 42.4,
        text: "зафиксируем пилот"
    ))
    doc3.appendOrMergeUtterance(MeetingUtterance(
        speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 40.0, endOffsetSeconds: 45.2,
        text: "Давайте зафиксируем пилот на двадцать пять рабочих мест"
    ))
    #expect(doc3.utterances.count == 2)
    #expect(doc3.utterances[0].text == "Да, вижу экран")

    // 4) Conference table speakerphones ("Jabra Speak 710", "Poly Sync 20") must NOT disable bleed/echo protection
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportUSB,
        dataSourceFourCC: nil,
        deviceUID: "Jabra-Speak-710",
        deviceName: "Jabra Speak 710"
    ) == false)
    #expect(AudioOutputRouteClassifier.isHeadphonesOutput(
        transportType: AudioOutputRouteClassifier.transportUSB,
        dataSourceFourCC: nil,
        deviceUID: "Poly-Sync-20",
        deviceName: "Poly Sync 20"
    ) == false)
}

@Test func voiceprintMultiVowelSentenceStabilityAndFastTurnPauseSplitting() {
    func synthMultiVowelTurn(
        f0: Double,
        tractScale: Double,
        spectralTilt: Double,
        vowels: [[(Double, Double, Double)]]
    ) -> [Float] {
        let sr = 16_000.0
        let perVowel = Int(0.45 * sr)
        var out: [Float] = []
        out.reserveCapacity(perVowel * vowels.count)
        for v in vowels {
            for i in 0..<perVowel {
                let t = Double(i) / sr
                let vibT = t + (0.010 / (2.0 * .pi * 5.0)) * sin(2.0 * .pi * 5.0 * t)
                var s = 0.0
                for h in 1...36 {
                    let freq = f0 * Double(h)
                    if freq >= 7_000 { break }
                    var env = 0.05 * pow(Double(h), spectralTilt)
                    for (f, bw, g) in v {
                        let d = (freq - f * tractScale) / (bw * tractScale)
                        env += g * exp(-0.5 * d * d)
                    }
                    s += env * sin(2.0 * .pi * freq * vibT + Double(h) * 0.31)
                }
                out.append(Float(s * 0.20))
            }
        }
        return out
    }

    // Two distinct mixed-vowel sentences with realistic human vocal-tract resonance bandwidths (B1..B4 ~ 70..125 Hz)
    let sentenceOne: [[(Double, Double, Double)]] = [
        [(310, 70, 0.9), (2120, 105, 1.0), (2780, 115, 0.78), (3420, 125, 0.58)], // /i/
        [(690, 85, 1.0), (1210, 100, 0.92), (2560, 115, 0.68), (3380, 125, 0.55)], // /a/
        [(490, 75, 1.0), (1840, 105, 0.95), (2680, 115, 0.72), (3400, 125, 0.56)], // /e/
        [(450, 75, 1.0), (930, 95, 0.90), (2510, 115, 0.64), (3370, 125, 0.52)]    // /o/
    ]
    let sentenceTwo: [[(Double, Double, Double)]] = [
        [(340, 70, 0.95), (810, 95, 0.86), (2470, 115, 0.62), (3360, 125, 0.52)],  // /u/
        [(520, 75, 1.0), (1760, 105, 0.94), (2650, 115, 0.70), (3390, 125, 0.55)], // /e/
        [(670, 85, 1.0), (1180, 100, 0.92), (2550, 115, 0.66), (3380, 125, 0.54)], // /a/
        [(325, 70, 0.9), (2040, 105, 0.98), (2750, 115, 0.76), (3410, 125, 0.58)]  // /i/
    ]

    let clusterer = OnlineVoiceprintClusterer(maxRemoteSpeakers: 6)
    let manATurn1 = synthMultiVowelTurn(f0: 106, tractScale: 0.93, spectralTilt: -1.10, vowels: sentenceOne)
    let manATurn2 = synthMultiVowelTurn(f0: 108, tractScale: 0.93, spectralTilt: -1.10, vowels: sentenceTwo)
    let manBTurn1 = synthMultiVowelTurn(f0: 121, tractScale: 1.13, spectralTilt: -0.55, vowels: sentenceOne)

    let a1 = clusterer.assignRemoteSpeaker(samples16k: manATurn1)
    let b1 = clusterer.assignRemoteSpeaker(samples16k: manBTurn1)
    let a2 = clusterer.assignRemoteSpeaker(samples16k: manATurn2)
    #expect(a1.speakerID == "remote_1")
    #expect(b1.speakerID == "remote_2")
    #expect(a2.speakerID == "remote_1")

    // Fast 220ms inter-speaker turn switch on `.system` (< 520ms full silence flush!) must split into 2 segments
    let sr = 16_000.0
    let t0: CFAbsoluteTime = 500.0
    let seg = RealtimeSpeechSegmenter(role: .system, meetingStartedMonotonic: t0)
    let pause220ms = [Float](repeating: 0.0001, count: Int(0.22 * sr))
    let trail600ms = [Float](repeating: 0.0001, count: Int(0.60 * sr))
    let combined = pause220ms + manATurn1 + pause220ms + manBTurn1 + trail600ms

    var out: [RealtimeSpeechSegmenter.CompletedSegment] = []
    var idx = 0
    let step = 1_600
    while idx < combined.count {
        let end = min(combined.count, idx + step)
        out.append(contentsOf: seg.append(
            monoSamples: Array(combined[idx..<end]),
            sourceSampleRate: sr,
            nowMonotonic: t0 + Double(end) / sr
        ))
        idx = end
    }
    #expect(out.count == 2)
}

// MARK: - Round 3 Adversarial Edge-Case Regression Suite

@Suite(.serialized)
struct Round3AdversarialEdgeCaseTests {

/// Runs synchronous CoreGraphics / Apple Vision work on GCD's elastic pool so Swift Testing's
/// fixed-width cooperative thread pool is never starved during parallel test execution.
private func runOnElasticPool<T: Sendable>(_ work: @Sendable @escaping () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                cont.resume(returning: try work())
            } catch {
                cont.resume(throwing: error)
            }
        }
    }
}

@Test func stripeUnderscoreLinearSlackSecretRedactionAcrossPNGOCRVaultAndFTS5() async throws {
    try await runOnElasticPool {
        let paths = makeTempPaths()
        defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

        let engine = try JarvisEngine(paths: paths)
        let bridge = AgentBridgeStore(paths: paths)

        // Render standalone Stripe `sk_live_...` / `sk_test_...` (with underscores, NO `API_KEY=` label!),
        // `rk-live-...`, Linear `lin_api_...`, and Slack `xapp-...` onto a real window screenshot
        let stripeLiveKey = ["sk", "live", "51PqR9aBcDeFgHiJkLmNoPqRsTuVw12"].joined(separator: "_")
        let stripeTestKey = ["sk", "test", "51UnderscoreTestSecret9876543210"].joined(separator: "_")
        let linearKey = ["lin", "api", "LinearWorkspaceSecretToken99887766"].joined(separator: "_")
        let restrictedKey = ["rk", "live", "RestrictedHyphenKey1234567890abcd"].joined(separator: "-")
        let stripeWinImg = renderTextLinesImage(
            width: 1320,
            height: 360,
            fontSize: 25,
            draws: [
                ("Payment Webhook 500 Internal Error", CGPoint(x: 40, y: 295)),
                (stripeLiveKey, CGPoint(x: 40, y: 230)),
                (stripeTestKey, CGPoint(x: 40, y: 170)),
                (linearKey, CGPoint(x: 40, y: 110)),
                (restrictedKey, CGPoint(x: 40, y: 50))
            ]
        )

        // Also verify Slack app-level / rotation refresh tokens & internal-underscore Stripe/Linear keys in PII matcher
        let slackAppToken = ["xapp", "1", "A0123456789", "9876543210", "SlackAppSecretToken99"].joined(separator: "-")
        let slackRefreshToken = ["xoxe", "1", "SlackRefreshRotationToken987654321"].joined(separator: "-")
        let slackMatches = VisionScreenshotTools.findPIIMatches(in: "SLACK_APP=\(slackAppToken) \(slackRefreshToken)")
        #expect(slackMatches.filter { $0.kind == "api_key" || $0.kind == "secret" }.count >= 2)
        let underscoreStripeKey = ["sk", "test", "mock", "51UnderscoreBodyKey987654"].joined(separator: "_")
        let underscoreLinearKey = ["lin", "api", "work", "LinearUnderscoreToken99887766"].joined(separator: "_")
        let internalUnderscoreKeyText = "\(underscoreStripeKey) \(underscoreLinearKey)"
        let scrubbedInternalUnderscore = AgentBridgeStore.redactAPIKeysInText(internalUnderscoreKeyText)
        #expect(!scrubbedInternalUnderscore.contains("51UnderscoreBodyKey987654"))
        #expect(!scrubbedInternalUnderscore.contains("LinearUnderscoreToken99887766"))

        let preOCR = VisionPipeline.runOCR(cgImage: stripeWinImg)
        #expect(preOCR.contains("51PqR9aBcDeFg"))
        #expect(preOCR.contains("51UnderscoreTestSecret"))
        #expect(preOCR.contains("LinearWorkspaceSecretToken"))
        #expect(preOCR.contains("RestrictedHyphenKey"))

        let dictatedStripeKey = ["sk", "live", "51VoiceDictatedStripeKey99887766"].joined(separator: "_")
        let pkt = try BugReportPacketBuilder.capture(
            transcript: "Сбой оплаты со Stripe ключом \(dictatedStripeKey)",
            target: BugWindowMetadata(
                appName: "Aside",
                bundleID: "com.aside.browser",
                windowTitle: "Stripe Billing Debug",
                activeURL: "http://localhost:3000/api/webhooks/stripe",
                domain: "localhost"
            ),
            windowImage: stripeWinImg,
            engine: engine,
            bridge: bridge,
            broadcastDistributed: false
        )

        // 1) Bridge JSON packet (`block_bug_get`) must have zero leaked tokens
        for leakedFragment in [
            "51PqR9aBcDeFg",
            "51UnderscoreTestSecret",
            "LinearWorkspaceSecretToken",
            "RestrictedHyphenKey",
            "51VoiceDictatedStripeKey"
        ] {
            #expect(!pkt.ocrText.contains(leakedFragment))
            #expect(!pkt.transcript.contains(leakedFragment))
            #expect(!pkt.title.contains(leakedFragment))
        }
        #expect(pkt.ocrText.contains("Payment Webhook"))

        // 2) Saved PNG pixels on disk must have irreversibly destroyed every key
        let pngPath = try #require(pkt.screenshotPath)
        let savedCG = try #require(VisionScreenshotTools.loadCGImage(from: URL(fileURLWithPath: pngPath)))
        let postPNGOCR = VisionPipeline.runOCR(cgImage: savedCG)
        #expect(!postPNGOCR.contains("51PqR9aBcDeFg"))
        #expect(!postPNGOCR.contains("51UnderscoreTestSecret"))
        #expect(!postPNGOCR.contains("LinearWorkspaceSecretToken"))
        #expect(!postPNGOCR.contains("RestrictedHyphenKey"))
        #expect(postPNGOCR.contains("Payment Webhook"))

        // 3) Vault Markdown file on disk + SQLite FTS5 index must contain zero secret tokens
        let vaultItem = try #require(try engine.get(id: pkt.vaultItemID))
        let diskMarkdown = try String(contentsOfFile: vaultItem.filePath, encoding: .utf8)
        for leakedFragment in [
            "51PqR9aBcDeFg",
            "51UnderscoreTestSecret",
            "LinearWorkspaceSecretToken",
            "RestrictedHyphenKey",
            "51VoiceDictatedStripeKey"
        ] {
            #expect(!diskMarkdown.contains(leakedFragment))
            #expect((try engine.search(leakedFragment)).isEmpty)
        }
        #expect((try engine.search("Payment Webhook")).first?.id == vaultItem.id)
    }
}

@Test func fiveCellNumericRowSumNeverScrubbedAsCardAndTSVFormulaPrefixEscaping() async throws {
    try await runOnElasticPool {
        // 1) Exact reproduction from Council: 5 adjacent cells `100 \t 200 \t 300 \t 400 \t 500` (15 digits across tabs)
        //    must sum to 1500 (count == 5), NEVER be wiped out to `nil` by the bank-card scrubber!
        let tabFive = try #require(VisionScreenshotTools.extractAndSumNumbers(from: "100\t200\t300\t400\t500"))
        #expect(tabFive.count == 5)
        #expect(abs(tabFive.sum - 1_500.0) < 0.01)

        let newlineFive = try #require(VisionScreenshotTools.extractAndSumNumbers(from: "100\n200\n300\n400\n500"))
        #expect(newlineFive.count == 5)
        #expect(abs(newlineFive.sum - 1_500.0) < 0.01)

        let multiSpaceFive = try #require(VisionScreenshotTools.extractAndSumNumbers(from: "100   200   300   400   500"))
        #expect(multiSpaceFive.count == 5)
        #expect(abs(multiSpaceFive.sum - 1_500.0) < 0.01)

        let pipeFive = try #require(VisionScreenshotTools.extractAndSumNumbers(from: "100 | 200 | 300 | 400 | 500"))
        #expect(pipeFive.count == 5)
        #expect(abs(pipeFive.sum - 1_500.0) < 0.01)

        // Seven 2-digit numbers separated by single spaces (14 digits total) must also sum to 280, never scrubbed as card
        let sevenTwoDigit = try #require(VisionScreenshotTools.extractAndSumNumbers(from: "Числа: 10 20 30 40 50 60 70"))
        #expect(sevenTwoDigit.count == 7)
        #expect(abs(sevenTwoDigit.sum - 280.0) < 0.01)

        // Trailing en-dash in left cell must NOT turn positive number in right cell negative across `\t`
        let dashAcrossTab = try #require(VisionScreenshotTools.extractAndSumNumbers(from: "Итого \u{2013}\t500"))
        #expect(dashAcrossTab.count == 1)
        #expect(abs(dashAcrossTab.sum - 500.0) < 0.01)

        // Genuine Visa 4-4-4-4 and Amex 4-6-5 inside a cell are still scrubbed cleanly
        let withRealCards = try #require(VisionScreenshotTools.extractAndSumNumbers(
            from: "Оплата 4242 4242 4242 4242 и Amex 3782 822463 00005\t1 500"
        ))
        #expect(withRealCards.count == 1)
        #expect(abs(withRealCards.sum - 1_500.0) < 0.01)
        #expect(VisionScreenshotTools.findPIIMatches(in: "100\t200\t300\t400\t500").isEmpty)

        // End-to-end rendered 5-column image -> Apple Vision -> `extractAndSumNumbers(from: cgImage)` == 1500
        let fiveColImg = renderTextLinesImage(
            width: 1100,
            height: 120,
            fontSize: 26,
            draws: [
                ("100", CGPoint(x: 40, y: 44)),
                ("200", CGPoint(x: 250, y: 44)),
                ("300", CGPoint(x: 460, y: 44)),
                ("400", CGPoint(x: 670, y: 44)),
                ("500", CGPoint(x: 880, y: 44))
            ]
        )
        let imgFiveSum = try #require(VisionScreenshotTools.extractAndSumNumbers(from: fiveColImg))
        #expect(imgFiveSum.count == 5)
        #expect(abs(imgFiveSum.sum - 1_500.0) < 0.01)

        // 2) TSV formula & `#NAME?` escaping in `reconstructTable`:
        //    `=== Итого`, `=CMD(...)`, `@alex.krnv`, `- пункт`, `+7 (999) 123-45-67` must be prefixed with `'`,
        //    while `-120,50`, `+15%`, `-$40` stay unescaped numeric literals!
        let formulaCells: [SpatialTextCell] = [
            SpatialTextCell(text: "=== Итого", minX: 0.05, maxX: 0.25, centerY: 0.20, height: 0.04),
            SpatialTextCell(text: "-120,50", minX: 0.38, maxX: 0.52, centerY: 0.20, height: 0.04),
            SpatialTextCell(text: "+15%", minX: 0.68, maxX: 0.80, centerY: 0.20, height: 0.04),

            SpatialTextCell(text: "=CMD('calc')", minX: 0.05, maxX: 0.26, centerY: 0.45, height: 0.04),
            SpatialTextCell(text: "@alex.krnv", minX: 0.38, maxX: 0.54, centerY: 0.45, height: 0.04),
            SpatialTextCell(text: "-$40", minX: 0.68, maxX: 0.80, centerY: 0.45, height: 0.04),

            SpatialTextCell(text: "- пункт", minX: 0.05, maxX: 0.22, centerY: 0.70, height: 0.04),
            SpatialTextCell(text: "+7 (999) 123-45-67", minX: 0.38, maxX: 0.60, centerY: 0.70, height: 0.04),
            SpatialTextCell(text: "+CMD|'/C calc'!A0", minX: 0.68, maxX: 0.92, centerY: 0.70, height: 0.04)
        ]

        let table = VisionScreenshotTools.reconstructTable(from: formulaCells)
        let tsvRows = table.tsv.components(separatedBy: "\n").map { $0.components(separatedBy: "\t") }
        #expect(tsvRows.count == 3)
        #expect(tsvRows[0] == ["'=== Итого", "-120,50", "+15%"])
        #expect(tsvRows[1] == ["'=CMD('calc')", "'@alex.krnv", "-$40"])
        #expect(tsvRows[2] == ["'- пункт", "'+7 (999) 123-45-67", "'+CMD|'/C calc'!A0"])
        // Semantic `grid` keeps raw unescaped cell text
        #expect(table.grid[0][0] == "=== Итого")
        // Space-grouped 10+ digit international phone numbers (`+49 301 234 567`) must also be escaped as text, never scientific notation
        #expect(VisionScreenshotTools.escapeTSVCellForSpreadsheet("+49 301 234 567") == "'+49 301 234 567")
    }
}

@Test func codexTOMLUpdaterPreservesArrayOfTablesInlineCommentsAndMultilineArrays() throws {
    let paths = makeTempPaths()
    let sandboxDir = paths.vaultRoot.deletingLastPathComponent()
    defer { try? FileManager.default.removeItem(at: sandboxDir) }

    let codexURL = sandboxDir.appendingPathComponent("codex/config.toml")
    try FileManager.default.createDirectory(at: codexURL.deletingLastPathComponent(), withIntermediateDirectories: true)

    // Case 1: Existing `[mcp_servers.block]` with multi-line `args` immediately followed by `[[projects]]` and `[[profiles]] # comment`
    let existingWithArrayOfTables = """
    model = "gpt-5.4"

    [mcp_servers.block] # legacy path
    command = "/tmp/old-block-mcp"
    args = [
      "--old-flag"
    ]
    [[projects]]
    path = "/Users/dev/acme-web"
    trust_level = "trusted"

    [[profiles]] # work profile
    name = "enterprise"
    reasoning_effort = "high"
    """
    try Data(existingWithArrayOfTables.utf8).write(to: codexURL)

    let newCmd = "/Users/dev/.local/bin/block-mcp"
    try MCPClientConfigurator.configureCodexTOML(at: codexURL, commandPath: newCmd)
    // Run twice for idempotency
    try MCPClientConfigurator.configureCodexTOML(at: codexURL, commandPath: newCmd)

    #expect(MCPClientConfigurator.isCodexConfigured(at: codexURL, expectedCommandPath: newCmd) == true)
    let updated = try String(contentsOf: codexURL, encoding: .utf8)
    #expect(updated.contains("[[projects]]"))
    #expect(updated.contains("path = \"/Users/dev/acme-web\""))
    #expect(updated.contains("trust_level = \"trusted\""))
    #expect(updated.contains("[[profiles]] # work profile"))
    #expect(updated.contains("name = \"enterprise\""))
    #expect(!updated.contains("--old-flag"))
    #expect(updated.components(separatedBy: "[mcp_servers.block]").count - 1 == 1)

    // Case 2: No `[mcp_servers.block]` yet, and `[mcp_servers.aside]` is followed by `[[projects]]`
    let codexURL2 = sandboxDir.appendingPathComponent("codex2/config.toml")
    let freshBeforeArrayTable = """
    [mcp_servers.aside]
    command = "/Users/dev/.local/bin/aside"
    args = ["mcp"]

    [[projects]]
    path = "/Users/dev/acme-proxy"
    """
    try FileManager.default.createDirectory(at: codexURL2.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(freshBeforeArrayTable.utf8).write(to: codexURL2)
    try MCPClientConfigurator.configureCodexTOML(at: codexURL2, commandPath: newCmd)

    let inserted = try String(contentsOf: codexURL2, encoding: .utf8)
    #expect(MCPClientConfigurator.isCodexConfigured(at: codexURL2, expectedCommandPath: newCmd) == true)
    #expect(inserted.contains("[[projects]]"))
    #expect(inserted.contains("path = \"/Users/dev/acme-proxy\""))
    let blockRange = try #require(inserted.range(of: "[mcp_servers.block]"))
    let arrayTableRange = try #require(inserted.range(of: "[[projects]]"))
    #expect(blockRange.lowerBound < arrayTableRange.lowerBound)

    // Case 3: Adversarial TOML with multiline `"""..."""` containing unclosed `[` and fake `[[not_a_section]]`,
    // quoted `[mcp_servers."block"]`, and a real `[projects."/Users/dev/v1..v2#hooks[0]"]` header containing `..` and `#hooks[0]`!
    let codexURL3 = sandboxDir.appendingPathComponent("codex3/config.toml")
    let adversarialTOML = """
    developer_instructions = \"\"\"
    Follow array rules [1, 2,
    [[not_a_real_header]]
    [mcp_servers.fake]
    \"\"\"

    [mcp_servers."block"]
    command = '/tmp/legacy-single-quoted'
    note = \"\"\"
    [[inside_old_block_multiline]]
    unclosed bracket [
    \"\"\"
    args = [
      '--old'
    ]
    [projects."/Users/dev/v1..v2#hooks[0]"]
    trust_level = "trusted"

    [[profiles]]
    name = "prod"
    """
    try FileManager.default.createDirectory(at: codexURL3.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(adversarialTOML.utf8).write(to: codexURL3)
    try MCPClientConfigurator.configureCodexTOML(at: codexURL3, commandPath: newCmd)

    let advOut = try String(contentsOf: codexURL3, encoding: .utf8)
    #expect(MCPClientConfigurator.isCodexConfigured(at: codexURL3, expectedCommandPath: newCmd) == true)
    #expect(advOut.contains("[[not_a_real_header]]"))
    #expect(!advOut.contains("[[inside_old_block_multiline]]"))
    #expect(!advOut.contains("[mcp_servers.\"block\"]"))
    #expect(advOut.components(separatedBy: "[mcp_servers.block]").count - 1 == 1)
    #expect(advOut.contains("[projects.\"/Users/dev/v1..v2#hooks[0]\"]"))
    #expect(advOut.contains("trust_level = \"trusted\""))
    #expect(advOut.contains("[[profiles]]"))
    #expect(advOut.contains("name = \"prod\""))

    // Also verify `isCodexConfigured` recognizes valid multi-line `args` and single-quoted TOML strings
    let codexURL4 = sandboxDir.appendingPathComponent("codex4/config.toml")
    let multilineArgsTOML = """
    [mcp_servers."block"]
    command = '\(newCmd)'
    args = [
      '--allow-write',
    ]
    """
    try FileManager.default.createDirectory(at: codexURL4.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(multilineArgsTOML.utf8).write(to: codexURL4)
    #expect(MCPClientConfigurator.isCodexConfigured(at: codexURL4, expectedCommandPath: newCmd) == true)
}

@Test func meetingCheckpointMaxWaitPerUtteranceSpeakerReassignmentAndSoftBleedGate() {
    // 1) `MeetingCheckpointDebounceState`: continuous rapid speech every 1.5s MUST flush at 8.0s (`maxWaitSeconds`)
    var debounce = MeetingCheckpointDebounceState(maxWaitSeconds: 8.0)
    let twoSecNs: UInt64 = 2_000_000_000

    #expect(debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 100.0) == .sleepNanoseconds(twoSecNs))
    #expect(debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 101.5) == .sleepNanoseconds(twoSecNs))
    #expect(debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 103.0) == .sleepNanoseconds(twoSecNs))
    #expect(debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 104.5) == .sleepNanoseconds(twoSecNs))
    #expect(debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 106.0) == .sleepNanoseconds(twoSecNs))

    // At +7.25s since first dirty mutation, sleep MUST clamp to the remaining 0.75s window instead of extending another 2.0s!
    let nearLimit = debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 107.25)
    if case .sleepNanoseconds(let clampedNs) = nearLimit {
        #expect(clampedNs <= 760_000_000 && clampedNs >= 740_000_000)
    } else {
        Issue.record("Expected bounded sleep <= 0.75s near maxWait deadline")
    }

    // At >= +8.0s, must flush synchronously right away and reset `firstDirtyMonotonic`
    #expect(debounce.registerMutation(requestedDelayNanoseconds: twoSecNs, nowMonotonic: 108.05) == .flushImmediately)
    #expect(debounce.firstDirtyMonotonic == nil)

    // 2) Soft `MeetingBleedGateCalculator`: loud remote speaker (`sys = 0.30`) on built-in speakers caps at `0.018`
    //    (NEVER `0.30 * 0.48 = 0.144`), so a quiet user interruption (`rms ~ 0.030`) passes `.mic` VAD cleanly!
    let loudRemoteGate = MeetingBleedGateCalculator.micBleedGate(smoothedSystemRMS: 0.30, isHeadphones: false)
    #expect(loudRemoteGate <= 0.018 + 1e-9)
    #expect(MeetingBleedGateCalculator.micBleedGate(smoothedSystemRMS: 0.30, isHeadphones: true) == 0.0)
    #expect(MeetingBleedGateCalculator.micBleedGate(smoothedSystemRMS: 0.008, isHeadphones: false) == 0.0)

    let sr = 16_000.0
    let t0: CFAbsoluteTime = 200.0
    let micSeg = RealtimeSpeechSegmenter(role: .mic, meetingStartedMonotonic: t0)
    let roomSilence = [Float](repeating: 0.0002, count: Int(0.65 * sr))
    let quietUserInterruption = (0..<Int(0.95 * sr)).map { i -> Float in
        // Peak 0.042 -> RMS ~ 0.0297 (quiet user speech that old 0.144 gate completely dropped!)
        Float(0.042 * sin(2.0 * .pi * 165.0 * Double(i) / sr))
    }
    var micCompleted: [RealtimeSpeechSegmenter.CompletedSegment] = []
    let micStream = roomSilence + quietUserInterruption + roomSilence
    var pos = 0
    while pos < micStream.count {
        let end = min(micStream.count, pos + 1_600)
        micCompleted.append(contentsOf: micSeg.append(
            monoSamples: Array(micStream[pos..<end]),
            sourceSampleRate: sr,
            bleedSuppressionGate: loudRemoteGate,
            nowMonotonic: t0 + Double(end) / sr
        ))
        pos = end
    }
    #expect(micCompleted.count == 1)

    // 3) Per-utterance speaker reassignment (existing speaker + brand-new speaker) without altering sibling utterances in cluster
    var doc = MeetingDocument(title: "Разбор ролей спикеров")
    doc.appendOrMergeUtterance(MeetingUtterance(
        id: "u_local", speakerID: "local_user", speakerName: "Александр", colorIndex: 0, isLocalUser: true,
        startOffsetSeconds: 5, endOffsetSeconds: 9, text: "Начнем по воронке."
    ))
    doc.appendOrMergeUtterance(MeetingUtterance(
        id: "u_rem_a", speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 12, endOffsetSeconds: 16, text: "По входящим лидам рост двадцать процентов."
    ), maxMergeGapSeconds: 0.1)
    doc.appendOrMergeUtterance(MeetingUtterance(
        id: "u_rem_b", speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 18, endOffsetSeconds: 22, text: "А по enterprise сделкам цикл сократился."
    ), maxMergeGapSeconds: 0.1)
    doc.appendOrMergeUtterance(MeetingUtterance(
        id: "u_rem_c", speakerID: "remote_1", speakerName: "Виктор", colorIndex: 1, isLocalUser: false,
        startOffsetSeconds: 25, endOffsetSeconds: 29, text: "Юристы согласовали новый шаблон договора."
    ), maxMergeGapSeconds: 0.1)
    doc.appendOrMergeUtterance(MeetingUtterance(
        id: "u_sergey", speakerID: "remote_2", speakerName: "Сергей", colorIndex: 2, isLocalUser: false,
        startOffsetSeconds: 32, endOffsetSeconds: 36, text: "Подтверждаю по договору."
    ), maxMergeGapSeconds: 0.1)

    // Reassign ONLY `u_rem_b` from Виктор -> Сергей
    #expect(doc.reassignUtteranceSpeaker(utteranceID: "u_rem_b", toSpeakerID: "remote_2") == true)
    #expect(doc.utterances[1].speakerName == "Виктор")
    #expect(doc.utterances[2].speakerID == "remote_2")
    #expect(doc.utterances[2].speakerName == "Сергей")
    #expect(doc.utterances[2].colorIndex == 2)
    #expect(doc.utterances[3].speakerName == "Виктор")

    // Reassign ONLY `u_rem_c` to a brand-new speaker, then rename that new speaker to "Дмитрий"
    let createdSpk = doc.reassignUtteranceToNewSpeaker(utteranceID: "u_rem_c")
    #expect(createdSpk != nil)
    if let createdSpk {
        doc.renameSpeaker(id: createdSpk.id, to: "Дмитрий")
        #expect(doc.utterances[1].speakerName == "Виктор")
        #expect(doc.utterances[2].speakerName == "Сергей")
        #expect(doc.utterances[3].speakerName == "Дмитрий")
        #expect(doc.utterances[3].colorIndex != 0 && doc.utterances[3].colorIndex != 1 && doc.utterances[3].colorIndex != 2)
    }
    #expect(doc.activeSpeakerCount == 4)

    // Round-trip through Markdown to ensure reassigned utterances persist losslessly
    let roundTripped = MeetingMarkdownCodec.parse(
        id: doc.id,
        title: doc.title,
        createdAt: doc.startedAt,
        markdownBody: MeetingMarkdownCodec.serializeBody(doc)
    )
    #expect(roundTripped.utterances.map(\.speakerName) == ["Александр", "Виктор", "Сергей", "Дмитрий", "Сергей"])
}

@Test func windowTitleTwoPassExactBeforePrefixMatching() {
    // Live windows share identical first 24 chars ("acme desk - сделка #42 "):
    // Window 0 is a longer archive tab, Window 1 is the exact title!
    let liveTitles = [
        "Acme Desk - Сделка #42 - Архив 2025",
        "Acme Desk - Сделка #42"
    ]

    // 1) Single entry asking for exact title MUST bind to Window 1 (exact), never Window 0 (24-char prefix collision)
    let singleEntry = SavedWindowEntry(
        bundleID: "com.aside.browser",
        appName: "Aside",
        appPath: nil,
        windowTitleHint: "Acme Desk - Сделка #42",
        windowIndex: 0,
        displayIndex: 0,
        normX: 0, normY: 0, normW: 0.5, normH: 1, zOrder: 0
    )
    let singleMap = WindowSceneZOrder.matchWindowsByTitleAndIndex(
        savedEntries: [(originalIndex: 0, entry: singleEntry)],
        liveWindowTitles: liveTitles
    )
    #expect(singleMap[0] == 1)

    // 2) Two entries: Entry 0 (lower windowIndex=0!) has a stale suffix that only matches by prefix,
    //    while Entry 1 (windowIndex=1) is an exact match for Window 1.
    //    Global Pass 1 must reserve Window 1 for Entry 1 BEFORE Global Pass 2 binds Window 0 to Entry 0!
    let prefixOnlyEntry = SavedWindowEntry(
        bundleID: "com.aside.browser",
        appName: "Aside",
        appPath: nil,
        windowTitleHint: "Acme Desk - Сделка #42 - Черновик",
        windowIndex: 0,
        displayIndex: 0,
        normX: 0, normY: 0, normW: 0.5, normH: 1, zOrder: 1
    )
    let exactEntry = SavedWindowEntry(
        bundleID: "com.aside.browser",
        appName: "Aside",
        appPath: nil,
        windowTitleHint: "Acme Desk - Сделка #42",
        windowIndex: 1,
        displayIndex: 0,
        normX: 0.5, normY: 0, normW: 0.5, normH: 1, zOrder: 0
    )
    let dualMap = WindowSceneZOrder.matchWindowsByTitleAndIndex(
        savedEntries: [(originalIndex: 0, entry: prefixOnlyEntry), (originalIndex: 1, entry: exactEntry)],
        liveWindowTitles: liveTitles
    )
    #expect(dualMap[1] == 1)
    #expect(dualMap[0] == 0)

    // 3) Longest-prefix disambiguation in Pass 2 when BOTH windows share the same first 24 chars
    //    ("acme desk - квартальный ") and both added a live suffix so neither matches Pass 1 exact:
    let modifiedLive = [
        "Acme Desk - Квартальный отчет - Факт (изменено)",
        "Acme Desk - Квартальный отчет - План (изменено)"
    ]
    let planEntry = SavedWindowEntry(
        bundleID: "com.aside.browser", appName: "Aside", appPath: nil,
        windowTitleHint: "Acme Desk - Квартальный отчет - План",
        windowIndex: 0, displayIndex: 0, normX: 0, normY: 0, normW: 0.5, normH: 1, zOrder: 0
    )
    let factEntry = SavedWindowEntry(
        bundleID: "com.aside.browser", appName: "Aside", appPath: nil,
        windowTitleHint: "Acme Desk - Квартальный отчет - Факт",
        windowIndex: 1, displayIndex: 0, normX: 0.5, normY: 0, normW: 0.5, normH: 1, zOrder: 1
    )
    let longPrefixMap = WindowSceneZOrder.matchWindowsByTitleAndIndex(
        savedEntries: [(originalIndex: 0, entry: planEntry), (originalIndex: 1, entry: factEntry)],
        liveWindowTitles: modifiedLive
    )
    #expect(longPrefixMap[0] == 1)
    #expect(longPrefixMap[1] == 0)
}

private final class CountingEmbedderSpy: TextEmbedder, @unchecked Sendable {
    private let base = AppleHybridEmbedder()
    private let lock = NSLock()
    private var _count = 0

    var modelID: String { base.modelID }
    var dimensions: Int { base.dimensions }

    var embedCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    func embed(_ text: String) -> [Float]? {
        lock.lock()
        _count += 1
        lock.unlock()
        return base.embed(text)
    }
}

@Test func sqliteBusyTimeoutAndIncrementalMtimeVaultSyncSkipsUnchangedFiles() async throws {
    let paths = makeTempPaths()
    defer { try? FileManager.default.removeItem(at: paths.vaultRoot.deletingLastPathComponent()) }

    let spy = CountingEmbedderSpy()
    let engine = try JarvisEngine(paths: paths, embedder: spy)

    // 1) SQLite busy_timeout must be >= 3000ms for cross-process WAL safety between Block.app and block-mcp
    #expect(engine.index.currentBusyTimeoutMilliseconds() >= 3_000)

    // 2) Populate 16 vault notes + 1 live meeting item
    var notes: [VaultItem] = []
    for i in 1...16 {
        let item = try engine.captureText("Заметка номер \(i) по архитектуре хранилища #vault")
        notes.append(item)
    }
    var liveMeeting = try engine.store.saveCapture(
        kind: .meeting,
        title: "Созвон с клиентом",
        body: "Реплика первая",
        tags: ["meeting"]
    )
    try engine.index.upsert(liveMeeting)
    let baselineEmbeds = spy.embedCallCount
    #expect(baselineEmbeds == 17)

    // 3) Simulate Block.app updating the live meeting checkpoint (store.updateItem + index.upsert),
    //    then a second MCP-side engine running incremental sync (`reindex(forceFullScan: false)`):
    //    0 unchanged files should be re-embedded!
    try await Task.sleep(nanoseconds: 15_000_000)
    liveMeeting.body = "Реплика первая\n\nРеплика вторая в живой встрече"
    liveMeeting = try engine.store.updateItem(liveMeeting)
    try engine.index.upsert(liveMeeting)
    #expect(spy.embedCallCount == baselineEmbeds + 1)

    let mcpSpy = CountingEmbedderSpy()
    let mcpEngine = try JarvisEngine(paths: paths, embedder: mcpSpy)
    // Because Block.app already persisted exact disk mtime + file_size + contentHash into SQLite,
    // MCP init incremental sync must parse 0 files, open 0 SQLite write transactions, and embed 0 items
    // even when `paths.vaultRoot` traverses `/var` -> `/private/var` or a symlinked `~/Block`!
    #expect(mcpSpy.embedCallCount == 0)
    #expect(mcpEngine.index.lastSyncParsedFileCount == 0)
    #expect(mcpEngine.index.lastSyncWriteTransactionCount == 0)

    // Verify explicitly via a user-level symlinked vault directory (`~/Block -> target`) as well
    let symlinkVaultURL = paths.vaultRoot.deletingLastPathComponent().appendingPathComponent("vault-symlink")
    try FileManager.default.createSymbolicLink(at: symlinkVaultURL, withDestinationURL: paths.vaultRoot)
    let symlinkPaths = JarvisPaths(vaultRoot: symlinkVaultURL, indexDirectory: paths.indexDirectory)
    let symlinkSpy = CountingEmbedderSpy()
    let symlinkEngine = try JarvisEngine(paths: symlinkPaths, embedder: symlinkSpy)
    #expect(symlinkEngine.store.listMarkdownFileStats().count == 17)
    #expect(symlinkSpy.embedCallCount == 0)
    #expect(symlinkEngine.index.lastSyncParsedFileCount == 0)
    #expect(symlinkEngine.index.lastSyncWriteTransactionCount == 0)

    // 4) Modify ONLY 1 external `.md` file on disk -> incremental sync must parse & re-embed ONLY that 1 file (never all 17!)
    try await Task.sleep(nanoseconds: 15_000_000)
    let targetPath = notes[5].filePath
    var rawMD = try String(contentsOfFile: targetPath, encoding: .utf8)
    rawMD += "\nИнкрементальныйМаркерРаундаТри9911\n"
    try rawMD.write(toFile: targetPath, atomically: false, encoding: .utf8)

    let totalCount = try mcpEngine.reindex(forceFullScan: false)
    #expect(totalCount == 17)
    #expect(mcpEngine.index.lastSyncParsedFileCount == 1)
    #expect(mcpEngine.index.lastSyncWriteTransactionCount == 1)
    #expect(mcpSpy.embedCallCount == 1)
    #expect((try mcpEngine.search("ИнкрементальныйМаркерРаундаТри9911")).first?.id == notes[5].id)

    // Subsequent sync with zero changes must again parse 0 files and acquire 0 write locks
    _ = try mcpEngine.reindex(forceFullScan: false)
    #expect(mcpEngine.index.lastSyncParsedFileCount == 0)
    #expect(mcpEngine.index.lastSyncWriteTransactionCount == 0)

    // 5) Even if an external tool modifies a file while preserving its exact old `mtime` (`setAttributes([.modificationDate])`),
    //    persisted `file_size` in SQLite catches the delta across a brand-new process/engine instance!
    let preservedMtimePath = notes[2].filePath
    let savedMtime = try FileManager.default.attributesOfItem(atPath: preservedMtimePath)[.modificationDate] as? Date
    var md2 = try String(contentsOfFile: preservedMtimePath, encoding: .utf8)
    md2 += "\nМаркерСохраненногоMtime7744\n"
    try md2.write(toFile: preservedMtimePath, atomically: false, encoding: .utf8)
    if let savedMtime {
        try FileManager.default.setAttributes([.modificationDate: savedMtime], ofItemAtPath: preservedMtimePath)
    }
    let freshProcessSpy = CountingEmbedderSpy()
    let freshProcessEngine = try JarvisEngine(paths: paths, embedder: freshProcessSpy)
    #expect(freshProcessEngine.index.lastSyncParsedFileCount == 1)
    #expect(freshProcessSpy.embedCallCount == 1)
    #expect((try freshProcessEngine.search("МаркерСохраненногоMtime7744")).first?.id == notes[2].id)

    // 6) Live `jarvis-mcp` subprocess fingerprint regression:
    //    After priming `lastVaultFingerprint` with `block_stats`, modifying an OLDER file (with mtime < maxFileMtime!)
    //    AND adding a nested subfolder `.md` file (`notes/sub/nested.md`) must both trigger incremental sync on next `block_search`!
    let mcpBin = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build/debug/jarvis-mcp")
    if FileManager.default.isExecutableFile(atPath: mcpBin.path) {
        let proc = Process()
        proc.executableURL = mcpBin
        proc.arguments = ["--allow-write"]
        var env = ProcessInfo.processInfo.environment
        env["BLOCK_VAULT_DIR"] = paths.vaultRoot.path
        env["BLOCK_INDEX_DIR"] = paths.indexDirectory.path
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = Pipe()
        try proc.run()

        let primeReq = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"block_stats","arguments":{}}}"# + "\n"
        try inPipe.fileHandleForWriting.write(contentsOf: Data(primeReq.utf8))

        // Wait until response #1 arrives so `lastVaultFingerprint` is definitely primed inside the running MCP process
        var firstReply = Data()
        while !firstReply.contains(0x0A) {
            let chunk = outPipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            firstReply.append(chunk)
        }
        #expect(String(decoding: firstReply, as: UTF8.self).contains("\"id\":1"))

        // Edit `notes[0]` and stamp an OLDER mtime (`now - 7200s`, strictly below `maxFileMtime` of `notes[15]`!)
        let oldNotePath = notes[0].filePath
        var oldNoteMD = try String(contentsOfFile: oldNotePath, encoding: .utf8)
        oldNoteMD += "\nМаркерСтарогоMtimeПодМаксимумом5511\n"
        try oldNoteMD.write(toFile: oldNotePath, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(-7200)],
            ofItemAtPath: oldNotePath
        )

        // Also write a `.md` file inside a nested subfolder `notes/sub/nested.md`
        let nestedDir = paths.folder(for: .note).appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("nested.md")
        try "# Вложенная заметка\nМаркерВложеннойПапки8822\n".write(to: nestedFile, atomically: true, encoding: .utf8)

        let searchReqs = """
        {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"block_search","arguments":{"query":"МаркерСтарогоMtimeПодМаксимумом5511"}}}
        {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"block_search","arguments":{"query":"МаркерВложеннойПапки8822"}}}
        
        """
        try inPipe.fileHandleForWriting.write(contentsOf: Data(searchReqs.utf8))
        try inPipe.fileHandleForWriting.close()

        let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
        let remStr = String(decoding: remOut, as: UTF8.self)
        #expect(remStr.contains(notes[0].id))
        #expect(remStr.contains("Вложенная заметка"))
    }
}

}

private func renderTextLinesImage(width: Int, height: Int, fontSize: CGFloat = 28, draws: [(String, CGPoint)]) -> CGImage {
    let cs = CGColorSpaceCreateDeviceRGB()
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold),
        .foregroundColor: NSColor.black
    ]
    for (str, pt) in draws {
        (str as NSString).draw(at: pt, withAttributes: attrs)
    }
    NSGraphicsContext.restoreGraphicsState()
    return ctx.makeImage()!
}
