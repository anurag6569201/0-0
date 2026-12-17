import Accelerate
import Foundation
import NaturalLanguage
import SQLite3

// MARK: - On-Device Zero-RAM Semantic Embedder (Compatible with mac-pet's Float32 BLOB format)

/// Zero-server on-device sentence embedder backed by Apple's `NLEmbedding.sentenceEmbedding`
/// with a deterministic FNV-1a hashed n-gram fallback and Accelerate `vDSP` cosine similarity.
/// Uses the exact same L2-normalized `Float32` binary layout stored in `mac-pet`'s `memories.embedding` BLOB.
public final class MemorySemanticEmbedder: @unchecked Sendable {
    public static let shared = MemorySemanticEmbedder()

    private let lock = NSLock()
    private var sentenceEmbedding: NLEmbedding?
    private var didAttemptLoad = false
    private var vectorCache: [String: [Float]] = [:]
    private var cacheOrder: [String] = []
    private let maxCacheEntries = 256
    private static let fallbackDimension = 256
    private static let maxCleanCharacters = 3_600

    private static let conceptExpansions: [(pattern: String, addition: String)] = [
        (#"\bide\b"#, "code editor programming"),
        (#"\b(?:cursor|antigravity|xcode|vscode|vs code|zed|neovim|vim|intellij|pycharm)\b"#, "ide code editor programming"),
        (#"\b(?:code editor|coding editor|text editor|editor)\b"#, "ide programming"),
        (#"\b(?:awb|waybill|shiprocket|delhivery|bluedart|dtdc)\b"#, "shipment package delivery tracking order"),
        (#"\b(?:shipment|parcel|package|courier|delivery)\b"#, "order tracking"),
        (#"\b(?:coffee|espresso|latte|cappuccino|chai|tea)\b"#, "hot drink beverage"),
        (#"\b(?:whatsapp|imessage|telegram|slack|discord)\b"#, "chat message contact"),
        (#"\b(?:macbook|imac|mac studio|mac mini|mac pro|workstation)\b"#, "personal computer laptop notebook machine"),
        (#"\b(?:preferred|favorite|favourite)\b"#, "likes prefers uses")
    ]

    private static let compiledExpansions: [(regex: NSRegularExpression, addition: String)] = {
        conceptExpansions.compactMap { entry in
            guard let regex = try? NSRegularExpression(pattern: entry.pattern) else { return nil }
            return (regex, entry.addition)
        }
    }()

    private init() {}

    public func embed(_ rawText: String) -> [Float] {
        let bounded = rawText.count > 16_000 ? String(rawText.prefix(16_000)) : rawText
        let cleanedFull = bounded
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedFull.isEmpty else { return [] }
        let cleaned = cleanedFull.count > Self.maxCleanCharacters
            ? String(cleanedFull.prefix(Self.maxCleanCharacters))
            : cleanedFull

        let cacheKey = cleaned.lowercased()
        if let cached = lock.withLock({ vectorCache[cacheKey] }) {
            return cached
        }

        let enriched = Self.enrichForEmbedding(cleaned)
        return lock.withLock {
            if !didAttemptLoad {
                didAttemptLoad = true
                sentenceEmbedding = NLEmbedding.sentenceEmbedding(for: .english)
            }
            if let emb = sentenceEmbedding,
               let rawVec = emb.vector(for: enriched),
               !rawVec.isEmpty {
                let norm = Self.normalizeL2(rawVec.map { Float($0) })
                if !norm.isEmpty {
                    storeCacheLocked(key: cacheKey, vector: norm)
                    return norm
                }
            }
            let fallback = Self.hashedNGramVector(for: enriched)
            storeCacheLocked(key: cacheKey, vector: fallback)
            return fallback
        }
    }

    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        guard dot.isFinite else { return 0 }
        return max(-1.0, min(1.0, dot))
    }

    public static func encode(_ vector: [Float]) -> Data {
        guard !vector.isEmpty else { return Data() }
        return vector.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    public static func decode(_ data: Data) -> [Float] {
        guard !data.isEmpty, data.count % MemoryLayout<Float>.stride == 0 else { return [] }
        let count = data.count / MemoryLayout<Float>.stride
        var out = [Float](repeating: 0, count: count)
        _ = out.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        return out
    }

    private func storeCacheLocked(key: String, vector: [Float]) {
        if vectorCache[key] == nil {
            cacheOrder.append(key)
        }
        vectorCache[key] = vector
        if cacheOrder.count > maxCacheEntries {
            let overflow = cacheOrder.count - maxCacheEntries
            for oldKey in cacheOrder.prefix(overflow) {
                vectorCache.removeValue(forKey: oldKey)
            }
            cacheOrder.removeFirst(overflow)
        }
    }

    private static func enrichForEmbedding(_ text: String) -> String {
        let low = text.lowercased()
        let nsLow = low as NSString
        let range = NSRange(location: 0, length: nsLow.length)
        var additions: [String] = []
        for entry in compiledExpansions where entry.regex.firstMatch(in: low, range: range) != nil {
            additions.append(entry.addition)
        }
        return additions.isEmpty ? text : text + " " + additions.joined(separator: " ")
    }

    private static func normalizeL2(_ raw: [Float]) -> [Float] {
        guard !raw.isEmpty else { return [] }
        var normSq: Float = 0
        vDSP_dotpr(raw, 1, raw, 1, &normSq, vDSP_Length(raw.count))
        guard normSq > 1e-12, normSq.isFinite else { return [] }
        var invNorm = 1.0 / sqrt(normSq)
        var out = [Float](repeating: 0, count: raw.count)
        vDSP_vsmul(raw, 1, &invNorm, &out, 1, vDSP_Length(raw.count))
        return out
    }

    private static func hashedNGramVector(for text: String) -> [Float] {
        var vec = [Float](repeating: 0, count: fallbackDimension)
        let tokens = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 }
        guard !tokens.isEmpty else { return [] }
        for tok in tokens {
            vec[Int(fnv1a(tok) % UInt64(fallbackDimension))] += 2.0
            let chars = Array(tok)
            if chars.count >= 3 {
                for i in 0...(chars.count - 3) {
                    let gram = String(chars[i..<(i + 3)])
                    vec[Int(fnv1a(gram) % UInt64(fallbackDimension))] += 0.6
                }
            }
        }
        return normalizeL2(vec)
    }

    private static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for b in text.utf8 {
            hash ^= UInt64(b)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }
}

// MARK: - Memory Bridge Data Models (Matching mac-pet's MushroomMemoryStore Schema)

public struct BridgeMemoryEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: Int64
    public let key: String
    public let kind: String
    public let content: String
    public let sourceApp: String
    public let sourceURL: String
    public let entityName: String
    public let importance: Int
    public let confidence: Double
    public let active: Bool
    public let createdAt: Date
    public let updatedAt: Date
    public let accessCount: Int
    public let lastAccessedAt: Date?
    public let supersededBy: String
    public let validUntil: Date?

    public init(
        id: Int64,
        key: String,
        kind: String,
        content: String,
        sourceApp: String = "",
        sourceURL: String = "",
        entityName: String = "",
        importance: Int = 3,
        confidence: Double = 0.9,
        active: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        accessCount: Int = 0,
        lastAccessedAt: Date? = nil,
        supersededBy: String = "",
        validUntil: Date? = nil
    ) {
        self.id = id
        self.key = key
        self.kind = kind
        self.content = content
        self.sourceApp = sourceApp
        self.sourceURL = sourceURL
        self.entityName = entityName
        self.importance = importance
        self.confidence = confidence
        self.active = active
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.accessCount = accessCount
        self.lastAccessedAt = lastAccessedAt
        self.supersededBy = supersededBy
        self.validUntil = validUntil
    }
}

public struct BridgeEntityRecord: Codable, Equatable, Sendable, Identifiable {
    public let id: Int64
    public let kind: String
    public let name: String
    public let aliases: [String]
    public let summary: String
    public let importance: Int
    public let attributes: [String: String]
    public let mentionCount: Int
    public let firstSeen: Date
    public let lastSeen: Date
}

public struct BridgeJournalEntry: Codable, Equatable, Sendable, Identifiable {
    public let id: Int64
    public let category: String
    public let content: String
    public let traitDeltaJSON: String
    public let createdAt: Date
}

public struct BridgeMemoryStats: Codable, Equatable, Sendable {
    public let activeMemories: Int
    public let entities: Int
    public let journalEntries: Int
    public let ftsEnabled: Bool
    public let readOnly: Bool
}

// MARK: - Hybrid SQLite3 WAL + FTS5 + Dense Vector Memory Bridge

/// Thread-safe, low-RAM SQLite3 bridge compatible with `mac-pet`'s `~/.macpet/mushroom_brain.sqlite`.
/// Uses WAL mode with a strict 2 MB page cache cap (`PRAGMA cache_size = -2000`) and hybrid
/// FTS5 BM25 + `vDSP` semantic cosine Reciprocal Rank Fusion (RRF, k = 60).
public final class MemoryBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    public let databasePath: String
    public let isReadOnly: Bool
    private var ftsEnabled = false
    private var journalWriteCount = 0

    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let memorySelectCols = """
        id, key, kind, content, source_app, source_url, entity_name, importance, confidence, active,
        created_at, updated_at, access_count, last_accessed_at, superseded_by, valid_until
        """
    private static let memorySelectColsAliased = """
        m.id, m.key, m.kind, m.content, m.source_app, m.source_url, m.entity_name, m.importance, m.confidence, m.active,
        m.created_at, m.updated_at, m.access_count, m.last_accessed_at, m.superseded_by, m.valid_until
        """

    /// Default path to `mac-pet`'s shared SQLite second brain (honors `MACPET_MEMORY_DB` override).
    public static func defaultDatabasePath() -> String {
        if let env = ProcessInfo.processInfo.environment["MACPET_MEMORY_DB"],
           !env.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return env
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/.macpet/mushroom_brain.sqlite"
    }

    /// Opens the live `~/.macpet/mushroom_brain.sqlite` store (use explicit temp paths in tests!).
    public static func makeDefault(readOnly: Bool = false) -> MemoryBridge {
        MemoryBridge(databasePath: defaultDatabasePath(), createSchemaIfMissing: !readOnly, readOnly: readOnly)
    }

    /// Opens a `mac-pet`-compatible SQLite database at `databasePath`.
    /// When `readOnly` is `true`, opens with `SQLITE_OPEN_READONLY` and never mutates the file.
    public init(
        databasePath: String,
        createSchemaIfMissing: Bool = true,
        readOnly: Bool = false
    ) {
        self.databasePath = databasePath
        self.isReadOnly = readOnly
        if !readOnly {
            let parent = (databasePath as NSString).deletingLastPathComponent
            if !parent.isEmpty {
                try? FileManager.default.createDirectory(atPath: parent, withIntermediateDirectories: true)
            }
        }
        lock.withLock {
            openLocked(createSchemaIfMissing: createSchemaIfMissing && !readOnly)
        }
    }

    deinit {
        lock.withLock {
            if let db {
                sqlite3_close(db)
            }
            self.db = nil
        }
    }

    public var isOpen: Bool {
        lock.withLock { db != nil }
    }

    // MARK: - Open & Schema Compatibility Migration

    private func openLocked(createSchemaIfMissing: Bool) {
        ftsEnabled = false
        var handle: OpaquePointer?
        let flags: Int32 = isReadOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
        guard sqlite3_open_v2(databasePath, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            return
        }
        self.db = handle

        // Concurrency-safe, low-RAM prag matching mac-pet (< 2 MB page cache)
        _ = execLocked("PRAGMA busy_timeout=3000;")
        _ = execLocked("PRAGMA temp_store=MEMORY;")
        _ = execLocked("PRAGMA cache_size=-2000;")

        if isReadOnly {
            ftsEnabled = tableExistsLocked("memories_fts")
            return
        }

        _ = execLocked("PRAGMA journal_mode=WAL;")
        _ = execLocked("PRAGMA synchronous=NORMAL;")

        if createSchemaIfMissing {
            migrateSchemaLocked()
        } else {
            ftsEnabled = tableExistsLocked("memories_fts")
        }
    }

    private func migrateSchemaLocked() {
        // 1. Memories table matching MushroomMemoryStore.swift
        _ = execLocked("""
        CREATE TABLE IF NOT EXISTS memories (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            key TEXT UNIQUE NOT NULL,
            kind TEXT NOT NULL DEFAULT 'fact',
            content TEXT NOT NULL,
            source_app TEXT NOT NULL DEFAULT '',
            source_url TEXT NOT NULL DEFAULT '',
            entity_name TEXT NOT NULL DEFAULT '',
            importance INTEGER NOT NULL DEFAULT 3,
            confidence REAL NOT NULL DEFAULT 0.9,
            active INTEGER NOT NULL DEFAULT 1,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_memories_active_updated ON memories(active, updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_memories_kind ON memories(kind);
        CREATE INDEX IF NOT EXISTS idx_memories_entity ON memories(entity_name);
        """)

        // Idempotent column migrations matching mac-pet
        addColumnIfMissingLocked(table: "memories", column: "embedding", definition: "BLOB")
        addColumnIfMissingLocked(table: "memories", column: "access_count", definition: "INTEGER NOT NULL DEFAULT 0")
        addColumnIfMissingLocked(table: "memories", column: "last_accessed_at", definition: "REAL")
        addColumnIfMissingLocked(table: "memories", column: "superseded_by", definition: "TEXT NOT NULL DEFAULT ''")
        addColumnIfMissingLocked(table: "memories", column: "valid_until", definition: "REAL")

        // FTS5 virtual table + sync triggers matching mac-pet
        if execLocked("""
            CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(
                key, kind, content, entity_name, source_app,
                content='memories', content_rowid='id'
            );
            CREATE TRIGGER IF NOT EXISTS memories_ai AFTER INSERT ON memories BEGIN
                INSERT INTO memories_fts(rowid, key, kind, content, entity_name, source_app)
                VALUES (new.id, new.key, new.kind, new.content, new.entity_name, new.source_app);
            END;
            CREATE TRIGGER IF NOT EXISTS memories_ad AFTER DELETE ON memories BEGIN
                INSERT INTO memories_fts(memories_fts, rowid, key, kind, content, entity_name, source_app)
                VALUES ('delete', old.id, old.key, old.kind, old.content, old.entity_name, old.source_app);
            END;
            DROP TRIGGER IF EXISTS memories_au;
            CREATE TRIGGER memories_au AFTER UPDATE OF key, kind, content, entity_name, source_app ON memories BEGIN
                INSERT INTO memories_fts(memories_fts, rowid, key, kind, content, entity_name, source_app)
                VALUES ('delete', old.id, old.key, old.kind, old.content, old.entity_name, old.source_app);
                INSERT INTO memories_fts(rowid, key, kind, content, entity_name, source_app)
                VALUES (new.id, new.key, new.kind, new.content, new.entity_name, new.source_app);
            END;
            """) {
            ftsEnabled = true
        }

        // 2. Entities table matching MushroomMemoryStore.swift
        _ = execLocked("""
        CREATE TABLE IF NOT EXISTS entities (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            kind TEXT NOT NULL,
            name TEXT NOT NULL,
            name_lower TEXT NOT NULL,
            aliases_json TEXT NOT NULL DEFAULT '[]',
            summary TEXT NOT NULL DEFAULT '',
            importance INTEGER NOT NULL DEFAULT 3,
            attributes_json TEXT NOT NULL DEFAULT '{}',
            mention_count INTEGER NOT NULL DEFAULT 1,
            first_seen REAL NOT NULL,
            last_seen REAL NOT NULL,
            UNIQUE(kind, name_lower)
        );
        CREATE INDEX IF NOT EXISTS idx_entities_last_seen ON entities(last_seen DESC);
        """)

        // 3. Self-evolution journal table matching MushroomMemoryStore.swift
        _ = execLocked("""
        CREATE TABLE IF NOT EXISTS self_journal (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            category TEXT NOT NULL,
            content TEXT NOT NULL,
            trait_delta_json TEXT NOT NULL DEFAULT '{}',
            created_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_self_journal_created ON self_journal(created_at DESC);
        """)
    }

    // MARK: - Memories Write & Hybrid Recall

    /// Safely upserts a memory into the `memories` table with semantic deduplication & Float32 embedding storage.
    @discardableResult
    public func remember(
        key: String,
        content: String,
        kind: String = "fact",
        sourceApp: String = "MacCharacter",
        sourceURL: String = "",
        entityName: String = "",
        importance: Int = 3,
        confidence: Double = 0.9,
        deduplicate: Bool = true,
        validUntil: Date? = nil
    ) -> Bool {
        guard !isReadOnly else { return false }
        let normKey = key.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let normKind = kind.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanEntity = entityName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normKey.isEmpty, !cleanContent.isEmpty else { return false }

        var clampedImp = max(1, min(5, importance))
        var clampedConf = max(0.0, min(1.0, confidence))
        let now = Date().timeIntervalSince1970

        let isInternal = normKey.hasPrefix("mushroom:self_")
            || normKey.hasPrefix("notif:")
            || normKey.hasPrefix("order:")
        let embedText = cleanEntity.isEmpty ? cleanContent : "\(cleanEntity): \(cleanContent)"
        let newVec = isInternal ? [] : MemorySemanticEmbedder.shared.embed(embedText)
        let embData = MemorySemanticEmbedder.encode(newVec)

        return lock.withLock {
            guard let db else { return false }
            var carriedAccessCount = 0

            if deduplicate && !isInternal && !newVec.isEmpty {
                let normContent = cleanContent.lowercased()
                let candSQL = """
                SELECT id, key, content, entity_name, importance, confidence, access_count, embedding
                FROM memories
                WHERE active = 1 AND key != ? AND kind = ? AND key NOT GLOB 'mushroom:self_*'
                ORDER BY updated_at DESC LIMIT 150;
                """
                var cstmt: OpaquePointer?
                var dupKeys: [(key: String, importance: Int, confidence: Double, accessCount: Int)] = []
                if sqlite3_prepare_v2(db, candSQL, -1, &cstmt, nil) == SQLITE_OK, let cstmt {
                    defer { sqlite3_finalize(cstmt) }
                    bindText(cstmt, 1, normKey)
                    bindText(cstmt, 2, normKind)
                    while sqlite3_step(cstmt) == SQLITE_ROW {
                        let candKey = colText(cstmt, 1)
                        let candContent = colText(cstmt, 2)
                        let candEntity = colText(cstmt, 3)
                        if !cleanEntity.isEmpty && !candEntity.isEmpty
                            && cleanEntity.caseInsensitiveCompare(candEntity) != .orderedSame {
                            continue
                        }
                        let exactDup = candContent.lowercased() == normContent
                        var sim: Float = exactDup ? 1.0 : 0.0
                        if !exactDup {
                            let candVec = readBlobVector(cstmt, 7)
                            let resolved = candVec.isEmpty
                                ? MemorySemanticEmbedder.shared.embed(candEntity.isEmpty ? candContent : "\(candEntity): \(candContent)")
                                : candVec
                            sim = MemorySemanticEmbedder.cosineSimilarity(newVec, resolved)
                        }
                        if sim >= 0.88 {
                            dupKeys.append((
                                key: candKey,
                                importance: Int(sqlite3_column_int(cstmt, 4)),
                                confidence: sqlite3_column_double(cstmt, 5),
                                accessCount: Int(sqlite3_column_int(cstmt, 6))
                            ))
                        }
                    }
                }
                for dup in dupKeys {
                    clampedImp = max(clampedImp, dup.importance)
                    clampedConf = min(1.0, max(clampedConf, dup.confidence) + 0.03)
                    carriedAccessCount += dup.accessCount
                    let supSQL = "UPDATE memories SET active = 0, superseded_by = ?, updated_at = ? WHERE key = ? AND active = 1;"
                    var sstmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, supSQL, -1, &sstmt, nil) == SQLITE_OK, let sstmt {
                        defer { sqlite3_finalize(sstmt) }
                        bindText(sstmt, 1, normKey)
                        sqlite3_bind_double(sstmt, 2, now)
                        bindText(sstmt, 3, dup.key)
                        _ = sqlite3_step(sstmt)
                    }
                }
            }

            let sql = """
            INSERT INTO memories (
                key, kind, content, source_app, source_url, entity_name, importance, confidence,
                active, created_at, updated_at, embedding, access_count, superseded_by, valid_until
            )
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?, ?, ?, '', ?)
            ON CONFLICT(key) DO UPDATE SET
                kind = excluded.kind,
                content = excluded.content,
                source_app = CASE WHEN excluded.source_app != '' THEN excluded.source_app ELSE memories.source_app END,
                source_url = CASE WHEN excluded.source_url != '' THEN excluded.source_url ELSE memories.source_url END,
                entity_name = CASE WHEN excluded.entity_name != '' THEN excluded.entity_name ELSE memories.entity_name END,
                importance = MAX(memories.importance, excluded.importance),
                confidence = excluded.confidence,
                active = 1,
                updated_at = excluded.updated_at,
                embedding = excluded.embedding,
                access_count = MAX(memories.access_count, excluded.access_count),
                superseded_by = '',
                valid_until = excluded.valid_until;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, normKey)
            bindText(stmt, 2, normKind)
            bindText(stmt, 3, cleanContent)
            bindText(stmt, 4, sourceApp)
            bindText(stmt, 5, sourceURL)
            bindText(stmt, 6, cleanEntity)
            sqlite3_bind_int(stmt, 7, Int32(clampedImp))
            sqlite3_bind_double(stmt, 8, clampedConf)
            sqlite3_bind_double(stmt, 9, now)
            sqlite3_bind_double(stmt, 10, now)
            bindBlob(stmt, 11, embData)
            sqlite3_bind_int(stmt, 12, Int32(carriedAccessCount))
            if let validUntil {
                sqlite3_bind_double(stmt, 13, validUntil.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(stmt, 13)
            }
            return sqlite3_step(stmt) == SQLITE_DONE
        }
    }

    /// Fetches a single memory by exact key.
    public func memory(forKey key: String) -> BridgeMemoryEntry? {
        let normKey = key.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normKey.isEmpty else { return nil }
        return lock.withLock {
            guard let db else { return nil }
            let sql = "SELECT \(Self.memorySelectCols) FROM memories WHERE key = ? LIMIT 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, normKey)
            return sqlite3_step(stmt) == SQLITE_ROW ? readMemoryRow(stmt) : nil
        }
    }

    /// Soft-deactivates a memory by key (`active = 0`).
    @discardableResult
    public func deactivateMemory(key: String) -> Bool {
        guard !isReadOnly else { return false }
        let normKey = key.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normKey.isEmpty else { return false }
        let now = Date().timeIntervalSince1970
        return lock.withLock {
            guard let db else { return false }
            let sql = "UPDATE memories SET active = 0, updated_at = ? WHERE key = ? AND active = 1;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, now)
            bindText(stmt, 2, normKey)
            guard sqlite3_step(stmt) == SQLITE_DONE else { return false }
            return sqlite3_changes(db) > 0
        }
    }

    /// Hybrid FTS5 BM25 + dense vector cosine Reciprocal Rank Fusion recall matching `mac-pet`.
    public func searchMemories(
        query: String = "",
        kind: String = "",
        activeOnly: Bool = true,
        limit: Int = 12,
        includeExpired: Bool = false
    ) -> [BridgeMemoryEntry] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let normKind = kind.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, min(100, limit))
        let now = Date().timeIntervalSince1970
        let queryVec: [Float] = trimmed.isEmpty ? [] : MemorySemanticEmbedder.shared.embed(trimmed)

        return lock.withLock {
            guard let db else { return [] }

            if trimmed.isEmpty {
                var sql = "SELECT \(Self.memorySelectCols) FROM memories WHERE key NOT GLOB 'mushroom:self_*'"
                if activeOnly { sql += " AND active = 1" }
                if !includeExpired { sql += " AND (valid_until IS NULL OR valid_until > ?)" }
                if !normKind.isEmpty { sql += " AND kind = ?" }
                sql += " ORDER BY updated_at DESC, importance DESC LIMIT ?;"

                var stmt: OpaquePointer?
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
                defer { sqlite3_finalize(stmt) }
                var idx: Int32 = 1
                if !includeExpired { sqlite3_bind_double(stmt, idx, now); idx += 1 }
                if !normKind.isEmpty { bindText(stmt, idx, normKind); idx += 1 }
                sqlite3_bind_int(stmt, idx, Int32(safeLimit))
                return collectMemoryRows(stmt)
            }

            let candidatePoolLimit = max(40, safeLimit * 3)
            var lexicalRows: [BridgeMemoryEntry] = []

            if ftsEnabled, let ftsExpr = Self.buildSafeFTSQuery(from: trimmed) {
                var sql = """
                SELECT \(Self.memorySelectColsAliased)
                FROM memories m
                JOIN memories_fts f ON f.rowid = m.id
                WHERE memories_fts MATCH ? AND m.key NOT GLOB 'mushroom:self_*'
                """
                if activeOnly { sql += " AND m.active = 1" }
                if !includeExpired { sql += " AND (m.valid_until IS NULL OR m.valid_until > ?)" }
                if !normKind.isEmpty { sql += " AND m.kind = ?" }
                sql += " ORDER BY bm25(memories_fts) ASC, m.importance DESC, m.updated_at DESC LIMIT ?;"

                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    var idx: Int32 = 1
                    bindText(stmt, idx, ftsExpr); idx += 1
                    if !includeExpired { sqlite3_bind_double(stmt, idx, now); idx += 1 }
                    if !normKind.isEmpty { bindText(stmt, idx, normKind); idx += 1 }
                    sqlite3_bind_int(stmt, idx, Int32(candidatePoolLimit))
                    lexicalRows = collectMemoryRows(stmt)
                }
            }

            if lexicalRows.isEmpty {
                let pattern = "%\(Self.escapeLikePattern(trimmed.lowercased()))%"
                var sql = """
                SELECT \(Self.memorySelectCols)
                FROM memories
                WHERE key NOT GLOB 'mushroom:self_*'
                  AND (LOWER(key) LIKE ? ESCAPE '\\' OR LOWER(content) LIKE ? ESCAPE '\\' OR LOWER(entity_name) LIKE ? ESCAPE '\\' OR LOWER(source_app) LIKE ? ESCAPE '\\')
                """
                if activeOnly { sql += " AND active = 1" }
                if !includeExpired { sql += " AND (valid_until IS NULL OR valid_until > ?)" }
                if !normKind.isEmpty { sql += " AND kind = ?" }
                sql += " ORDER BY importance DESC, updated_at DESC LIMIT ?;"

                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    bindText(stmt, 1, pattern)
                    bindText(stmt, 2, pattern)
                    bindText(stmt, 3, pattern)
                    bindText(stmt, 4, pattern)
                    var idx: Int32 = 5
                    if !includeExpired { sqlite3_bind_double(stmt, idx, now); idx += 1 }
                    if !normKind.isEmpty { bindText(stmt, idx, normKind); idx += 1 }
                    sqlite3_bind_int(stmt, idx, Int32(candidatePoolLimit))
                    lexicalRows = collectMemoryRows(stmt)
                }
            }

            var lexicalRankByID: [Int64: Int] = [:]
            var entriesByID: [Int64: BridgeMemoryEntry] = [:]
            for (idx, row) in lexicalRows.enumerated() {
                lexicalRankByID[row.id] = idx + 1
                entriesByID[row.id] = row
            }

            // Dense semantic vector scan over stored (or lazily computed) embeddings
            var semanticScored: [(entry: BridgeMemoryEntry, cosine: Float)] = []
            if !queryVec.isEmpty {
                var vecSQL = """
                SELECT \(Self.memorySelectCols), embedding
                FROM memories
                WHERE key NOT GLOB 'mushroom:self_*'
                """
                if activeOnly { vecSQL += " AND active = 1" }
                if !includeExpired { vecSQL += " AND (valid_until IS NULL OR valid_until > ?)" }
                if !normKind.isEmpty { vecSQL += " AND kind = ?" }
                vecSQL += " ORDER BY updated_at DESC LIMIT 400;"

                var vstmt: OpaquePointer?
                if sqlite3_prepare_v2(db, vecSQL, -1, &vstmt, nil) == SQLITE_OK, let vstmt {
                    defer { sqlite3_finalize(vstmt) }
                    var idx: Int32 = 1
                    if !includeExpired { sqlite3_bind_double(vstmt, idx, now); idx += 1 }
                    if !normKind.isEmpty { bindText(vstmt, idx, normKind); idx += 1 }
                    while sqlite3_step(vstmt) == SQLITE_ROW {
                        let entry = readMemoryRow(vstmt)
                        var vec = readBlobVector(vstmt, 16)
                        if vec.isEmpty {
                            let txt = entry.entityName.isEmpty ? entry.content : "\(entry.entityName): \(entry.content)"
                            vec = MemorySemanticEmbedder.shared.embed(txt)
                        }
                        let cos = MemorySemanticEmbedder.cosineSimilarity(queryVec, vec)
                        let hasLexicalHit = lexicalRankByID[entry.id] != nil
                        if cos >= 0.42 || (hasLexicalHit && cos >= 0.25) {
                            semanticScored.append((entry, cos))
                            entriesByID[entry.id] = entry
                        }
                    }
                }
            }

            semanticScored.sort { a, b in
                if a.cosine != b.cosine { return a.cosine > b.cosine }
                return a.entry.importance > b.entry.importance
            }
            var semanticRankByID: [Int64: Int] = [:]
            var semanticCosByID: [Int64: Double] = [:]
            for (idx, item) in semanticScored.enumerated() {
                semanticRankByID[item.entry.id] = idx + 1
                semanticCosByID[item.entry.id] = Double(item.cosine)
            }

            // Reciprocal Rank Fusion (k = 60) weighted by importance, confidence, recency & access count
            let rrfK = 60.0
            var fused: [(entry: BridgeMemoryEntry, score: Double)] = []
            fused.reserveCapacity(entriesByID.count)
            for (id, entry) in entriesByID {
                var rrf = 0.0
                if let lRank = lexicalRankByID[id] {
                    rrf += 1.0 / (rrfK + Double(lRank))
                }
                if let sRank = semanticRankByID[id] {
                    let cos = semanticCosByID[id] ?? 0.0
                    let cosBoost = 0.9 + 0.4 * max(0.0, cos)
                    rrf += cosBoost / (rrfK + Double(sRank))
                }
                guard rrf > 0 else { continue }
                let importanceWeight = 0.85 + 0.075 * Double(max(1, min(5, entry.importance)))
                let confidenceWeight = max(0.35, min(1.0, entry.confidence))
                let ageDays = max(0.0, (now - entry.updatedAt.timeIntervalSince1970) / 86_400.0)
                let recencyWeight = 0.72 + 0.28 * exp(-0.01 * ageDays)
                let accessWeight = 1.0 + min(0.20, log1p(Double(max(0, entry.accessCount))) * 0.05)
                fused.append((entry, rrf * importanceWeight * confidenceWeight * recencyWeight * accessWeight))
            }

            fused.sort { a, b in
                if abs(a.score - b.score) > 1e-9 { return a.score > b.score }
                if a.entry.importance != b.entry.importance { return a.entry.importance > b.entry.importance }
                return a.entry.updatedAt > b.entry.updatedAt
            }

            let topResults = Array(fused.prefix(safeLimit).map(\.entry))

            if !isReadOnly && !topResults.isEmpty {
                let placeholders = Array(repeating: "?", count: topResults.count).joined(separator: ",")
                let touchSQL = "UPDATE memories SET access_count = access_count + 1, last_accessed_at = ? WHERE id IN (\(placeholders));"
                var tstmt: OpaquePointer?
                if sqlite3_prepare_v2(db, touchSQL, -1, &tstmt, nil) == SQLITE_OK, let tstmt {
                    defer { sqlite3_finalize(tstmt) }
                    sqlite3_bind_double(tstmt, 1, now)
                    for (idx, item) in topResults.enumerated() {
                        sqlite3_bind_int64(tstmt, Int32(idx + 2), item.id)
                    }
                    _ = sqlite3_step(tstmt)
                }
            }

            return topResults
        }
    }

    // MARK: - Entities Knowledge Graph

    @discardableResult
    public func upsertEntity(
        kind: String,
        name: String,
        aliases: [String] = [],
        summary: String = "",
        importance: Int = 3,
        attributes: [String: String] = [:]
    ) -> Bool {
        guard !isReadOnly else { return false }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return false }
        let normKind = kind.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let nameLower = cleanName.lowercased()
        let now = Date().timeIntervalSince1970

        return lock.withLock {
            guard let db else { return false }
            var mergedAliases = Set(aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            var mergedAttrs = attributes
            var existingSummary = ""

            let selectSQL = "SELECT aliases_json, summary, attributes_json FROM entities WHERE kind = ? AND name_lower = ? LIMIT 1;"
            var sel: OpaquePointer?
            if sqlite3_prepare_v2(db, selectSQL, -1, &sel, nil) == SQLITE_OK, let sel {
                defer { sqlite3_finalize(sel) }
                bindText(sel, 1, normKind)
                bindText(sel, 2, nameLower)
                if sqlite3_step(sel) == SQLITE_ROW {
                    mergedAliases.formUnion(decodeStringArray(colText(sel, 0)))
                    existingSummary = colText(sel, 1)
                    let oldAttrs = decodeStringDict(colText(sel, 2))
                    for (k, v) in oldAttrs where mergedAttrs[k] == nil {
                        mergedAttrs[k] = v
                    }
                }
            }

            let finalSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? existingSummary : summary
            let sql = """
            INSERT INTO entities (kind, name, name_lower, aliases_json, summary, importance, attributes_json, mention_count, first_seen, last_seen)
            VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?, ?)
            ON CONFLICT(kind, name_lower) DO UPDATE SET
                name = excluded.name,
                aliases_json = excluded.aliases_json,
                summary = excluded.summary,
                importance = MAX(entities.importance, excluded.importance),
                attributes_json = excluded.attributes_json,
                mention_count = entities.mention_count + 1,
                last_seen = excluded.last_seen;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, normKind)
            bindText(stmt, 2, cleanName)
            bindText(stmt, 3, nameLower)
            bindText(stmt, 4, encodeJSON(Array(mergedAliases).sorted()))
            bindText(stmt, 5, finalSummary)
            sqlite3_bind_int(stmt, 6, Int32(max(1, min(5, importance))))
            bindText(stmt, 7, encodeJSON(mergedAttrs))
            sqlite3_bind_double(stmt, 8, now)
            sqlite3_bind_double(stmt, 9, now)
            return sqlite3_step(stmt) == SQLITE_DONE
        }
    }

    public func listEntities(kind: String = "", limit: Int = 50) -> [BridgeEntityRecord] {
        let normKind = kind.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, min(200, limit))
        return lock.withLock {
            guard let db else { return [] }
            var sql = """
            SELECT id, kind, name, aliases_json, summary, importance, attributes_json, mention_count, first_seen, last_seen
            FROM entities
            """
            if !normKind.isEmpty { sql += " WHERE kind = ?" }
            sql += " ORDER BY importance DESC, mention_count DESC, last_seen DESC LIMIT ?;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            if !normKind.isEmpty { bindText(stmt, idx, normKind); idx += 1 }
            sqlite3_bind_int(stmt, idx, Int32(safeLimit))

            var out: [BridgeEntityRecord] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(BridgeEntityRecord(
                    id: sqlite3_column_int64(stmt, 0),
                    kind: colText(stmt, 1),
                    name: colText(stmt, 2),
                    aliases: decodeStringArray(colText(stmt, 3)),
                    summary: colText(stmt, 4),
                    importance: Int(sqlite3_column_int(stmt, 5)),
                    attributes: decodeStringDict(colText(stmt, 6)),
                    mentionCount: Int(sqlite3_column_int(stmt, 7)),
                    firstSeen: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
                    lastSeen: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
                ))
            }
            return out
        }
    }

    public func resolveEntity(nameOrAlias query: String, kind: String? = nil) -> BridgeEntityRecord? {
        let needle = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let candidates = listEntities(kind: kind ?? "", limit: 120)
        if let exact = candidates.first(where: { $0.name.lowercased() == needle }) { return exact }
        if let aliasExact = candidates.first(where: { $0.aliases.contains { $0.lowercased() == needle } }) { return aliasExact }
        return candidates.first {
            $0.name.lowercased().contains(needle) || $0.aliases.contains { $0.lowercased().contains(needle) }
        }
    }

    // MARK: - Self-Evolution Journal

    @discardableResult
    public func appendJournalEntry(category: String, content: String, traitDeltaJSON: String = "{}") -> Bool {
        guard !isReadOnly else { return false }
        let clean = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        let now = Date().timeIntervalSince1970
        return lock.withLock {
            guard let db else { return false }
            let sql = "INSERT INTO self_journal (category, content, trait_delta_json, created_at) VALUES (?, ?, ?, ?);"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, category.lowercased())
            bindText(stmt, 2, String(clean.prefix(500)))
            bindText(stmt, 3, traitDeltaJSON)
            sqlite3_bind_double(stmt, 4, now)
            let ok = sqlite3_step(stmt) == SQLITE_DONE
            if ok {
                journalWriteCount += 1
                if journalWriteCount % 20 == 0 {
                    _ = execLocked("DELETE FROM self_journal WHERE id NOT IN (SELECT id FROM self_journal ORDER BY id DESC LIMIT 300);")
                }
            }
            return ok
        }
    }

    public func recentJournalEntries(category: String = "", limit: Int = 10) -> [BridgeJournalEntry] {
        let normCat = category.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let safeLimit = max(1, min(100, limit))
        return lock.withLock {
            guard let db else { return [] }
            var sql = "SELECT id, category, content, trait_delta_json, created_at FROM self_journal"
            if !normCat.isEmpty { sql += " WHERE category = ?" }
            sql += " ORDER BY id DESC LIMIT ?;"

            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }
            var idx: Int32 = 1
            if !normCat.isEmpty { bindText(stmt, idx, normCat); idx += 1 }
            sqlite3_bind_int(stmt, idx, Int32(safeLimit))

            var out: [BridgeJournalEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                out.append(BridgeJournalEntry(
                    id: sqlite3_column_int64(stmt, 0),
                    category: colText(stmt, 1),
                    content: colText(stmt, 2),
                    traitDeltaJSON: colText(stmt, 3),
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
                ))
            }
            return out
        }
    }

    // MARK: - Compact Prompt Recall Block for Holo-3.1-4B (< 2 ms)

    /// Builds a tight, token-budgeted recall block combining top matching memories, resolved entities,
    /// and (when present in the DB and relevant) active tracked orders.
    public func buildCompactRecallBlock(for query: String, maxChars: Int = 900) -> String {
        var sections: [String] = []

        let matched = searchMemories(query: query, activeOnly: true, limit: 6)
            .filter { !$0.key.hasPrefix("mushroom:self_") }
        if !matched.isEmpty {
            let lines = matched.map { "[\($0.kind)] \($0.key): \($0.content)" }
            sections.append(lines.joined(separator: "\n"))
        }

        let qTokens = Set(Self.extractSearchTokens(from: query))
        if !qTokens.isEmpty {
            let entities = listEntities(limit: 40).filter { ent in
                let nameLow = ent.name.lowercased()
                if qTokens.contains(where: { nameLow.contains($0) }) { return true }
                return ent.aliases.contains { alias in
                    let al = alias.lowercased()
                    return qTokens.contains(where: { al.contains($0) })
                }
            }
            if !entities.isEmpty {
                let entLines = entities.prefix(4).map { ent -> String in
                    let aliasNote = ent.aliases.isEmpty ? "" : " (aka \(ent.aliases.joined(separator: ", ")))"
                    let sumNote = ent.summary.isEmpty ? "" : " — \(ent.summary)"
                    return "[entity:\(ent.kind)] \(ent.name)\(aliasNote)\(sumNote)"
                }
                sections.append(entLines.joined(separator: "\n"))
            }
        }

        let lower = query.lowercased()
        let orderHints = ["order", "track", "package", "parcel", "shipment", "delivery", "awb", "courier"]
        if orderHints.contains(where: { lower.contains($0) }) {
            let orderLines = readActiveOrderSummaries(limit: 4)
            if !orderLines.isEmpty {
                sections.append(orderLines.joined(separator: "\n"))
            }
        }

        let joined = sections.joined(separator: "\n")
        if joined.count <= maxChars { return joined }
        return String(joined.prefix(maxChars)) + "…"
    }

    public func stats() -> BridgeMemoryStats {
        let now = Date().timeIntervalSince1970
        return lock.withLock {
            var activeCount = 0
            if let db {
                let sql = """
                SELECT COUNT(*) FROM memories
                WHERE active = 1
                  AND key NOT GLOB 'mushroom:self_*'
                  AND (valid_until IS NULL OR valid_until > ?);
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                    defer { sqlite3_finalize(stmt) }
                    sqlite3_bind_double(stmt, 1, now)
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        activeCount = Int(sqlite3_column_int(stmt, 0))
                    }
                }
            }
            return BridgeMemoryStats(
                activeMemories: activeCount,
                entities: countRowsLocked("SELECT COUNT(*) FROM entities;"),
                journalEntries: countRowsLocked("SELECT COUNT(*) FROM self_journal;"),
                ftsEnabled: ftsEnabled,
                readOnly: isReadOnly
            )
        }
    }

    public func checkpointWAL() {
        guard !isReadOnly else { return }
        lock.withLock {
            _ = execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    // MARK: - Private SQLite Helpers

    private func readActiveOrderSummaries(limit: Int) -> [String] {
        lock.withLock {
            guard let db, tableExistsLocked("tracked_orders") else { return [] }
            let sql = """
            SELECT vendor, product_name, tracking_id, status, last_location
            FROM tracked_orders WHERE active = 1 ORDER BY updated_at DESC LIMIT ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(max(1, min(20, limit))))
            var out: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let vendor = colText(stmt, 0)
                let product = colText(stmt, 1)
                let tracking = colText(stmt, 2)
                let status = colText(stmt, 3)
                let loc = colText(stmt, 4)
                let awb = tracking.isEmpty ? "" : " AWB:\(tracking)"
                let locStr = loc.isEmpty ? "" : " @ \(loc)"
                out.append("[order] \(product) from \(vendor)\(awb) — \(status)\(locStr)")
            }
            return out
        }
    }

    private func tableExistsLocked(_ name: String) -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM sqlite_master WHERE type IN ('table', 'view') AND name = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, name)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func addColumnIfMissingLocked(table: String, column: String, definition: String) {
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        var exists = false
        while sqlite3_step(stmt) == SQLITE_ROW {
            if colText(stmt, 1).caseInsensitiveCompare(column) == .orderedSame {
                exists = true
                break
            }
        }
        sqlite3_finalize(stmt)
        if !exists {
            _ = execLocked("ALTER TABLE \(table) ADD COLUMN \(column) \(definition);")
        }
    }

    private func countRowsLocked(_ sql: String) -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    @discardableResult
    private func execLocked(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func collectMemoryRows(_ stmt: OpaquePointer) -> [BridgeMemoryEntry] {
        var rows: [BridgeMemoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readMemoryRow(stmt))
        }
        return rows
    }

    private func readMemoryRow(_ stmt: OpaquePointer) -> BridgeMemoryEntry {
        let lastAcc: Date? = sqlite3_column_type(stmt, 13) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 13))
        let validUntil: Date? = sqlite3_column_type(stmt, 15) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 15))
        return BridgeMemoryEntry(
            id: sqlite3_column_int64(stmt, 0),
            key: colText(stmt, 1),
            kind: colText(stmt, 2),
            content: colText(stmt, 3),
            sourceApp: colText(stmt, 4),
            sourceURL: colText(stmt, 5),
            entityName: colText(stmt, 6),
            importance: Int(sqlite3_column_int(stmt, 7)),
            confidence: sqlite3_column_double(stmt, 8),
            active: sqlite3_column_int(stmt, 9) != 0,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 10)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
            accessCount: Int(sqlite3_column_int(stmt, 12)),
            lastAccessedAt: lastAcc,
            supersededBy: colText(stmt, 14),
            validUntil: validUntil
        )
    }

    private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, Self.sqliteTransient)
    }

    private func bindBlob(_ stmt: OpaquePointer, _ idx: Int32, _ data: Data) {
        if data.isEmpty {
            sqlite3_bind_null(stmt, idx)
        } else {
            data.withUnsafeBytes { raw in
                _ = sqlite3_bind_blob(stmt, idx, raw.baseAddress, Int32(data.count), Self.sqliteTransient)
            }
        }
    }

    private func colText(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        guard let cstr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: cstr)
    }

    private func readBlobVector(_ stmt: OpaquePointer, _ idx: Int32) -> [Float] {
        guard sqlite3_column_type(stmt, idx) == SQLITE_BLOB,
              let ptr = sqlite3_column_blob(stmt, idx) else { return [] }
        let len = Int(sqlite3_column_bytes(stmt, idx))
        guard len > 0 else { return [] }
        return MemorySemanticEmbedder.decode(Data(bytes: ptr, count: len))
    }

    private func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    private func decodeStringArray(_ raw: String) -> [String] {
        guard let data = raw.data(using: .utf8),
              let arr = try? JSONDecoder().decode([String].self, from: data) else { return [] }
        return arr
    }

    private func decodeStringDict(_ raw: String) -> [String: String] {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "that", "this", "from", "what", "when", "where",
        "have", "has", "was", "were", "are", "you", "your", "about", "into", "onto",
        "can", "could", "would", "should", "please", "just", "like", "there", "here"
    ]

    public static func extractSearchTokens(from query: String) -> [String] {
        query.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }

    public static func buildSafeFTSQuery(from query: String) -> String? {
        let tokens = extractSearchTokens(from: query)
        let selected = tokens.isEmpty
            ? query.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 }
            : tokens
        guard !selected.isEmpty else { return nil }
        return selected.prefix(8).map { "\"\($0)\"*" }.joined(separator: " OR ")
    }

    private static func escapeLikePattern(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
