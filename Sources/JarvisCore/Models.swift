import Foundation

public enum CaptureKind: String, Codable, CaseIterable, Sendable {
    case note
    case voice
    case image
    case task
    case meeting
}

public enum Provenance: String, Codable, Sendable {
    case local
    case cloud
}

public struct VaultItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var kind: CaptureKind
    public var title: String
    public var body: String
    public var tags: [String]
    public var provenance: Provenance
    public var createdAt: Date
    public var updatedAt: Date
    public var assetRelativePath: String?
    public var imageHash: String?
    public var ocrText: String?
    public var contentHash: String
    public var filePath: String

    public init(
        id: String,
        kind: CaptureKind,
        title: String,
        body: String,
        tags: [String] = [],
        provenance: Provenance = .local,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        assetRelativePath: String? = nil,
        imageHash: String? = nil,
        ocrText: String? = nil,
        contentHash: String = "",
        filePath: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.tags = tags
        self.provenance = provenance
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.assetRelativePath = assetRelativePath
        self.imageHash = imageHash
        self.ocrText = ocrText
        self.contentHash = contentHash
        self.filePath = filePath
    }
}

public struct SearchHit: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let kind: CaptureKind
    public let title: String
    public let snippet: String
    public let tags: [String]
    public let provenance: Provenance
    public let createdAt: Date
    public let assetRelativePath: String?
    public let filePath: String
    public let score: Double
    public let matchSource: String // "fts5", "vector", "hybrid"

    public init(
        id: String,
        kind: CaptureKind,
        title: String,
        snippet: String,
        tags: [String],
        provenance: Provenance,
        createdAt: Date,
        assetRelativePath: String?,
        filePath: String,
        score: Double,
        matchSource: String
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.snippet = snippet
        self.tags = tags
        self.provenance = provenance
        self.createdAt = createdAt
        self.assetRelativePath = assetRelativePath
        self.filePath = filePath
        self.score = score
        self.matchSource = matchSource
    }
}

public struct VaultStats: Codable, Sendable {
    public let totalItems: Int
    public let byKind: [String: Int]
    public let vectorCount: Int
    public let embeddingModel: String
    public let vaultPath: String
    public let indexPath: String
    public let indexBytes: Int64
}

public struct JarvisPaths: Sendable {
    public let vaultRoot: URL
    public let indexDirectory: URL
    public let indexFile: URL

    public init(vaultRoot: URL? = nil, indexDirectory: URL? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let envVault = ProcessInfo.processInfo.environment["BLOCK_VAULT_DIR"]
            ?? ProcessInfo.processInfo.environment["JARVIS_VAULT_DIR"]
        self.vaultRoot = vaultRoot ?? (envVault.map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent("Block", isDirectory: true))

        let envIndex = ProcessInfo.processInfo.environment["BLOCK_INDEX_DIR"]
            ?? ProcessInfo.processInfo.environment["JARVIS_INDEX_DIR"]
        let defaultAppSupport = home
            .appendingPathComponent("Library/Application Support/Block", isDirectory: true)
        self.indexDirectory = indexDirectory ?? (envIndex.map { URL(fileURLWithPath: $0) } ?? defaultAppSupport)
        self.indexFile = self.indexDirectory.appendingPathComponent("index.db")
    }

    public func folder(for kind: CaptureKind) -> URL {
        switch kind {
        case .note: return vaultRoot.appendingPathComponent("notes", isDirectory: true)
        case .voice: return vaultRoot.appendingPathComponent("captures", isDirectory: true)
        case .image: return vaultRoot.appendingPathComponent("captures", isDirectory: true)
        case .task: return vaultRoot.appendingPathComponent("tasks", isDirectory: true)
        case .meeting: return vaultRoot.appendingPathComponent("meetings", isDirectory: true)
        }
    }

    public var assetsDirectory: URL {
        vaultRoot.appendingPathComponent("assets", isDirectory: true)
    }

    public var agentBridgeDirectory: URL {
        indexDirectory.appendingPathComponent("agent_bridge", isDirectory: true)
    }

    public var windowScenesFile: URL {
        indexDirectory.appendingPathComponent("window_scenes.json")
    }
}

public enum ULID {
    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    public static func generate(date: Date = Date()) -> String {
        let ms = UInt64(max(0, date.timeIntervalSince1970 * 1000.0))
        var chars = Array(repeating: Character("0"), count: 26)
        var t = ms
        for i in stride(from: 9, through: 0, by: -1) {
            chars[i] = alphabet[Int(t & 0x1F)]
            t >>= 5
        }
        for i in 10..<26 {
            chars[i] = alphabet[Int.random(in: 0..<32)]
        }
        return String(chars)
    }
}
