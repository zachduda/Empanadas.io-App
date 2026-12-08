import Foundation
import SQLite3

/// Encrypted messages as this device opened them, so they can be searched: the site can't read them, so it can't search them (the site's docs/MESSAGES.md, Search). Filled as AccountAPI opens messages and by walking an encrypted conversation back (MessageSearchModel). One SQLite file per account beside MessageCache's, readable only while unlocked, emptied at sign-out. Plain-text messages are left to the site's search.
@MainActor
enum MessageSearchIndex {
    static let limit = 100_000
    nonisolated static let maxTerms = 6
    nonisolated static let maxLength = 100

    struct Hit: Equatable {
        let id: Int
        let player: String
        let text: String
        let sent: Date?
        let fromMe: Bool
    }

    struct Found: Equatable {
        var hits: [Hit] = []
        var unsearchable = 0
    }

    struct Person: Equatable {
        let username: String
        let pfp: String?
    }

    /// Bumped by clear(), at sign-out: a walk started before then stops.
    private(set) static var generation = 0
    private static var db: OpaquePointer?
    private static var openFor: String?
    private static var added = 0

    // Apple's SQLITE_OPEN_FILEPROTECTION_COMPLETE: readable only while unlocked.
    private static let completeProtection: Int32 = 0x0010_0000
    private static var transient: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }

    /// As the site's collation compares: no case, no accents.
    nonisolated static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// As the site splits them: folded, without repeats, at most maxTerms.
    nonisolated static func terms(_ text: String) -> [String]? {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q.unicodeScalars.count <= maxLength else { return nil }
        var out: [String] = []
        for word in q.split(whereSeparator: \.isWhitespace) {
            let folded = fold(String(word))
            if !folded.isEmpty && !out.contains(folded) { out.append(folded) }
        }
        return out.isEmpty ? nil : Array(out.prefix(maxTerms))
    }

    static func file(for owner: String) -> URL {
        MessageCache.root.appending(path: owner + "/search.sqlite", directoryHint: .notDirectory)
    }

    private static func handle() -> OpaquePointer? {
        guard let owner = MessageStore.owner else { return nil }
        if openFor == owner, let db { return db }
        close()
        let url = file(for: owner)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | completeProtection
        guard sqlite3_open_v2(url.path(percentEncoded: false), &opened, flags, nil) == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            return nil
        }
        let schema = """
            PRAGMA journal_mode = DELETE;
            CREATE TABLE IF NOT EXISTS found (id INTEGER PRIMARY KEY, player TEXT NOT NULL, text TEXT NOT NULL,
                folded TEXT NOT NULL, sent REAL, from_me INTEGER NOT NULL);
            CREATE INDEX IF NOT EXISTS found_player ON found (player, id);
            CREATE TABLE IF NOT EXISTS unreadable (id INTEGER PRIMARY KEY, player TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS people (player TEXT PRIMARY KEY, username TEXT NOT NULL, pfp TEXT);
            CREATE TABLE IF NOT EXISTS walked (player TEXT PRIMARY KEY, before INTEGER, done INTEGER NOT NULL DEFAULT 0);
            """
        guard sqlite3_exec(opened, schema, nil, nil, nil) == SQLITE_OK else {
            sqlite3_close(opened)
            return nil
        }
        db = opened
        openFor = owner
        // Counted from zero each launch, so a launch with few adds never reached the trim in add.
        trim()
        return opened
    }

    private static func close() {
        commit()
        if let db { sqlite3_close(db) }
        db = nil
        openFor = nil
    }

    /// Lets go of the file (its folder is about to be removed) without ending a walk, as clear() does.
    static func release() {
        close()
    }

    private static var inTransaction = false

    /// Writes made together (a page of messages, each opened one by one) share one transaction, committed once the main actor is free again: one sync to disk rather than two per message.
    private static func beginBatch() {
        guard !inTransaction, let db = handle(), sqlite3_exec(db, "BEGIN", nil, nil, nil) == SQLITE_OK else { return }
        inTransaction = true
        Task { @MainActor in commit() }
    }

    private static func commit() {
        guard inTransaction else { return }
        inTransaction = false
        if let db { sqlite3_exec(db, "COMMIT", nil, nil, nil) }
    }

    @discardableResult
    private static func run(_ sql: String, bind: (OpaquePointer) -> Void = { _ in }, row: (OpaquePointer) -> Void = { _ in }) -> Bool {
        guard let db = handle() else { return false }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }

    private static func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_text(statement, index).map { String(cString: $0) }
    }

    private static func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value { sqlite3_bind_text(statement, index, value, -1, transient) } else { sqlite3_bind_null(statement, index) }
    }

    static func add(player: String, message: DirectMessage) {
        guard let player = PlayerID.raw(player), message.id > 0 else { return }
        beginBatch()
        run("INSERT OR REPLACE INTO found (id, player, text, folded, sent, from_me) VALUES (?, ?, ?, ?, ?, ?)", bind: { s in
            sqlite3_bind_int64(s, 1, Int64(message.id))
            bind(s, 2, player)
            bind(s, 3, message.text)
            bind(s, 4, fold(message.text))
            if let sent = message.sent { sqlite3_bind_double(s, 5, sent.timeIntervalSince1970) } else { sqlite3_bind_null(s, 5) }
            sqlite3_bind_int(s, 6, message.fromMe ? 1 : 0)
        })
        run("DELETE FROM unreadable WHERE id = ?", bind: { sqlite3_bind_int64($0, 1, Int64(message.id)) })
        added += 1
        if added % 500 == 0 { trim() }
    }

    /// Sent before it had a key: counted, never searched.
    static func unreadable(player: String, id: Int) {
        guard let player = PlayerID.raw(player), id > 0 else { return }
        beginBatch()
        run("INSERT OR IGNORE INTO unreadable (id, player) SELECT ?, ? WHERE NOT EXISTS (SELECT 1 FROM found WHERE id = ?)", bind: { s in
            sqlite3_bind_int64(s, 1, Int64(id))
            bind(s, 2, player)
            sqlite3_bind_int64(s, 3, Int64(id))
        })
    }

    static func remove(id: Int) {
        guard id > 0, MessageStore.owner != nil else { return }
        beginBatch()
        run("DELETE FROM found WHERE id = ?", bind: { sqlite3_bind_int64($0, 1, Int64(id)) })
        run("DELETE FROM unreadable WHERE id = ?", bind: { sqlite3_bind_int64($0, 1, Int64(id)) })
    }

    /// They deleted it, for both of them.
    static func removeMine(player: String) {
        guard let player = PlayerID.raw(player), MessageStore.owner != nil else { return }
        run("DELETE FROM found WHERE player = ? AND from_me = 1", bind: { bind($0, 1, player) })
    }

    static func person(player: String, _ who: MessagePerson) {
        guard let player = PlayerID.raw(player), !who.username.isEmpty else { return }
        beginBatch()
        run("INSERT OR REPLACE INTO people (player, username, pfp) VALUES (?, ?, ?)", bind: { s in
            bind(s, 1, player)
            bind(s, 2, who.username)
            bind(s, 3, who.pfp)
        })
    }

    static func person(player: String) -> Person? {
        var out: Person?
        run("SELECT username, pfp FROM people WHERE player = ?", bind: { bind($0, 1, PlayerID.raw(player)) }) { s in
            out = Person(username: text(s, 0) ?? "", pfp: text(s, 1))
        }
        return out
    }

    static func progress(player: String) -> (before: Int?, done: Bool) {
        var out: (before: Int?, done: Bool) = (nil, false)
        run("SELECT before, done FROM walked WHERE player = ?", bind: { bind($0, 1, PlayerID.raw(player)) }) { s in
            let before = sqlite3_column_int64(s, 0)
            out = (before > 0 ? Int(before) : nil, sqlite3_column_int(s, 1) == 1)
        }
        return out
    }

    static func setProgress(player: String, before: Int?, done: Bool) {
        guard let player = PlayerID.raw(player) else { return }
        beginBatch()
        run("INSERT OR REPLACE INTO walked (player, before, done) VALUES (?, ?, ?)", bind: { s in
            bind(s, 1, player)
            if let before, before > 0 { sqlite3_bind_int64(s, 2, Int64(before)) } else { sqlite3_bind_null(s, 2) }
            sqlite3_bind_int(s, 3, done ? 1 : 0)
        })
    }

    static func newest(player: String) -> Int {
        var out = 0
        run("SELECT MAX(id) FROM found WHERE player = ?", bind: { bind($0, 1, PlayerID.raw(player)) }) { s in
            out = Int(sqlite3_column_int64(s, 0))
        }
        return out
    }

    static func search(_ query: String, player: String? = nil, before: Int = 0, after: Int = 0, limit: Int = 200) -> Found {
        guard let terms = terms(query) else { return Found() }
        let only = player.flatMap(PlayerID.raw)
        var sql = "SELECT id, player, text, sent, from_me FROM found WHERE " + terms.map { _ in "instr(folded, ?) > 0" }.joined(separator: " AND ")
        if only != nil { sql += " AND player = ?" }
        if before > 0 { sql += " AND id < \(before)" }
        if after > 0 { sql += " AND id > \(after)" }
        sql += " ORDER BY id DESC LIMIT \(max(1, limit))"
        var found = Found()
        run(sql, bind: { s in
            for (i, term) in terms.enumerated() { bind(s, Int32(i + 1), term) }
            if let only { bind(s, Int32(terms.count + 1), only) }
        }) { s in
            let sent = sqlite3_column_type(s, 3) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(s, 3))
            found.hits.append(Hit(id: Int(sqlite3_column_int64(s, 0)), player: text(s, 1) ?? "", text: text(s, 2) ?? "",
                                  sent: sent, fromMe: sqlite3_column_int(s, 4) == 1))
        }
        run("SELECT COUNT(*) FROM unreadable" + (only != nil ? " WHERE player = ?" : ""), bind: { s in
            if let only { bind(s, 1, only) }
        }) { s in
            found.unsearchable = Int(sqlite3_column_int64(s, 0))
        }
        return found
    }

    private static func trim() {
        run("DELETE FROM found WHERE id IN (SELECT id FROM found ORDER BY id DESC LIMIT -1 OFFSET \(limit))")
    }

    static func clear() {
        generation += 1
        close()
    }
}
