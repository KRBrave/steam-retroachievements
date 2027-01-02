import Foundation

/// Brings trophy files from an older shadPS4 (which can unpack them) into the current one.
/// The app unpacks nothing itself: the old emulator does that when it starts a game.
enum PS4Import {
    struct Result { var sets = 0, unlocks = 0 }

    /// The sets an older shadPS4 has unpacked for a game: user/game_data/<title id>/TrophyFiles/trophyNN.
    static func unpacked(_ oldUser: URL, titleId: String) -> [URL] {
        let base = oldUser.appendingPathComponent("game_data/\(titleId)/TrophyFiles")
        return LocalTrophies.list(base).sorted().map { base.appendingPathComponent($0) }
            .filter { LocalTrophies.exists($0.appendingPathComponent("Xml/TROP.XML")) }
    }

    static func titleIds(_ oldUser: URL) -> [String] {
        LocalTrophies.list(oldUser.appendingPathComponent("game_data")).filter { !unpacked(oldUser, titleId: $0).isEmpty }
    }

    /// Copies what's missing into the current layout. Nothing already there is replaced; unlocks are only ever added.
    static func copy(from sets: [URL], into data: URL, user: String) throws -> Result {
        let files = FileManager.default
        var result = Result()
        for set in sets {
            guard let xml = try? String(contentsOf: set.appendingPathComponent("Xml/TROP.XML"), encoding: .utf8),
                  let npId = LocalTrophies.matches("<npcommid>\\s*(NPWR[0-9]{5}_[0-9]{2})\\s*</npcommid>", xml).first?[1] else { continue }
            let target = data.appendingPathComponent("trophy/\(npId)")
            for folder in ["Xml", "Icons"] {
                let from = set.appendingPathComponent(folder), to = target.appendingPathComponent(folder)
                try files.createDirectory(at: to, withIntermediateDirectories: true)
                for name in LocalTrophies.list(from) where !LocalTrophies.exists(to.appendingPathComponent(name)) {
                    try files.copyItem(at: from.appendingPathComponent(name), to: to.appendingPathComponent(name))
                }
            }
            let save = data.appendingPathComponent("home/\(user)/trophy/\(npId).xml")
            try files.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let current = try? String(contentsOf: save, encoding: .utf8) {
                let merged = merge(xml, into: current)
                if merged.added > 0 {
                    let backup = save.appendingPathExtension("bak")
                    if !LocalTrophies.exists(backup) { try files.copyItem(at: save, to: backup) }
                    try merged.xml.write(to: save, atomically: true, encoding: .utf8)
                    result.unlocks += merged.added
                }
            } else {
                try xml.write(to: save, atomically: true, encoding: .utf8)
                result.unlocks += unlocked(xml).count
            }
            result.sets += 1
        }
        return result
    }

    static func unlocked(_ xml: String) -> [String: String] {
        var out: [String: String] = [:]
        for (a, _) in LocalTrophies.elements("trophy", in: xml) where a["unlockstate"] == "true" {
            if let id = a["id"] { out[id] = a["timestamp"] ?? "0" }
        }
        return out
    }

    static func merge(_ old: String, into current: String) -> (xml: String, added: Int) {
        var xml = current, added = 0
        let have = unlocked(current)
        for (id, time) in unlocked(old) where have[id] == nil {
            guard let tag = LocalTrophies.matches("<trophy\\s[^>]*?id=\"\(id)\"[^>]*?>", xml).first?[0] else { continue }
            var new = tag.replacingOccurrences(of: "\\s(unlockstate|timestamp)=\"[^\"]*\"", with: "", options: .regularExpression)
            let closing = new.hasSuffix("/>") ? "/>" : ">"
            new = String(new.dropLast(closing.count)) + " unlockstate=\"true\" timestamp=\"\(time)\"" + closing
            xml = xml.replacingOccurrences(of: tag, with: new)
            added += 1
        }
        return (xml, added)
    }
}

extension BridgeHandler {
    struct PS4ImportGame: Encodable { var titleId, title: String }
    struct PS4ImportResult: Encodable { var error, message: String?; var games: [PS4ImportGame]? }
    /// Without a title id: which games there are to import. With one: import that game.
    struct PS4ImportRequest: Decodable { var titleId: String? }

    func importPS4(_ request: PS4ImportRequest, _ shortcuts: [ShortcutLine] = []) async throws -> PS4ImportResult {
        let settings = PS4Settings.load(ps4File)
        guard let old = settings.old, LocalTrophies.exists(URL(fileURLWithPath: old)) else { return .init(error: "Locate the older shadPS4 first.") }
        let oldFolder = URL(fileURLWithPath: old).deletingLastPathComponent()
        let oldUser = oldFolder.appendingPathComponent("user")
        let options = ps4Options(shortcuts)
        guard let path = options.path else { return .init(error: "The current shadPS4's data folder wasn't found.") }
        let data = URL(fileURLWithPath: path)
        guard data.standardizedFileURL != oldUser.standardizedFileURL else {
            return .init(error: "The old and current shadPS4 share one data folder. Keep the old one in its own folder.")
        }
        let installed = PS4Library.games(in: options.folders.map(\.path))

        guard let id = request.titleId else {
            var games = installed.filter { !LocalTrophies.list($0.root.appendingPathComponent("sce_sys/trophy")).isEmpty }
                .map { PS4ImportGame(titleId: $0.titleId, title: $0.title) }
            games += PS4Import.titleIds(oldUser).filter { id in !games.contains { $0.titleId == id } }.map { .init(titleId: $0, title: $0) }
            return .init(games: games)
        }

        var sets = PS4Import.unpacked(oldUser, titleId: id)
        if sets.isEmpty {
            guard let game = installed.first(where: { $0.titleId == id }) else { return .init(error: "\(id): game folder not found.") }
            let npIds = (try? Data(contentsOf: game.root.appendingPathComponent("sce_sys/npbind.dat"))).map(LocalTrophies.npCommIds) ?? []
            if !npIds.isEmpty, npIds.allSatisfy({ LocalTrophies.exists(data.appendingPathComponent("trophy/\($0)/Xml/TROP.XML")) }) {
                return .init(message: "already there")
            }
            try await unpack(old, folder: oldFolder, eboot: game.root.appendingPathComponent("eboot.bin"), oldUser: oldUser, titleId: id)
            sets = PS4Import.unpacked(oldUser, titleId: id)
            guard !sets.isEmpty else { return .init(error: "the old shadPS4 didn't unpack any trophies") }
        }
        let user = settings.profile ?? LocalTrophies.list(data.appendingPathComponent("home")).sorted().first ?? "1000"
        let result = try PS4Import.copy(from: sets, into: data, user: user)
        guard result.sets > 0 else { return .init(error: "the unpacked files had no trophy ID") }
        return .init(message: result.unlocks > 0 ? "imported, \(result.unlocks) unlocked" : "imported")
    }

    /// Starts the game in the old emulator, waits until its trophy files stop changing, and closes it.
    private func unpack(_ program: String, folder: URL, eboot: URL, oldUser: URL, titleId: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: program)
        #if os(Windows)
        process.arguments = ["-g", eboot.path.replacingOccurrences(of: "/", with: "\\")]
        #else
        process.arguments = ["-g", eboot.path]
        #endif
        process.currentDirectoryURL = folder  // old builds keep "user" in the working directory
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        var last = -1, steady = 0
        for _ in 0..<90 {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let count = PS4Import.unpacked(oldUser, titleId: titleId)
                .reduce(0) { $0 + LocalTrophies.list($1.appendingPathComponent("Xml")).count + LocalTrophies.list($1.appendingPathComponent("Icons")).count }
            steady = count > 0 && count == last ? steady + 1 : 0
            last = count
            if steady >= 3 || !process.isRunning { return }
        }
    }
}
