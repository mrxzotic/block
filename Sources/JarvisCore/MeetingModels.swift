import Accelerate
import Foundation

public struct MeetingSpeaker: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var colorIndex: Int
    public var isLocalUser: Bool

    public init(id: String, name: String, colorIndex: Int, isLocalUser: Bool) {
        self.id = id
        self.name = name
        self.colorIndex = colorIndex
        self.isLocalUser = isLocalUser
    }
}

public struct MeetingUtterance: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var speakerID: String
    public var speakerName: String
    public var colorIndex: Int
    public var isLocalUser: Bool
    public var startOffsetSeconds: Double
    public var endOffsetSeconds: Double
    public var text: String

    public init(
        id: String = ULID.generate(),
        speakerID: String,
        speakerName: String,
        colorIndex: Int,
        isLocalUser: Bool,
        startOffsetSeconds: Double,
        endOffsetSeconds: Double,
        text: String
    ) {
        self.id = id
        self.speakerID = speakerID
        self.speakerName = speakerName
        self.colorIndex = colorIndex
        self.isLocalUser = isLocalUser
        self.startOffsetSeconds = startOffsetSeconds
        self.endOffsetSeconds = endOffsetSeconds
        self.text = text
    }

    public var formattedTimestamp: String {
        MeetingTimeFormatter.mmss(startOffsetSeconds)
    }
}

public struct MeetingSection: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public var number: Int
    public var title: String
    /// ID of the utterance before which this section header appears (`nil` = at top or end).
    public var beforeUtteranceID: String?
    public var isCollapsed: Bool

    public init(
        id: String = ULID.generate(),
        number: Int,
        title: String,
        beforeUtteranceID: String? = nil,
        isCollapsed: Bool = false
    ) {
        self.id = id
        self.number = number
        self.title = title
        self.beforeUtteranceID = beforeUtteranceID
        self.isCollapsed = isCollapsed
    }
}

public struct MeetingDocument: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var startedAt: Date
    public var durationSeconds: Double
    public var speakers: [MeetingSpeaker]
    public var utterances: [MeetingUtterance]
    public var sections: [MeetingSection]
    public var notes: String

    private struct LocalMergedChunk: Sendable {
        var startOffsetSeconds: Double
        var endOffsetSeconds: Double
        var text: String
    }

    /// Preserves constituent sub-utterance boundaries when consecutive `.mic` chunks merge,
    /// so retrospective echo cleanup strips ONLY an acoustic-bleed suffix without ever deleting genuine user speech.
    private var localSubchunksByUtteranceID: [String: [LocalMergedChunk]] = [:]

    private enum CodingKeys: String, CodingKey {
        case id, title, startedAt, durationSeconds, speakers, utterances, sections, notes
    }

    public static func == (lhs: MeetingDocument, rhs: MeetingDocument) -> Bool {
        lhs.id == rhs.id &&
        lhs.title == rhs.title &&
        lhs.startedAt == rhs.startedAt &&
        lhs.durationSeconds == rhs.durationSeconds &&
        lhs.speakers == rhs.speakers &&
        lhs.utterances == rhs.utterances &&
        lhs.sections == rhs.sections &&
        lhs.notes == rhs.notes
    }

    public init(
        id: String = ULID.generate(),
        title: String,
        startedAt: Date = Date(),
        durationSeconds: Double = 0,
        speakers: [MeetingSpeaker] = [],
        utterances: [MeetingUtterance] = [],
        sections: [MeetingSection] = [],
        notes: String = ""
    ) {
        self.id = id
        self.title = title
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
        self.speakers = speakers
        self.utterances = utterances
        self.sections = sections
        self.notes = notes
    }

    public var activeSpeakerCount: Int {
        let usedIDs = Set(utterances.map(\.speakerID))
        return max(usedIDs.isEmpty ? speakers.count : usedIDs.count, utterances.isEmpty ? 1 : usedIDs.count)
    }

    public mutating func renameSpeaker(id speakerID: String, to newName: String) {
        let cleaned = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
        guard !cleaned.isEmpty else { return }

        if let idx = speakers.firstIndex(where: { $0.id == speakerID }) {
            speakers[idx].name = cleaned
        }
        for i in utterances.indices where utterances[i].speakerID == speakerID {
            utterances[i].speakerName = cleaned
        }
    }

    public mutating func ensureLocalSpeakerRegistered(defaultName: String = "Вы") {
        guard !speakers.contains(where: \.isLocalUser) else { return }
        let cleaned = defaultName.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
        let safeName = cleaned.isEmpty ? "Вы" : cleaned
        speakers.insert(
            MeetingSpeaker(id: "local_user", name: safeName, colorIndex: 0, isLocalUser: true),
            at: 0
        )
    }

    /// Reassigns a single utterance to an existing speaker without touching any other utterances in the old cluster.
    @discardableResult
    public mutating func reassignUtteranceSpeaker(utteranceID: String, toSpeakerID targetSpeakerID: String) -> Bool {
        guard let uIdx = utterances.firstIndex(where: { $0.id == utteranceID }),
              let target = speakers.first(where: { $0.id == targetSpeakerID }) else {
            return false
        }
        utterances[uIdx].speakerID = target.id
        utterances[uIdx].speakerName = target.name
        utterances[uIdx].colorIndex = target.colorIndex
        utterances[uIdx].isLocalUser = target.isLocalUser
        if target.isLocalUser {
            if localSubchunksByUtteranceID[utteranceID] == nil {
                localSubchunksByUtteranceID[utteranceID] = [
                    LocalMergedChunk(
                        startOffsetSeconds: utterances[uIdx].startOffsetSeconds,
                        endOffsetSeconds: utterances[uIdx].endOffsetSeconds,
                        text: utterances[uIdx].text
                    )
                ]
            }
        } else {
            localSubchunksByUtteranceID.removeValue(forKey: utteranceID)
        }
        return true
    }

    /// Splits a single utterance out into a brand-new speaker with a distinct ID and color index,
    /// leaving all other utterances of the previous speaker cluster intact.
    @discardableResult
    public mutating func reassignUtteranceToNewSpeaker(utteranceID: String, customName: String? = nil) -> MeetingSpeaker? {
        guard let uIdx = utterances.firstIndex(where: { $0.id == utteranceID }) else {
            return nil
        }

        let remoteCount = speakers.filter { !$0.isLocalUser }.count
        var nextNum = max(1, remoteCount + 1)
        while speakers.contains(where: { $0.name.lowercased() == "спикер \(nextNum)" }) {
            nextNum += 1
        }

        let providedName = customName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
        let finalName = (providedName?.isEmpty == false) ? providedName! : "Спикер \(nextNum)"

        let usedColors = Set(speakers.filter { !$0.isLocalUser }.map { abs($0.colorIndex) % 6 })
        let preferredColor = (1...5).first(where: { !usedColors.contains($0) }) ?? (1 + (remoteCount % 5))
        let newID = "manual_\(ULID.generate().suffix(8).lowercased())"

        let created = MeetingSpeaker(
            id: newID,
            name: finalName,
            colorIndex: preferredColor,
            isLocalUser: false
        )
        speakers.append(created)

        utterances[uIdx].speakerID = created.id
        utterances[uIdx].speakerName = created.name
        utterances[uIdx].colorIndex = created.colorIndex
        utterances[uIdx].isLocalUser = false
        localSubchunksByUtteranceID.removeValue(forKey: utteranceID)
        return created
    }

    /// Appends or chronologically inserts a new utterance:
    /// - Deduplicates loudspeaker-to-mic acoustic echo using strict word-level ordered matching (never substrings!),
    ///   plus retrospective cleanup when a short `.mic` bleed chunk completed ASR before the full `.system` utterance.
    /// - Disables echo deduplication completely when `suppressAcousticEcho == false` (e.g. headphones / AirPods output).
    /// - Merges consecutive rapid chunks from the same speaker (unless separated by a section marker).
    /// - Inserts out-of-order ASR completions at their true chronological `startOffsetSeconds` position.
    public mutating func appendOrMergeUtterance(
        _ incoming: MeetingUtterance,
        suppressAcousticEcho: Bool = true,
        maxMergeGapSeconds: Double = 3.8,
        maxMergedLength: Int = 310
    ) {
        let cleanText = incoming.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanText.isEmpty else { return }

        if suppressAcousticEcho {
            if incoming.isLocalUser {
                if isEchoOfRecentRemoteUtterance(incoming, cleanText: cleanText) {
                    return
                }
            } else {
                // Retrospective cleanup: if a short `.mic` bleed fragment finished ASR earlier than this
                // overlapping `.system` utterance (on built-in speakers), remove the phantom `.mic` echo!
                removeRetrospectiveMicEchoes(overlappedByRemote: incoming, remoteCleanText: cleanText)
            }
        }

        if !speakers.contains(where: { $0.id == incoming.speakerID }) {
            speakers.append(MeetingSpeaker(
                id: incoming.speakerID,
                name: incoming.speakerName,
                colorIndex: incoming.colorIndex,
                isLocalUser: incoming.isLocalUser
            ))
        }

        // Check if this utterance arrived chronologically after (or slightly overlapping) the current tail
        if let lastIdx = utterances.indices.last, incoming.startOffsetSeconds >= utterances[lastIdx].startOffsetSeconds - 0.6 {
            let last = utterances[lastIdx]
            let gap = incoming.startOffsetSeconds - last.endOffsetSeconds
            let hasSectionAtTail = sections.contains { $0.beforeUtteranceID == nil }
            if !hasSectionAtTail &&
               last.speakerID == incoming.speakerID &&
               gap >= -0.8 && gap <= maxMergeGapSeconds &&
               (last.text.count + 1 + cleanText.count) <= maxMergedLength {
                if incoming.isLocalUser {
                    var chunks = localSubchunksByUtteranceID[last.id] ?? [
                        LocalMergedChunk(startOffsetSeconds: last.startOffsetSeconds, endOffsetSeconds: last.endOffsetSeconds, text: last.text)
                    ]
                    chunks.append(LocalMergedChunk(
                        startOffsetSeconds: incoming.startOffsetSeconds,
                        endOffsetSeconds: incoming.endOffsetSeconds,
                        text: cleanText
                    ))
                    localSubchunksByUtteranceID[last.id] = chunks
                }
                utterances[lastIdx].text = last.text + " " + cleanText
                utterances[lastIdx].endOffsetSeconds = max(last.endOffsetSeconds, incoming.endOffsetSeconds)
                durationSeconds = max(durationSeconds, utterances[lastIdx].endOffsetSeconds)
                return
            }

            for sIdx in sections.indices where sections[sIdx].beforeUtteranceID == nil {
                sections[sIdx].beforeUtteranceID = incoming.id
            }

            var item = incoming
            item.text = cleanText
            if item.isLocalUser {
                localSubchunksByUtteranceID[item.id] = [
                    LocalMergedChunk(startOffsetSeconds: item.startOffsetSeconds, endOffsetSeconds: item.endOffsetSeconds, text: cleanText)
                ]
            }
            utterances.append(item)
            durationSeconds = max(durationSeconds, item.endOffsetSeconds)
            return
        }

        // Out-of-order ASR completion (e.g., longer remote chunk finished 150ms after a short mic ack):
        // insert at true chronological position!
        var item = incoming
        item.text = cleanText
        if item.isLocalUser {
            localSubchunksByUtteranceID[item.id] = [
                LocalMergedChunk(startOffsetSeconds: item.startOffsetSeconds, endOffsetSeconds: item.endOffsetSeconds, text: cleanText)
            ]
        }
        if let insertIdx = utterances.firstIndex(where: { $0.startOffsetSeconds > item.startOffsetSeconds }) {
            utterances.insert(item, at: insertIdx)
        } else {
            for sIdx in sections.indices where sections[sIdx].beforeUtteranceID == nil {
                sections[sIdx].beforeUtteranceID = item.id
            }
            utterances.append(item)
        }
        durationSeconds = max(durationSeconds, item.endOffsetSeconds)
    }

    private func isEchoOfRecentRemoteUtterance(_ micUtterance: MeetingUtterance, cleanText: String) -> Bool {
        for u in utterances.suffix(10) where !u.isLocalUser {
            if Self.isAcousticEcho(
                micStart: micUtterance.startOffsetSeconds,
                micEnd: micUtterance.endOffsetSeconds,
                micText: cleanText,
                remoteStart: u.startOffsetSeconds,
                remoteEnd: u.endOffsetSeconds,
                remoteText: u.text
            ) {
                return true
            }
        }
        return false
    }

    private mutating func removeRetrospectiveMicEchoes(overlappedByRemote remote: MeetingUtterance, remoteCleanText: String) {
        let scanStart = max(0, utterances.count - 10)
        guard scanStart < utterances.count else { return }

        var indicesToRemove: [Int] = []
        for idx in scanStart..<utterances.count {
            let u = utterances[idx]
            guard u.isLocalUser else { continue }

            if let chunks = localSubchunksByUtteranceID[u.id], chunks.count > 1 {
                let surviving = chunks.filter { chunk in
                    !Self.isAcousticEcho(
                        micStart: chunk.startOffsetSeconds,
                        micEnd: chunk.endOffsetSeconds,
                        micText: chunk.text,
                        remoteStart: remote.startOffsetSeconds,
                        remoteEnd: remote.endOffsetSeconds,
                        remoteText: remoteCleanText
                    )
                }
                if surviving.isEmpty {
                    indicesToRemove.append(idx)
                } else if surviving.count < chunks.count {
                    utterances[idx].text = surviving.map(\.text).joined(separator: " ")
                    utterances[idx].startOffsetSeconds = surviving[0].startOffsetSeconds
                    utterances[idx].endOffsetSeconds = surviving[surviving.count - 1].endOffsetSeconds
                    localSubchunksByUtteranceID[u.id] = surviving
                }
                continue
            }

            if Self.isAcousticEcho(
                micStart: u.startOffsetSeconds,
                micEnd: u.endOffsetSeconds,
                micText: u.text,
                remoteStart: remote.startOffsetSeconds,
                remoteEnd: remote.endOffsetSeconds,
                remoteText: remoteCleanText
            ) {
                indicesToRemove.append(idx)
            }
        }

        guard !indicesToRemove.isEmpty else { return }
        for idx in indicesToRemove.reversed() {
            let removedID = utterances[idx].id
            localSubchunksByUtteranceID.removeValue(forKey: removedID)
            let replacementAnchor: String? = (idx + 1 < utterances.count) ? utterances[idx + 1].id : remote.id
            for sIdx in sections.indices where sections[sIdx].beforeUtteranceID == removedID {
                sections[sIdx].beforeUtteranceID = replacementAnchor
            }
            utterances.remove(at: idx)
        }
    }

    /// Strict word-level acoustic echo classifier:
    /// - NEVER uses substring `contains` (so remote `"да"` never deletes `"переносим задачу на завтра"`).
    /// - Requires genuine positive temporal overlap (`>= 45%` of the `.mic` segment overlapping `[remoteStart - 0.18, remoteEnd + 0.22]`),
    ///   so sequential human replies spoken right after a remote question (`"Хорошо, договорились!"`) are NEVER dropped as echo!
    /// - Acoustic echo cannot contain novel words longer than the remote source (`micTokens.count <= sysTokens.count`),
    ///   1-word backchannels (`"да"`, `"хорошо"`, `"ок"`) are never treated as echo, and words must match within a compact
    ///   contiguous window of the remote utterance (never cherry-picked across distant clauses).
    public static func isAcousticEcho(
        micStart: Double,
        micEnd: Double,
        micText: String,
        remoteStart: Double,
        remoteEnd: Double,
        remoteText: String
    ) -> Bool {
        let micDur = max(0.15, micEnd - micStart)
        let remDur = max(0.15, remoteEnd - remoteStart)
        let paddedRemStart = remoteStart - 0.18
        let paddedRemEnd = remoteEnd + 0.22
        let overlapSec = min(micEnd, paddedRemEnd) - max(micStart, paddedRemStart)
        let overlapRatio = overlapSec / micDur
        guard overlapSec >= 0.20, overlapRatio >= 0.45, micDur <= remDur + 1.20 else {
            return false
        }

        let micTokens = tokenizeForEchoCheck(micText)
        let sysTokens = tokenizeForEchoCheck(remoteText)
        guard micTokens.count >= 2, micTokens.count <= sysTokens.count else {
            return false
        }

        let orderedMatches = bestWindowedTokenSubsequence(micTokens: micTokens, sysTokens: sysTokens)
        let novelWords = micTokens.count - orderedMatches
        if micTokens.count <= 3 {
            return novelWords == 0
        }
        return novelWords <= 1 && (Double(orderedMatches) / Double(micTokens.count)) >= 0.80
    }

    private static func bestWindowedTokenSubsequence(micTokens: [String], sysTokens: [String]) -> Int {
        let winLen = min(sysTokens.count, micTokens.count + 4)
        if winLen >= sysTokens.count {
            return longestCommonTokenSubsequence(micTokens, sysTokens)
        }
        var best = 0
        for start in 0...(sysTokens.count - winLen) {
            let slice = Array(sysTokens[start..<(start + winLen)])
            let lcs = longestCommonTokenSubsequence(micTokens, slice)
            if lcs > best {
                best = lcs
                if best == micTokens.count { break }
            }
        }
        return best
    }

    private static func tokenizeForEchoCheck(_ s: String) -> [String] {
        let lower = s.lowercased().replacingOccurrences(of: "\u{0451}", with: "е")
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        return String(lower.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " })
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    private static func tokensMatchForEcho(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        // Tolerate minor ASR inflection suffix noise ONLY on long >=6-char words sharing a >=5-char stem
        if a.count >= 6 && b.count >= 6 && abs(a.count - b.count) <= 2 && a.prefix(5) == b.prefix(5) {
            return true
        }
        return false
    }

    private static func longestCommonTokenSubsequence(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let m = min(a.count, 80)
        let n = min(b.count, 80)
        var prev = [Int](repeating: 0, count: n + 1)
        var curr = [Int](repeating: 0, count: n + 1)
        for i in 0..<m {
            for j in 0..<n {
                if tokensMatchForEcho(a[i], b[j]) {
                    curr[j + 1] = prev[j] + 1
                } else {
                    curr[j + 1] = max(curr[j], prev[j + 1])
                }
            }
            swap(&prev, &curr)
        }
        return prev[n]
    }

    public mutating func addSection(title rawTitle: String, beforeUtteranceID: String? = nil) {
        let clean = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
        guard !clean.isEmpty else { return }
        let num = sections.count + 1
        sections.append(MeetingSection(number: num, title: clean, beforeUtteranceID: beforeUtteranceID, isCollapsed: false))
    }
}

public enum MeetingTimeFormatter {
    public static func mmss(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    public static func durationPill(_ seconds: Double) -> String {
        let mins = max(1, Int(round(seconds / 60.0)))
        if seconds < 60 {
            return "\(max(1, Int(round(seconds)))) сек"
        }
        if mins < 60 {
            return "\(mins) мин"
        }
        let h = mins / 60
        let m = mins % 60
        return m == 0 ? "\(h) ч" : "\(h) ч \(m) мин"
    }

    public static func russianSpeakersCount(_ count: Int) -> String {
        let n = max(1, count)
        let mod100 = n % 100
        let mod10 = n % 10
        if (11...14).contains(mod100) { return "\(n) спикеров" }
        if mod10 == 1 { return "\(n) спикер" }
        if (2...4).contains(mod10) { return "\(n) спикера" }
        return "\(n) спикеров"
    }
}

/// Round-trip Markdown serializer & parser for `MeetingDocument` inside `~/Block/meetings/*.md`.
/// Keeps Markdown 100% readable in Obsidian/VSCode/MCP while preserving structured speakers, colors, timestamps, and sections.
public enum MeetingMarkdownCodec {
    public static func serializeBody(_ doc: MeetingDocument) -> String {
        var lines: [String] = []
        let dateFmt = DateFormatter()
        dateFmt.locale = Locale(identifier: "ru_RU")
        dateFmt.dateFormat = "dd.MM.yyyy HH:mm"

        lines.append("Дата: \(dateFmt.string(from: doc.startedAt)) · Длительность: \(MeetingTimeFormatter.durationPill(doc.durationSeconds)) · \(MeetingTimeFormatter.russianSpeakersCount(doc.activeSpeakerCount)) <!--dur_sec:\(Int(round(doc.durationSeconds)))--> <!--start_ts:\(Int(round(doc.startedAt.timeIntervalSince1970)))-->")
        lines.append("")

        let trimmedNotes = doc.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNotes.isEmpty {
            lines.append("## Заметки")
            lines.append(trimmedNotes)
            lines.append("")
        }

        lines.append("## Транскрипт")
        lines.append("")

        var emittedSections = Set<String>()
        for u in doc.utterances {
            for sec in doc.sections where sec.beforeUtteranceID == u.id && !emittedSections.contains(sec.id) {
                emittedSections.insert(sec.id)
                lines.append("### \(sec.number). \(sec.title) <!--sec-->")
                lines.append("")
            }
            let roleSuffix = u.isLocalUser ? " <!--local:\(u.speakerID):\(u.colorIndex)-->" : " <!--spk:\(u.speakerID):\(u.colorIndex)-->"
            lines.append("**\(u.speakerName)** [\(u.formattedTimestamp)]\(roleSuffix)")
            lines.append(u.text)
            lines.append("")
        }

        for sec in doc.sections where !emittedSections.contains(sec.id) {
            lines.append("### \(sec.number). \(sec.title) <!--sec-->")
            lines.append("")
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func parse(from item: VaultItem) -> MeetingDocument {
        parse(id: item.id, title: item.title, createdAt: item.createdAt, markdownBody: item.body)
    }

    public static func parse(id: String, title: String, createdAt: Date, markdownBody: String) -> MeetingDocument {
        var notesLines: [String] = []
        var utterances: [MeetingUtterance] = []
        var sections: [MeetingSection] = []
        var speakersByID: [String: MeetingSpeaker] = [:]
        var nextColorIdx = 0

        enum ParseZone {
            case preamble
            case notes
            case transcript
        }
        var zone: ParseZone = .preamble
        var pendingSections: [(num: Int, title: String)] = []
        var currentSpeakerHeader: (id: String, name: String, color: Int, isLocal: Bool, offsetSec: Double)? = nil
        var currentUtteranceLines: [String] = []
        var maxDurationSec: Double = 0
        var resolvedStartedAt: Date = createdAt

        if let startTsRx = try? NSRegularExpression(pattern: #"<!--start_ts:(\d+)-->"#),
           let m = startTsRx.firstMatch(in: markdownBody, range: NSRange(location: 0, length: (markdownBody as NSString).length)),
           let ts = Double((markdownBody as NSString).substring(with: m.range(at: 1))), ts > 0 {
            resolvedStartedAt = Date(timeIntervalSince1970: ts)
        } else if let dateRx = try? NSRegularExpression(pattern: #"Дата:\s*(\d{2}\.\d{2}\.\d{4}\s+\d{2}:\d{2})"#),
                  let m = dateRx.firstMatch(in: markdownBody, range: NSRange(location: 0, length: (markdownBody as NSString).length)) {
            let ds = (markdownBody as NSString).substring(with: m.range(at: 1))
            let df = DateFormatter()
            df.locale = Locale(identifier: "ru_RU")
            df.dateFormat = "dd.MM.yyyy HH:mm"
            if let parsedDate = df.date(from: ds) {
                resolvedStartedAt = parsedDate
            }
        }

        if let exactSecRx = try? NSRegularExpression(pattern: #"<!--dur_sec:(\d+)-->"#),
           let m = exactSecRx.firstMatch(in: markdownBody, range: NSRange(location: 0, length: (markdownBody as NSString).length)),
           let secs = Double((markdownBody as NSString).substring(with: m.range(at: 1))) {
            maxDurationSec = secs
        } else {
            maxDurationSec = parseHumanRussianDuration(in: markdownBody)
        }

        func flushUtterance() {
            guard let hdr = currentSpeakerHeader else { return }
            let text = currentUtteranceLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            currentSpeakerHeader = nil
            currentUtteranceLines.removeAll()
            guard !text.isEmpty else { return }

            let uID = ULID.generate()
            for p in pendingSections {
                sections.append(MeetingSection(number: p.num, title: p.title, beforeUtteranceID: uID))
            }
            pendingSections.removeAll()

            let estEnd = hdr.offsetSec + max(2.0, Double(text.count) * 0.065)
            maxDurationSec = max(maxDurationSec, estEnd)
            utterances.append(MeetingUtterance(
                id: uID,
                speakerID: hdr.id,
                speakerName: hdr.name,
                colorIndex: hdr.color,
                isLocalUser: hdr.isLocal,
                startOffsetSeconds: hdr.offsetSec,
                endOffsetSeconds: estEnd,
                text: text
            ))
        }

        let headerRx = try? NSRegularExpression(pattern: #"^\*\*(.+?)\*\*\s*\[(\d{1,2}:\d{2}(?::\d{2})?)\](?:\s*<!--(local|spk):([^:>]+):(\d+)-->)?\s*$"#)
        let sectionRx = try? NSRegularExpression(pattern: #"^###\s*(\d+)\.\s*(.+?)(?:\s*<!--sec-->)?\s*$"#)

        for rawLine in markdownBody.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed == "## Заметки" {
                flushUtterance()
                zone = .notes
                continue
            }
            if trimmed == "## Транскрипт" {
                flushUtterance()
                zone = .transcript
                continue
            }

            if zone == .notes {
                notesLines.append(rawLine)
                continue
            }

            let ns = trimmed as NSString
            let isExplicitSection = trimmed.hasSuffix("<!--sec-->") || currentSpeakerHeader == nil || currentUtteranceLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true
            if isExplicitSection,
               let secM = sectionRx?.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                flushUtterance()
                zone = .transcript
                let num = Int(ns.substring(with: secM.range(at: 1))) ?? (sections.count + pendingSections.count + 1)
                let secTitle = ns.substring(with: secM.range(at: 2)).trimmingCharacters(in: .whitespaces)
                pendingSections.append((num, secTitle))
                continue
            }

            if let hdrM = headerRx?.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
                flushUtterance()
                zone = .transcript
                let spkName = ns.substring(with: hdrM.range(at: 1)).trimmingCharacters(in: .whitespaces)
                let timeStr = ns.substring(with: hdrM.range(at: 2))
                let offsetSec = parseTimestampSeconds(timeStr)

                var spkID = "spk_\(spkName.lowercased())"
                var isLocal = (spkName == "Вы")
                var color = -1

                if hdrM.range(at: 3).location != NSNotFound {
                    isLocal = (ns.substring(with: hdrM.range(at: 3)) == "local")
                }
                if hdrM.range(at: 4).location != NSNotFound {
                    spkID = ns.substring(with: hdrM.range(at: 4))
                }
                if hdrM.range(at: 5).location != NSNotFound {
                    color = Int(ns.substring(with: hdrM.range(at: 5))) ?? -1
                }

                if let existing = speakersByID[spkID] {
                    color = existing.colorIndex
                    isLocal = existing.isLocalUser
                } else {
                    if color < 0 {
                        color = nextColorIdx
                        nextColorIdx += 1
                    } else {
                        nextColorIdx = max(nextColorIdx, color + 1)
                    }
                    speakersByID[spkID] = MeetingSpeaker(id: spkID, name: spkName, colorIndex: color, isLocalUser: isLocal)
                }

                currentSpeakerHeader = (spkID, spkName, color, isLocal, offsetSec)
                continue
            }

            if currentSpeakerHeader != nil {
                currentUtteranceLines.append(rawLine)
            } else if zone == .preamble && !trimmed.isEmpty && !trimmed.hasPrefix("Дата:") {
                notesLines.append(rawLine)
            }
        }

        flushUtterance()
        for p in pendingSections {
            sections.append(MeetingSection(number: p.num, title: p.title, beforeUtteranceID: nil))
        }

        let orderedSpeakers = speakersByID.values.sorted {
            if $0.isLocalUser != $1.isLocalUser { return $0.isLocalUser }
            return $0.colorIndex < $1.colorIndex
        }

        return MeetingDocument(
            id: id,
            title: title,
            startedAt: resolvedStartedAt,
            durationSeconds: maxDurationSec,
            speakers: orderedSpeakers,
            utterances: utterances,
            sections: sections,
            notes: notesLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private static func parseTimestampSeconds(_ str: String) -> Double {
        let parts = str.split(separator: ":").compactMap { Double($0) }
        if parts.count == 3 {
            return parts[0] * 3600 + parts[1] * 60 + parts[2]
        } else if parts.count == 2 {
            return parts[0] * 60 + parts[1]
        }
        return 0
    }

    private static func parseHumanRussianDuration(in body: String) -> Double {
        guard let lineRange = body.range(of: #"Длительность:\s*([^\n·]+)"#, options: .regularExpression) else {
            return 0
        }
        let seg = String(body[lineRange])
        var total: Double = 0
        let ns = seg as NSString
        if let hRx = try? NSRegularExpression(pattern: #"(\d+)\s*ч"#),
           let m = hRx.firstMatch(in: seg, range: NSRange(location: 0, length: ns.length)),
           let h = Double(ns.substring(with: m.range(at: 1))) {
            total += h * 3600
        }
        if let mRx = try? NSRegularExpression(pattern: #"(\d+)\s*мин"#),
           let m = mRx.firstMatch(in: seg, range: NSRange(location: 0, length: ns.length)),
           let mins = Double(ns.substring(with: m.range(at: 1))) {
            total += mins * 60
        }
        if let sRx = try? NSRegularExpression(pattern: #"(\d+)\s*сек"#),
           let m = sRx.firstMatch(in: seg, range: NSRange(location: 0, length: ns.length)),
           let secs = Double(ns.substring(with: m.range(at: 1))) {
            total += secs
        }
        return total
    }
}

// MARK: - Real-Time Local Acoustic Voiceprint Extractor & Online Speaker Clusterer (Zero Cloud, <2ms on M4)

/// Separates multiple remote participants on a single system-audio tap stream into consistent speaker IDs
/// using a 32-dim L2-normalized vocal-tract MFCC + formant contrast + zero-DC-bias F0 voiceprint.
/// Specifically engineered to separate multiple speakers of the SAME gender with close F0 (e.g. men at ~108 Hz vs ~116 Hz).
public final class OnlineVoiceprintClusterer: @unchecked Sendable {
    public struct ClusterAssignment: Equatable, Sendable {
        public let speakerID: String
        public let speakerIndex: Int // 1-based remote speaker index (Спикер 1, Спикер 2, ...)
        public let colorIndex: Int
        public let similarity: Float

        public init(speakerID: String, speakerIndex: Int, colorIndex: Int, similarity: Float) {
            self.speakerID = speakerID
            self.speakerIndex = speakerIndex
            self.colorIndex = colorIndex
            self.similarity = similarity
        }
    }

    private struct Centroid {
        let speakerID: String
        let speakerIndex: Int
        let colorIndex: Int
        var vector: [Float]
        var totalVoicedSeconds: Double
    }

    private let lock = NSLock()
    private var centroids: [Centroid] = []
    private let maxRemoteSpeakers: Int
    /// Cosine similarity threshold below which a well-voiced (>=1.05s) segment spawns a new speaker cluster.
    private let newSpeakerSimilarityThreshold: Float

    public init(maxRemoteSpeakers: Int = 6, newSpeakerSimilarityThreshold: Float = 0.82) {
        self.maxRemoteSpeakers = max(1, maxRemoteSpeakers)
        self.newSpeakerSimilarityThreshold = newSpeakerSimilarityThreshold
    }

    public func reset() {
        lock.lock()
        centroids.removeAll()
        lock.unlock()
    }

    public func assignRemoteSpeaker(samples16k: [Float]) -> ClusterAssignment {
        let (vec, voicedSec) = Self.extractVoiceprint(samples: samples16k, sampleRate: 16_000)
        return assignRemoteSpeaker(voiceprint: vec, voicedDurationSeconds: voicedSec)
    }

    public func assignRemoteSpeaker(voiceprint: [Float], voicedDurationSeconds: Double) -> ClusterAssignment {
        lock.lock()
        defer { lock.unlock() }

        guard !voiceprint.isEmpty else {
            return ensureFallbackFirstSpeakerUnlocked()
        }

        if centroids.isEmpty {
            let first = Centroid(
                speakerID: "remote_1",
                speakerIndex: 1,
                colorIndex: 1,
                vector: voiceprint,
                totalVoicedSeconds: max(0.3, voicedDurationSeconds)
            )
            centroids.append(first)
            return ClusterAssignment(speakerID: first.speakerID, speakerIndex: 1, colorIndex: 1, similarity: 1.0)
        }

        var bestIdx = 0
        var bestSim: Float = -1.0
        for (idx, c) in centroids.enumerated() {
            let sim = Self.cosineSimilarity(voiceprint, c.vector)
            if sim > bestSim {
                bestSim = sim
                bestIdx = idx
            }
        }

        // Only spawn a new remote speaker if the utterance has enough clean voiced material (>= 1.05s)
        // AND differs clearly from all known speaker centroids. Short interjections ("Да", "Ок") attach to nearest speaker.
        if bestSim < newSpeakerSimilarityThreshold &&
           voicedDurationSeconds >= 1.05 &&
           centroids.count < maxRemoteSpeakers {
            let nextNum = centroids.count + 1
            let created = Centroid(
                speakerID: "remote_\(nextNum)",
                speakerIndex: nextNum,
                colorIndex: nextNum, // 0 is reserved for local user ("Вы" / "Александр")
                vector: voiceprint,
                totalVoicedSeconds: voicedDurationSeconds
            )
            centroids.append(created)
            return ClusterAssignment(speakerID: created.speakerID, speakerIndex: nextNum, colorIndex: created.colorIndex, similarity: 1.0)
        }

        // Smooth EMA update on matching speaker centroid when confidence is high
        if voicedDurationSeconds >= 0.65 && bestSim >= newSpeakerSimilarityThreshold * 0.94 {
            let weight = Float(min(0.28, max(0.06, voicedDurationSeconds / (centroids[bestIdx].totalVoicedSeconds + voicedDurationSeconds))))
            var updated = centroids[bestIdx].vector
            for i in 0..<min(updated.count, voiceprint.count) {
                updated[i] = updated[i] * (1.0 - weight) + voiceprint[i] * weight
            }
            centroids[bestIdx].vector = Self.l2Normalize(updated)
            centroids[bestIdx].totalVoicedSeconds += voicedDurationSeconds
        }

        let hit = centroids[bestIdx]
        return ClusterAssignment(speakerID: hit.speakerID, speakerIndex: hit.speakerIndex, colorIndex: hit.colorIndex, similarity: bestSim)
    }

    private func ensureFallbackFirstSpeakerUnlocked() -> ClusterAssignment {
        if let first = centroids.first {
            return ClusterAssignment(speakerID: first.speakerID, speakerIndex: first.speakerIndex, colorIndex: first.colorIndex, similarity: 1.0)
        }
        let dummy = Self.l2Normalize(Array(repeating: Float(1.0), count: 32))
        let first = Centroid(speakerID: "remote_1", speakerIndex: 1, colorIndex: 1, vector: dummy, totalVoicedSeconds: 0.5)
        centroids.append(first)
        return ClusterAssignment(speakerID: "remote_1", speakerIndex: 1, colorIndex: 1, similarity: 1.0)
    }

    private static let melFilterBank24: [[(bin: Int, weight: Double)]] = {
        let nFFT = 1024
        let sr = 16_000.0
        let nFilters = 24
        // Focus strictly on the 170..3900 Hz vocal-tract formant passband (F1, F2, F3, F4):
        // immune to >4 kHz Zoom/WebRTC/AirPods-HFP codec roll-off cliffs that otherwise glue different speakers together!
        let fMin = 170.0
        let fMax = 3_900.0
        func hzToMel(_ hz: Double) -> Double { 2595.0 * log10(1.0 + hz / 700.0) }
        func melToHz(_ mel: Double) -> Double { 700.0 * (pow(10.0, mel / 2595.0) - 1.0) }

        let melLo = hzToMel(fMin)
        let melHi = hzToMel(fMax)
        var melPts = [Double](repeating: 0, count: nFilters + 2)
        for i in 0..<(nFilters + 2) {
            melPts[i] = melLo + (melHi - melLo) * Double(i) / Double(nFilters + 1)
        }
        let binPts = melPts.map { melToHz($0) * Double(nFFT) / sr }

        var filters: [[(bin: Int, weight: Double)]] = []
        filters.reserveCapacity(nFilters)
        for m in 0..<nFilters {
            let left = binPts[m]
            let center = binPts[m + 1]
            let right = binPts[m + 2]
            let kStart = max(1, Int(floor(left)))
            let kEnd = min(nFFT / 2 - 1, Int(ceil(right)))
            var weights: [(Int, Double)] = []
            var wSum = 0.0
            if kStart <= kEnd {
                for k in kStart...kEnd {
                    let fk = Double(k)
                    let w: Double
                    if fk < center {
                        w = (fk - left) / max(1e-6, center - left)
                    } else {
                        w = (right - fk) / max(1e-6, right - center)
                    }
                    if w > 0.01 {
                        weights.append((k, w))
                        wSum += w
                    }
                }
            }
            if weights.isEmpty {
                let fallbackBin = max(1, min(nFFT / 2 - 1, Int(round(center))))
                filters.append([(fallbackBin, 1.0)])
            } else {
                let norm = max(1e-6, wSum)
                filters.append(weights.map { ($0.0, $0.1 / norm) })
            }
        }
        return filters
    }()

    /// Extracts a 32-dim L2-normalized voiceprint from 16 kHz mono float samples:
    /// - Applies 0.97 pre-emphasis to flatten universal -12 dB/oct glottal roll-off before 1024-pt FFT.
    /// - Dims 0..15: Orthogonal DCT-II MFCCs (`C_1..C_16`, `C_0` excluded for 100% gain invariance) over the 170..3900 Hz formant passband.
    /// - Dims 16..27: 8 vocal-tract resonance subbands (`F1/F2/F3/F4`) + 4 inter-formant cavity ratios.
    /// - Dims 28..31: Zero-DC-dominance balanced log-F0 (centered at 135 Hz, light weight), pitch IQR, voiced ratio, harmonicity.
    public static func extractVoiceprint(samples: [Float], sampleRate: Double = 16_000) -> (vector: [Float], voicedSeconds: Double) {
        let frameSize = 1024
        let pitchWin = 512
        let hop = 256
        guard samples.count >= frameSize, sampleRate > 0 else {
            return ([], 0)
        }

        let log2n = vDSP_Length(10)
        guard let fft = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return ([], 0)
        }
        defer { vDSP_destroy_fftsetup(fft) }

        var hann = [Float](repeating: 0, count: frameSize)
        vDSP_hann_window(&hann, vDSP_Length(frameSize), Int32(vDSP_HANN_NORM))

        // Adaptive energy gate so silence frames never dilute vocal tract resonances
        var frameRMSList: [Float] = []
        var offset = 0
        while offset + frameSize <= samples.count {
            var rms: Float = 0
            samples.withUnsafeBufferPointer { buf in
                vDSP_rmsqv(buf.baseAddress! + offset, 1, &rms, vDSP_Length(frameSize))
            }
            frameRMSList.append(rms)
            offset += hop
        }
        guard let peakRMS = frameRMSList.max(), peakRMS >= 0.002 else {
            return ([], 0)
        }
        let activeGate = max(0.0025, peakRMS * 0.18)

        let minLag = max(16, Int(round(sampleRate / 360.0))) // ~360 Hz max F0
        let maxLag = min(pitchWin - 16, Int(round(sampleRate / 72.0))) // ~72 Hz min F0

        let nMel = 24
        let filters = Self.melFilterBank24
        var voicedMelAccum = [Double](repeating: 0, count: nMel)
        var activeMelAccum = [Double](repeating: 0, count: nMel)
        var voicedTiltAccum: Double = 0
        var activeTiltAccum: Double = 0
        var pitchesHz: [Double] = []
        var harmonicities: [Double] = []
        var voicedFrames = 0
        var activeFrames = 0

        var pitchWindowed = [Float](repeating: 0, count: pitchWin)
        var preEmphWindowed = [Float](repeating: 0, count: frameSize)
        var real = [Float](repeating: 0, count: frameSize / 2)
        var imag = [Float](repeating: 0, count: frameSize / 2)
        var mags = [Float](repeating: 0, count: frameSize / 2)

        offset = 0
        var fIdx = 0
        while offset + frameSize <= samples.count {
            let rms = frameRMSList[fIdx]
            fIdx += 1
            if rms < activeGate {
                offset += hop
                continue
            }
            activeFrames += 1

            // Un-preemphasized central 512 samples for clean F0 autocorrelation
            for i in 0..<pitchWin {
                pitchWindowed[i] = samples[offset + 256 + i] * hann[256 + i]
            }
            // First-order 0.97 pre-emphasis for vocal-tract FFT so universal glottal roll-off never dominates formants!
            for i in 0..<frameSize {
                let idx = offset + i
                let prev: Float = idx > 0 ? samples[idx - 1] : samples[idx]
                preEmphWindowed[i] = (samples[idx] - 0.97 * prev) * hann[i]
            }

            var frameIsVoiced = false
            pitchWindowed.withUnsafeBufferPointer { wPtr in
                let pBase = wPtr.baseAddress!
                var r0: Float = 0
                vDSP_dotpr(pBase, 1, pBase, 1, &r0, vDSP_Length(pitchWin))
                if r0 > 1e-6 && maxLag > minLag {
                    var bestCorr: Float = 0
                    var bestLag = minLag
                    for lag in stride(from: minLag, through: maxLag, by: 2) {
                        let len = pitchWin - lag
                        var c: Float = 0
                        var eLag: Float = 0
                        vDSP_dotpr(pBase, 1, pBase + lag, 1, &c, vDSP_Length(len))
                        vDSP_dotpr(pBase + lag, 1, pBase + lag, 1, &eLag, vDSP_Length(len))
                        let normC = c / sqrt(r0 * max(1e-7, eLag))
                        if normC > bestCorr {
                            bestCorr = normC
                            bestLag = lag
                        }
                    }
                    for fine in [bestLag - 1, bestLag + 1] where fine >= minLag && fine <= maxLag {
                        let len = pitchWin - fine
                        var c: Float = 0
                        var eLag: Float = 0
                        vDSP_dotpr(pBase, 1, pBase + fine, 1, &c, vDSP_Length(len))
                        vDSP_dotpr(pBase + fine, 1, pBase + fine, 1, &eLag, vDSP_Length(len))
                        let normC = c / sqrt(r0 * max(1e-7, eLag))
                        if normC > bestCorr {
                            bestCorr = normC
                            bestLag = fine
                        }
                    }
                    if bestCorr >= 0.40 {
                        frameIsVoiced = true
                        voicedFrames += 1
                        pitchesHz.append(sampleRate / Double(bestLag))
                        harmonicities.append(Double(bestCorr))
                    }
                }
            }

            // 1024-pt FFT on pre-emphasized frame -> 24 triangular log-Mel formant bands
            real.withUnsafeMutableBufferPointer { rBuf in
                imag.withUnsafeMutableBufferPointer { iBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    preEmphWindowed.withUnsafeBytes { rawPtr in
                        let complexPtr = rawPtr.bindMemory(to: DSPComplex.self)
                        vDSP_ctoz(complexPtr.baseAddress!, 2, &split, 1, vDSP_Length(frameSize / 2))
                    }
                    vDSP_fft_zrip(fft, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(frameSize / 2))
                }
            }

            for m in 0..<nMel {
                var ampSum = 0.0
                for (bin, w) in filters[m] {
                    ampSum += sqrt(max(0.0, Double(mags[bin]))) * w
                }
                let logBand = log(1e-6 + ampSum)
                activeMelAccum[m] += logBand
                if frameIsVoiced {
                    voicedMelAccum[m] += logBand
                }
            }

            var loAmp = 0.0
            for bin in 5..<25 { loAmp += sqrt(max(0.0, Double(mags[bin]))) }
            var hiAmp = 0.0
            for bin in 120..<250 { hiAmp += sqrt(max(0.0, Double(mags[bin]))) }
            let frameTilt = log(1e-6 + hiAmp / 130.0) - log(1e-6 + loAmp / 20.0)
            activeTiltAccum += frameTilt
            if frameIsVoiced {
                voicedTiltAccum += frameTilt
            }

            offset += hop
        }

        guard activeFrames >= 2 else {
            return ([], 0)
        }

        let useVoiced = (voicedFrames >= 3)
        let denom = 1.0 / Double(useVoiced ? voicedFrames : activeFrames)
        let rawSource = useVoiced ? voicedMelAccum : activeMelAccum
        let meanTilt = (useVoiced ? voicedTiltAccum : activeTiltAccum) * denom
        var centeredMel = rawSource.map { $0 * denom }

        // Dynamic floor clamp (3.6 nat = ~31 dB below speaker's formant peak) prevents dead/codec-cut bands from creating shared cliffs
        if let peakBand = centeredMel.max() {
            let floorVal = peakBand - 3.6
            for i in 0..<nMel where centeredMel[i] < floorVal {
                centeredMel[i] = floorVal
            }
        }

        // Cepstral mean subtraction makes vocal-tract signature 100% invariant to mic / Zoom volume gain
        let globalMelMean = centeredMel.reduce(0, +) / Double(nMel)
        for i in 0..<nMel {
            centeredMel[i] -= globalMelMean
        }

        var feat = [Float]()
        feat.reserveCapacity(32)

        // Sub-block 1 (Dims 0..15, 44% energy): Unit-normalized Orthogonal DCT-II MFCCs C_1..C_16
        // (`C_0` omitted for 100% gain invariance; vowel-heavy `C_2..C_4` tempered so sentence vowel changes
        // never split a single speaker, while `C_1` glottal tilt and `C_6..C_16` vocal-tract cavities separate speakers!)
        let mfccWeights: [Double] = [
            1.10, 0.25, 0.28, 0.45, 0.95, 1.45, 1.75, 1.85,
            1.85, 1.75, 1.60, 1.45, 1.30, 1.15, 1.00, 0.85
        ]
        var tractRaw = [Float]()
        tractRaw.reserveCapacity(16)
        for k in 1...16 {
            var dctSum = 0.0
            for m in 0..<nMel {
                dctSum += centeredMel[m] * cos(.pi * Double(k) * (Double(m) + 0.5) / Double(nMel))
            }
            let val = (dctSum / Double(nMel)) * mfccWeights[k - 1]
            tractRaw.append(Float(val))
        }
        let tractUnit = l2Normalize(tractRaw)
        let tractScale = Float(0.44.squareRoot())
        for v in tractUnit { feat.append(v * tractScale) }

        // Sub-block 2 (Dims 16..23, 20% energy): Vowel-invariant upper laryngeal / piriform fossa bands (Mel 15..23 = ~1.85..3.90 kHz) + glottal tilt
        let upperSlice = Array(centeredMel[15..<24])
        let upperMean = upperSlice.reduce(0, +) / Double(upperSlice.count)
        var formantRaw = [Float]()
        formantRaw.reserveCapacity(8)
        for i in 0..<7 {
            formantRaw.append(Float(upperSlice[i] - upperMean))
        }
        formantRaw.append(Float(meanTilt * 0.40))
        let formantUnit = l2Normalize(formantRaw)
        let formantScale = Float(0.20.squareRoot())
        for v in formantUnit { feat.append(v * formantScale) }

        // Sub-block 3 (Dims 24..31, 36% energy): Zero-DC-bias shift-invariant trigonometric log-F0 kernel (`cos(w*(u1-u2))`)
        // Because `cos^2 + sin^2 == 1` at EVERY pitch, there is 0.0 constant male/female bias while close pitches match and 10+ Hz differences separate!
        pitchesHz.sort()
        let medianF0: Double = pitchesHz.isEmpty ? 120.0 : max(68.0, min(360.0, pitchesHz[pitchesHz.count / 2]))
        let q25: Double = pitchesHz.isEmpty ? medianF0 : max(68.0, min(360.0, pitchesHz[pitchesHz.count / 4]))
        let q75: Double = pitchesHz.isEmpty ? medianF0 : max(68.0, min(360.0, pitchesHz[(pitchesHz.count * 3) / 4]))
        let uMed = log2(medianF0 / 120.0)
        let uLo  = log2(q25 / 120.0)
        let uHi  = log2(q75 / 120.0)
        let meanHarm = ((harmonicities.isEmpty ? 0.68 : harmonicities.reduce(0, +) / Double(harmonicities.count)) - 0.68) * 1.8

        let pitchRaw: [Float] = [
            Float(cos(1.5 * uMed) * 0.85),
            Float(sin(1.5 * uMed) * 0.85),
            Float(cos(6.2 * uMed) * 1.35),
            Float(sin(6.2 * uMed) * 1.35),
            Float(cos(3.8 * uLo) * 0.65),
            Float(sin(3.8 * uLo) * 0.65),
            Float(cos(3.8 * uHi) * 0.65),
            Float(meanHarm)
        ]
        let pitchUnit = l2Normalize(pitchRaw)
        let pitchScale = Float(0.36.squareRoot())
        for v in pitchUnit { feat.append(v * pitchScale) }

        // Require genuine harmonic voicing (>= 6 voiced frames and >= 18% voiced ratio) so coughs/clicks never count as speech duration,
        // while crediting full active speech span (vowels + consonants) on genuinely spoken turns!
        let hasGenuineVoicing = voicedFrames >= 6 && Double(voicedFrames) >= Double(activeFrames) * 0.18
        let effectiveSpeechFrames = hasGenuineVoicing ? activeFrames : voicedFrames
        let voicedSec = Double(effectiveSpeechFrames * hop) / sampleRate
        return (l2Normalize(feat), voicedSec)
    }

    public static func l2Normalize(_ v: [Float]) -> [Float] {
        guard !v.isEmpty else { return [] }
        var sumSq: Float = 0
        vDSP_svesq(v, 1, &sumSq, vDSP_Length(v.count))
        let norm = sqrt(sumSq)
        guard norm > 1e-6 else { return v }
        var out = [Float](repeating: 0, count: v.count)
        var inv = 1.0 / norm
        vDSP_vsmul(v, 1, &inv, &out, 1, vDSP_Length(v.count))
        return out
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        let n = min(a.count, b.count)
        guard n > 0 else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(n))
        return max(-1.0, min(1.0, dot))
    }
}

// MARK: - Headphones vs Loudspeaker Route Classifier (Disables Bleed/Echo Gating on Headphones)

public enum AudioOutputRouteClassifier {
    public static let transportBuiltIn: UInt32     = 0x626C746E // 'bltn'
    public static let transportBluetooth: UInt32   = 0x626C7574 // 'blut'
    public static let transportBluetoothLE: UInt32 = 0x626C6561 // 'blea'
    public static let transportUSB: UInt32         = 0x75736220 // 'usb '
    public static let transportDisplayPort: UInt32 = 0x64707274 // 'dprt'
    public static let transportHDMI: UInt32        = 0x68646D69 // 'hdmi'
    public static let transportAirPlay: UInt32     = 0x61697270 // 'airp'
    public static let transportThunderbolt: UInt32 = 0x7468756E // 'thun'

    public static let dataSourceHeadphones: UInt32      = 0x6864706E // 'hdpn'
    public static let dataSourceInternalSpeaker: UInt32 = 0x6973706B // 'ispk'

    /// Returns `true` when system audio outputs to isolated headphones / headset (AirPods, Bluetooth headphones,
    /// wired 3.5mm jack, USB headset) where physical speaker-to-mic acoustic bleed does NOT exist.
    public static func isHeadphonesOutput(
        transportType: UInt32,
        dataSourceFourCC: UInt32?,
        deviceUID: String,
        deviceName: String
    ) -> Bool {
        let lowerUID = deviceUID.lowercased()
        let lowerName = deviceName.lowercased()
        let combined = lowerUID + " " + lowerName

        // Check explicit table/conference speakerphones FIRST so "Jabra Speak 710" / "Poly Sync" never masquerade as headphones
        let openSpeakerKeywords = [
            "builtinspeaker", "speakerphone", "jabra speak", "poly sync", "powerconf", "громкая связь",
            "speaker", "динамик", "studio display", "display",
            "hdmi", "homepod", "sonos", "soundbar", "macbook", "imac", "mac mini", "mac studio"
        ]
        if openSpeakerKeywords.contains(where: { combined.contains($0) }) || dataSourceFourCC == dataSourceInternalSpeaker {
            return false
        }

        let explicitHeadphoneKeywords = [
            "builtinheadphone", "headphone", "headphones", "headset",
            "airpods", "earpods", "beats", "buds", "galaxy buds", "pixel buds",
            "наушник", "гарнитур", "wh-1000", "wf-1000", "qc35", "qc45",
            "quietcomfort", "jabra", "plantronics", "poly ", "sennheiser", "airpodsmax"
        ]
        if explicitHeadphoneKeywords.contains(where: { combined.contains($0) }) {
            return true
        }

        if dataSourceFourCC == dataSourceHeadphones {
            return true
        }

        if transportType == transportBluetooth || transportType == transportBluetoothLE {
            return true
        }
        if transportType == transportUSB {
            return true
        }
        return false
    }
}

// MARK: - Adaptive Real-Time Speech Segmenter (Pre-Roll Aligned Valley Splitter)

/// Adaptive real-time VAD utterance segmenter for a single 16 kHz mono float stream (`.mic` or `.system`).
/// Keeps a 260ms (`13 * 320 = 4,160` samples) pre-roll ring buffer before speech onset, flushes after `>= 520ms`
/// trailing silence, or splits long uninterrupted monologues at a low-energy valley between `11.5s` and `14.0s`
/// with exact 1:1 `frameEnergies` <-> `activeSamples` index alignment (zero pre-roll offset mid-word cuts!).
public final class RealtimeSpeechSegmenter {
    public enum StreamRole: String, Sendable {
        case mic
        case system
    }

    public struct CompletedSegment: Sendable {
        public let role: StreamRole
        public let samples16k: [Float]
        public let startOffsetSeconds: Double
        public let endOffsetSeconds: Double

        public init(role: StreamRole, samples16k: [Float], startOffsetSeconds: Double, endOffsetSeconds: Double) {
            self.role = role
            self.samples16k = samples16k
            self.startOffsetSeconds = startOffsetSeconds
            self.endOffsetSeconds = endOffsetSeconds
        }
    }

    public let role: StreamRole
    private let sampleRate: Double = 16_000
    private let meetingStartedMonotonic: CFAbsoluteTime
    private var resamplePhase: Double = 0
    private var lastSample: Float = 0
    private var hasLastSample = false

    private var preRoll: [Float] = []
    private let preRollMaxSamples = 4_160 // 260ms @ 16kHz (exact 13 * 320 frames)
    private var activeSamples: [Float] = []
    private var activeStartWallOffset: Double = 0

    // 20ms frame (320 samples @ 16kHz) energy VAD; invariant during active speech: `activeSamples.count == frameEnergies.count * 320`
    private var frameBuf: [Float] = []
    private var frameEnergies: [Float] = []
    private var noiseFloor: Double = 0.0010
    private var warmupFrames = 0
    private var inSpeech = false
    private var consecutiveVoiced = 0
    private var totalVoicedInSegment = 0
    private var trailingSilenceFrames = 0
    private var candidateTurnCutSample: Int? = nil
    private var voicedFramesAfterCandidateCut = 0

    public init(role: StreamRole, meetingStartedMonotonic: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) {
        self.role = role
        self.meetingStartedMonotonic = meetingStartedMonotonic
        self.frameBuf.reserveCapacity(320)
        self.preRoll.reserveCapacity(preRollMaxSamples + 512)
    }

    public func append(
        monoSamples: [Float],
        sourceSampleRate: Double,
        bleedSuppressionGate: Double = 0,
        nowMonotonic: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    ) -> [CompletedSegment] {
        guard !monoSamples.isEmpty, sourceSampleRate > 0 else { return [] }

        let step = sourceSampleRate / sampleRate
        var pcm16k: [Float] = []
        pcm16k.reserveCapacity(Int(Double(monoSamples.count) / step) + 4)

        var pos = resamplePhase
        let count = monoSamples.count
        while pos < Double(count) {
            let idx = Int(pos)
            let frac = Float(pos - Double(idx))
            let s0Raw: Float = (idx == 0 && hasLastSample && pos < 1.0) ? lastSample : monoSamples[min(idx, count - 1)]
            let s1Raw: Float = monoSamples[min(idx + 1, count - 1)]
            let s0: Float = s0Raw.isFinite ? s0Raw : 0
            let s1: Float = s1Raw.isFinite ? s1Raw : 0
            let rawInterp = s0 + (s1 - s0) * frac
            let interp = rawInterp.isFinite ? max(-1.0, min(1.0, rawInterp)) : 0
            pcm16k.append(interp)
            pos += step
        }
        resamplePhase = pos - Double(count)
        let tail = monoSamples[count - 1]
        lastSample = tail.isFinite ? tail : 0
        hasLastSample = true

        guard !pcm16k.isEmpty else { return [] }

        let bufferEndWallOffset = max(0, nowMonotonic - meetingStartedMonotonic)
        let totalNewSamples = pcm16k.count
        var outSegments: [CompletedSegment] = []

        for (idx, s) in pcm16k.enumerated() {
            frameBuf.append(s)
            if frameBuf.count >= 320 {
                let remainingAfterThisSample = max(0, totalNewSamples - 1 - idx)
                let frameEndWallOffset = max(0, bufferEndWallOffset - Double(remainingAfterThisSample) / sampleRate)
                if let seg = processFrame20ms(frameBuf, bleedGate: bleedSuppressionGate, frameEndWallOffset: frameEndWallOffset) {
                    outSegments.append(seg)
                }
                frameBuf.removeAll(keepingCapacity: true)
            }
        }
        return outSegments
    }

    public func flushRemaining(nowMonotonic: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()) -> CompletedSegment? {
        guard inSpeech, totalVoicedInSegment >= 4, activeSamples.count >= 4_000 else {
            resetSegmentState()
            return nil
        }
        let startSec = max(0, activeStartWallOffset)
        let durSec = Double(activeSamples.count) / sampleRate
        let wallNowOffset = max(startSec + 0.3, nowMonotonic - meetingStartedMonotonic)
        let endSec = min(wallNowOffset, startSec + max(0.3, durSec))
        let seg = CompletedSegment(
            role: role,
            samples16k: activeSamples,
            startOffsetSeconds: startSec,
            endOffsetSeconds: max(startSec + 0.3, endSec)
        )
        resetSegmentState()
        return seg
    }

    private func processFrame20ms(_ frame: [Float], bleedGate: Double, frameEndWallOffset: Double) -> CompletedSegment? {
        var rmsFloat: Float = 0
        vDSP_rmsqv(frame, 1, &rmsFloat, vDSP_Length(frame.count))
        let rms = Double(rmsFloat)
        warmupFrames += 1

        if warmupFrames <= 4 {
            noiseFloor = warmupFrames == 1 ? max(0.00015, min(0.02, rms)) : (noiseFloor * 0.5 + min(0.02, rms) * 0.5)
        } else if !inSpeech && rms < max(0.0020, noiseFloor * 2.4) {
            noiseFloor = max(0.00015, min(0.02, noiseFloor * 0.92 + rms * 0.08))
        }

        let baseThreshold = (role == .system) ? max(0.0022, noiseFloor * 3.1) : max(0.0028, noiseFloor * 3.6)
        let effectiveThreshold = max(baseThreshold, bleedGate)
        let isVoiced = rms >= effectiveThreshold

        if !inSpeech {
            preRoll.append(contentsOf: frame)
            if preRoll.count > preRollMaxSamples {
                preRoll.removeFirst(preRoll.count - preRollMaxSamples)
            }
            if isVoiced {
                consecutiveVoiced += 1
                if consecutiveVoiced >= 3 {
                    inSpeech = true
                    totalVoicedInSegment = consecutiveVoiced
                    trailingSilenceFrames = 0
                    activeSamples = preRoll
                    // Include ALL pre-roll 20ms frames in `frameEnergies` so `frameEnergies[f]` maps 1:1 to `activeSamples[f*320 ..< (f+1)*320]`!
                    frameEnergies = Self.computeFrameEnergies320(activeSamples)
                    activeStartWallOffset = max(0, frameEndWallOffset - Double(activeSamples.count) / sampleRate)
                    preRoll.removeAll(keepingCapacity: true)
                }
            } else {
                consecutiveVoiced = 0
            }
            return nil
        }

        // Currently inside active speech segment
        let prevSilenceFrames = trailingSilenceFrames
        activeSamples.append(contentsOf: frame)
        frameEnergies.append(rmsFloat)

        if isVoiced {
            // Fast inter-speaker turn pause (180ms..500ms = 9..25 frames) on `.system`:
            // record exact midpoint inside that silence valley so if a DIFFERENT speaker just started talking,
            // we split cleanly at the pause instead of gluing two speakers under one `speakerID`!
            if role == .system && prevSilenceFrames >= 9 && (activeSamples.count - 320) >= 22_400 {
                let midpointFramesBack = 1 + (prevSilenceFrames / 2)
                let cutBytesAligned = max(0, activeSamples.count - midpointFramesBack * 320)
                if cutBytesAligned >= 19_200 {
                    candidateTurnCutSample = cutBytesAligned
                    voicedFramesAfterCandidateCut = 0
                }
            }
            consecutiveVoiced += 1
            totalVoicedInSegment += 1
            trailingSilenceFrames = 0
            if candidateTurnCutSample != nil {
                voicedFramesAfterCandidateCut += 1
            }
        } else {
            consecutiveVoiced = 0
            trailingSilenceFrames += 1
        }

        // Fast speaker-change split verification after ~1.04s of voiced post-pause speech on `.system`
        if role == .system,
           let cutSample = candidateTurnCutSample,
           voicedFramesAfterCandidateCut >= 52,
           activeSamples.count - cutSample >= 17_600 {
            candidateTurnCutSample = nil
            voicedFramesAfterCandidateCut = 0

            let preSlice = Array(activeSamples.prefix(cutSample))
            let postSlice = Array(activeSamples.dropFirst(cutSample))
            let (vpPre, secPre) = OnlineVoiceprintClusterer.extractVoiceprint(samples: preSlice, sampleRate: sampleRate)
            let (vpPost, secPost) = OnlineVoiceprintClusterer.extractVoiceprint(samples: postSlice, sampleRate: sampleRate)
            if !vpPre.isEmpty && !vpPost.isEmpty &&
               secPre >= 0.50 && secPost >= 0.50 &&
               OnlineVoiceprintClusterer.cosineSimilarity(vpPre, vpPost) < 0.76 {
                let startSec = max(0, activeStartWallOffset)
                let endSec = startSec + Double(preSlice.count) / sampleRate
                activeSamples = postSlice
                frameEnergies = Self.computeFrameEnergies320(postSlice)
                activeStartWallOffset = endSec
                totalVoicedInSegment = 52
                trailingSilenceFrames = 0
                return CompletedSegment(role: role, samples16k: preSlice, startOffsetSeconds: startSec, endOffsetSeconds: endSec)
            }
        }

        // 1) Natural pause after speech (>= 26 frames = 520ms trailing silence)
        if trailingSilenceFrames >= 26 {
            let trimSamples = max(0, (trailingSilenceFrames - 9) * 320)
            let keptCount = max(0, activeSamples.count - trimSamples)
            let payload = Array(activeSamples.prefix(keptCount))
            let startSec = max(0, activeStartWallOffset)
            let endSec = startSec + Double(payload.count) / sampleRate
            let valid = (totalVoicedInSegment >= 4 && payload.count >= 4_000)
            resetSegmentState()
            return valid ? CompletedSegment(role: role, samples16k: payload, startOffsetSeconds: startSec, endOffsetSeconds: endSec) : nil
        }

        // 2) Long continuous monologue: cut cleanly inside the quietest 60ms valley once >= 11.5s (or hard-cut at 14.0s)
        let maxSoftSamples = Int(11.5 * sampleRate)
        let maxHardSamples = Int(14.0 * sampleRate)
        if activeSamples.count >= maxSoftSamples {
            let preRollOffsetSamples = max(0, activeSamples.count - frameEnergies.count * 320)
            let totalFrames = frameEnergies.count
            let searchLo = max(20, totalFrames - 160)
            var bestValleyStart = max(0, totalFrames - 2)
            var bestEnergy: Float = .greatestFiniteMagnitude
            if searchLo + 4 <= totalFrames {
                for f in searchLo..<(totalFrames - 2) {
                    let e = (frameEnergies[f] + frameEnergies[f + 1] + frameEnergies[f + 2]) / 3.0
                    if e < bestEnergy {
                        bestEnergy = e
                        bestValleyStart = f
                    }
                }
            }

            if bestEnergy < Float(effectiveThreshold * 1.45) || activeSamples.count >= maxHardSamples {
                // Cut right at the midpoint boundary of the 3-frame valley `[f, f+1, f+2]` -> after frame `f + 1` (i.e. `(f + 2) * 320`)
                let cutFrameCount = min(totalFrames, bestValleyStart + 2)
                let cutSample = min(activeSamples.count, preRollOffsetSamples + cutFrameCount * 320)
                let head = Array(activeSamples.prefix(cutSample))
                let remainder = Array(activeSamples.dropFirst(cutSample))
                let remEnergies = Self.computeFrameEnergies320(remainder)

                let startSec = max(0, activeStartWallOffset)
                let endSec = startSec + Double(head.count) / sampleRate

                activeSamples = remainder
                frameEnergies = remEnergies
                activeStartWallOffset = endSec
                totalVoicedInSegment = max(1, remainder.count / 640)
                trailingSilenceFrames = 0
                candidateTurnCutSample = nil
                voicedFramesAfterCandidateCut = 0

                if head.count >= 4_800 {
                    return CompletedSegment(role: role, samples16k: head, startOffsetSeconds: startSec, endOffsetSeconds: endSec)
                }
            }
        }

        return nil
    }

    private static func computeFrameEnergies320(_ samples: [Float]) -> [Float] {
        let nFrames = samples.count / 320
        guard nFrames > 0 else { return [] }
        var energies = [Float](repeating: 0, count: nFrames)
        samples.withUnsafeBufferPointer { buf in
            let base = buf.baseAddress!
            for f in 0..<nFrames {
                var rms: Float = 0
                vDSP_rmsqv(base + f * 320, 1, &rms, 320)
                energies[f] = rms
            }
        }
        return energies
    }

    private func resetSegmentState() {
        activeSamples.removeAll(keepingCapacity: true)
        frameEnergies.removeAll(keepingCapacity: true)
        preRoll.removeAll(keepingCapacity: true)
        inSpeech = false
        consecutiveVoiced = 0
        totalVoicedInSegment = 0
        trailingSilenceFrames = 0
        candidateTurnCutSample = nil
        voicedFramesAfterCandidateCut = 0
    }
}

// MARK: - Post-Stop Tail Transcription Pipeline Tracker & ASR Error Formatter

/// Guarantees zero lost utterances when stopping a meeting or quitting the app:
/// - Tracks active/finishing `session` UUIDs independently of `isRecording`, so segments already sliced on `audioQueue`
///   with `allowPostStopFlush == false` before «Завершить» are NEVER discarded while awaiting `MainActor` or ASR.
/// - Provides an async bounded drain barrier (`waitForDrain`) before process termination evicts ASR workers.
public final class MeetingTailPipelineTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var registeredSessions = Set<UUID>()
    private var inFlightBySession: [UUID: Int] = [:]

    public init() {}

    public func registerSession(_ session: UUID) {
        lock.lock()
        registeredSessions.insert(session)
        lock.unlock()
    }

    public func unregisterSessionIfIdle(_ session: UUID) {
        lock.lock()
        if (inFlightBySession[session] ?? 0) <= 0 {
            registeredSessions.remove(session)
            inFlightBySession.removeValue(forKey: session)
        }
        lock.unlock()
    }

    /// Acquires an in-flight transcription slot for `session` regardless of whether `isRecording` already turned `false`.
    public func tryBeginSegment(for session: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard registeredSessions.contains(session) else { return false }
        inFlightBySession[session, default: 0] += 1
        return true
    }

    public func finishSegment(for session: UUID) {
        lock.lock()
        let next = max(0, (inFlightBySession[session] ?? 0) - 1)
        if next == 0 {
            inFlightBySession.removeValue(forKey: session)
        } else {
            inFlightBySession[session] = next
        }
        lock.unlock()
    }

    public var totalInFlightCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlightBySession.values.reduce(0, +)
    }

    public func inFlightCount(for session: UUID) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return inFlightBySession[session] ?? 0
    }

    @discardableResult
    public func waitForDrain(timeoutSeconds: Double = 3.5) async -> Bool {
        let deadline = CFAbsoluteTimeGetCurrent() + max(0.05, timeoutSeconds)
        while CFAbsoluteTimeGetCurrent() < deadline {
            if totalInFlightCount == 0 {
                return true
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return totalInFlightCount == 0
    }

    public static func formatASRErrorWarning(startOffsetSeconds: Double, errorDescription: String) -> String {
        let ts = MeetingTimeFormatter.mmss(startOffsetSeconds)
        let cleaned = errorDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{0451}", with: "е")
            .replacingOccurrences(of: "\u{0401}", with: "Е")
            .replacingOccurrences(of: "\u{2014}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")
        let shortErr = cleaned.isEmpty ? "неизвестная ошибка ASR" : String(cleaned.prefix(110))
        return "Сбой распознавания реплики [\(ts)]: \(shortErr)"
    }
}

public enum MeetingBleedGateCalculator {
    /// Caps loudspeaker-to-mic bleed gate at `min(0.018, smoothedSystemRMS * 0.16)` (and `0` on headphones),
    /// ensuring loud remote speakers on Mac built-in speakers never deafen quiet user interruptions
    /// while `MeetingDocument.isAcousticEcho` deduplicates genuine loudspeaker bleed by word alignment.
    public static func micBleedGate(smoothedSystemRMS: Double, isHeadphones: Bool) -> Double {
        if isHeadphones { return 0 }
        guard smoothedSystemRMS > 0.012 else { return 0 }
        return min(0.018, smoothedSystemRMS * 0.16)
    }
}

/// Deterministic `maxWait`-bounded checkpoint debounce calculator for live meetings:
/// Guarantees disk persistence at least once every `maxWaitSeconds` (~8s) even during rapid non-stop dialogue
/// where consecutive utterances arrive faster than the 2s debounce interval.
public struct MeetingCheckpointDebounceState: Equatable, Sendable {
    public let maxWaitSeconds: Double
    public private(set) var firstDirtyMonotonic: Double? = nil

    public init(maxWaitSeconds: Double = 8.0) {
        self.maxWaitSeconds = max(1.0, maxWaitSeconds)
    }

    public enum ScheduleDecision: Equatable, Sendable {
        case flushImmediately
        case sleepNanoseconds(UInt64)
    }

    public mutating func registerMutation(
        requestedDelayNanoseconds: UInt64,
        nowMonotonic: Double
    ) -> ScheduleDecision {
        let first = firstDirtyMonotonic ?? nowMonotonic
        if firstDirtyMonotonic == nil {
            firstDirtyMonotonic = nowMonotonic
        }
        let elapsed = max(0, nowMonotonic - first)
        if elapsed >= maxWaitSeconds {
            firstDirtyMonotonic = nil
            return .flushImmediately
        }
        let remainingSec = max(0, maxWaitSeconds - elapsed)
        let remainingNs = UInt64(remainingSec * 1_000_000_000)
        let boundedNs = min(requestedDelayNanoseconds, remainingNs)
        if boundedNs == 0 {
            firstDirtyMonotonic = nil
            return .flushImmediately
        }
        return .sleepNanoseconds(boundedNs)
    }

    public mutating func markPersisted() {
        firstDirtyMonotonic = nil
    }
}
