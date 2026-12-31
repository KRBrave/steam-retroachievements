import Foundation

/// shadPS4 (PS4) trophies; PS3 is handled by RPCS3Trophies., read from the emulators' own files. Read-only, no network.
public enum LocalTrophies {
    struct Trophy {
        var id: Int
        var name, detail, grade: String
        var hidden: Bool
        var unlockedAt: Int?  // Unix seconds
        var icon: URL
        var iconData: Data? = nil  // set when the picture is still packed in TROPHY.TRP
        var points: Int? = nil  // Xbox gamerscore; PlayStation points follow the grade
    }

    struct TrophySet { var npId, title: String; var trophies: [Trophy] }

    /// nil when the shortcut doesn't start shadPS4, so RetroAchievements handles it as before.
    public static func panel(for shortcut: ShortcutInfo, appData: String? = ProcessInfo.processInfo.environment["APPDATA"], data: URL? = nil, user: String? = nil) -> PanelPayload? {
        let exe = unquote(shortcut.exe)
        let file = exe.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { $0.lowercased() } ?? ""
        guard file.contains("shadps") else { return nil }
        let folder = URL(fileURLWithPath: exe).deletingLastPathComponent()
        let args = tokens(shortcut.launchOptions)
        var sets = shadSets(folder, args, appData, data, user)
        if sets.isEmpty { sets = oldShadSets(folder, args, appData, data) }
        if sets.isEmpty, hasNoTrophies(args) {
            var out = PanelPayload(state: "noSet")
            out.message = "This PS4 game has no achievements."
            return out
        }
        guard !sets.isEmpty else {
            var out = PanelPayload(state: "error")
            out.message = "No trophy files found. Launch the game once, and make sure the shortcut's Launch Options contain the path to its eboot.bin."
            return out
        }
        return payload(sets)
    }

    /// True only when the game itself is found and carries no trophy set.
    static func hasNoTrophies(_ args: [String]) -> Bool {
        for arg in args where exists(URL(fileURLWithPath: arg)) {
            var dir = URL(fileURLWithPath: arg)
            for _ in 0..<3 {
                if exists(dir.appendingPathComponent("sce_sys/param.sfo")) { return !exists(dir.appendingPathComponent("sce_sys/npbind.dat")) }
                dir = dir.deletingLastPathComponent()
            }
        }
        return false
    }

    // MARK: - shadPS4

    static func shadSets(_ exeFolder: URL, _ args: [String], _ appData: String?, _ data: URL? = nil, _ user: String? = nil) -> [TrophySet] {
        var npIds: [String] = []
        for arg in args where exists(URL(fileURLWithPath: arg)) {
            var dir = URL(fileURLWithPath: arg)
            for _ in 0..<2 where npIds.isEmpty {
                if let data = try? Data(contentsOf: dir.appendingPathComponent("sce_sys/npbind.dat")) { npIds = npCommIds(data) }
                dir = dir.deletingLastPathComponent()
            }
        }
        var roots = data.map { [$0] } ?? [exeFolder.appendingPathComponent("user")]
        if data == nil, let appData { roots.append(URL(fileURLWithPath: appData).appendingPathComponent("shadPS4")) }
        return npIds.compactMap { npId -> TrophySet? in
            for root in roots {
                let base = root.appendingPathComponent("trophy/\(npId)")
                let names = ["TROP_01.XML", "TROP_18.XML", "TROP.XML"].compactMap { try? String(contentsOf: base.appendingPathComponent("Xml/\($0)"), encoding: .utf8) }
                guard let xml = names.first else { continue }
                let home = root.appendingPathComponent("home")
                let saves = list(home).filter { user == nil || $0 == user }.map { home.appendingPathComponent("\($0)/trophy/\(npId).xml") }.filter(exists)
                let save = saves.max { modified($0) < modified($1) }.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                var unlocks: [Int: Int] = [:]
                for (a, _) in elements("trophy", in: save) where a["unlockstate"] == "true" {
                    if let id = a["id"].flatMap({ Int($0) }) { unlocks[id] = a["timestamp"].flatMap { Int($0) } ?? 0 }
                }
                let trophies = elements("trophy", in: xml).compactMap { a, body -> Trophy? in
                    guard let id = a["id"].flatMap({ Int($0) }) else { return nil }
                    return Trophy(id: id, name: child("name", body), detail: child("detail", body), grade: a["ttype"] ?? "",
                                  hidden: a["hidden"] == "yes", unlockedAt: unlocks[id],
                                  icon: base.appendingPathComponent(String(format: "Icons/TROP%03d.PNG", id)))
                }
                return TrophySet(npId: npId, title: child("title-name", xml), trophies: trophies)
            }
            return nil
        }
    }

    /// Older shadPS4 (up to about 0.12): user/game_data/<title id>/TrophyFiles/trophyNN, with unlocks written into TROP.XML.
    static func oldShadSets(_ exeFolder: URL, _ args: [String], _ appData: String?, _ data: URL? = nil) -> [TrophySet] {
        var ids: [String] = []
        for arg in args where ids.isEmpty {
            // The title id comes from the game's param.sfo, else from the arguments themselves ("-g CUSA00001").
            var dir = URL(fileURLWithPath: arg)
            for _ in 0..<2 where ids.isEmpty && exists(dir) {
                if let data = try? Data(contentsOf: dir.appendingPathComponent("sce_sys/param.sfo")) { ids = titleIds(String(decoding: data, as: UTF8.self)) }
                dir = dir.deletingLastPathComponent()
            }
            if ids.isEmpty { ids = titleIds(arg) }
        }
        guard let id = ids.first else { return [] }
        var roots = data.map { [$0] } ?? [exeFolder.appendingPathComponent("user")]
        if data == nil, let appData { roots.append(URL(fileURLWithPath: appData).appendingPathComponent("shadPS4")) }
        for root in roots {
            let base = root.appendingPathComponent("game_data/\(id)/TrophyFiles")
            let sets = list(base).sorted().compactMap { name -> TrophySet? in
                let folder = base.appendingPathComponent(name)
                guard let xml = ["TROP_01.XML", "TROP_18.XML", "TROP.XML"].lazy.compactMap({ try? String(contentsOf: folder.appendingPathComponent("Xml/\($0)"), encoding: .utf8) }).first else { return nil }
                // Unlocks are only written to TROP.XML.
                let saved = (try? String(contentsOf: folder.appendingPathComponent("Xml/TROP.XML"), encoding: .utf8)) ?? xml
                var states: [Int: [String: String]] = [:]
                for (a, _) in elements("trophy", in: saved) { if let n = a["id"].flatMap({ Int($0) }) { states[n] = a } }
                let trophies = elements("trophy", in: xml).compactMap { a, body -> Trophy? in
                    guard let number = a["id"].flatMap({ Int($0) }) else { return nil }
                    var time: Int?
                    if states[number]?["unlockstate"] == "true" {
                        let stamp = states[number]?["timestamp"].flatMap { Int($0) } ?? 0
                        // Either Unix seconds or microseconds since year 1.
                        time = stamp > 1_000_000_000_000 ? stamp / 1_000_000 - 62_135_596_800 : stamp
                    }
                    return Trophy(id: number, name: child("name", body), detail: child("detail", body), grade: a["ttype"] ?? "",
                                  hidden: a["hidden"] == "yes", unlockedAt: time,
                                  icon: folder.appendingPathComponent(String(format: "Icons/TROP%03d.PNG", number)))
                }
                return TrophySet(npId: id, title: child("title-name", xml), trophies: trophies)
            }
            if !sets.isEmpty { return sets }
        }
        return []
    }

    static func titleIds(_ text: String) -> [String] { matches("CUSA[0-9]{5}", text).map { $0[0] } }

    static func npCommIds(_ data: Data) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
        var seen = Set<String>()
        return matches("NPWR[0-9]{5}_[0-9]{2}", text).map { $0[0] }.filter { seen.insert($0).inserted }
    }

    // MARK: - Panel

    /// The first set is the game's page; any others are its subsets, which Steam shows as separate achievement sets.
    static func payload(_ sets: [TrophySet], console: String = "PlayStation 4") -> PanelPayload {
        var out = page(sets[0], 0, console)
        out.subsets = sets.enumerated().dropFirst().map { page($0.element, $0.offset, console) }.filter { $0.state == "matched" }
        return out
    }

    /// `s` keeps trophy ids apart between sets.
    static func page(_ set: TrophySet, _ s: Int, _ console: String) -> PanelPayload {
        let grades = ["P": "Platinum", "G": "Gold", "S": "Silver", "B": "Bronze"]
        let points = ["P": 300, "G": 90, "S": 30, "B": 15]
        let day = PanelBuilder.dayText(.current, .current)
        let full = PanelBuilder.formatter(.medium, .short, .current, .current)

        var rows: [(order: Int, row: PanelPayload.Row)] = []
        var earned = 0, total = 0
        do {
            for t in set.trophies {
                let unlocked = t.unlockedAt != nil, secret = t.hidden && !unlocked
                let date = t.unlockedAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: TimeInterval($0)) : nil }
                let value = t.points ?? points[t.grade] ?? 0
                total += value
                if unlocked { earned += value }
                // Steam's page can't load files from disk, so the icon travels inside the address.
                let icon = (t.iconData ?? (try? Data(contentsOf: t.icon))).map { "data:image/png;base64," + $0.base64EncodedString() } ?? ""
                rows.append((s * 1000 + t.id, .init(
                    id: s * 1000 + t.id, title: secret ? "Hidden trophy" : t.name, description: secret ? "" : t.detail,
                    points: value, badgeURL: icon, unlocked: unlocked, hardcore: false,
                    unlockedText: unlocked ? date.map { "Unlocked " + full.string(from: $0) } ?? "Unlocked" : nil,
                    rarityText: grades[t.grade].map { $0 + " trophy" }, unlockedDay: date.map(day), rarity: nil,
                    unlockedAt: unlocked ? t.unlockedAt : nil, missable: false,
                    secretTitle: secret ? t.name : nil, secretDescription: secret ? t.detail : nil)))
            }
        }
        // Newest unlocks first, then the locked ones in trophy order, as for RetroAchievements.
        rows.sort { a, b in
            if a.row.unlocked != b.row.unlocked { return a.row.unlocked }
            if a.row.unlocked, a.row.unlockedAt != b.row.unlockedAt { return (a.row.unlockedAt ?? 0) > (b.row.unlockedAt ?? 0) }
            return a.order < b.order
        }

        var out = PanelPayload(state: rows.isEmpty ? "noSet" : "matched")
        out.achievements = rows.map { $0.row }
        // A negative id marks a local set, so nothing asks RetroAchievements about it.
        let number = Int(set.npId.dropFirst(4).prefix(5)) ?? 1
        out.game = .init(id: -(max(number, 1) * 100 + s), title: set.title, consoleName: console,
                         iconURL: out.achievements.first?.badgeURL ?? "", raURL: "",
                         details: [.init(label: "Console", value: console)])
        if !rows.isEmpty {
            let done = rows.filter { $0.row.unlocked }.count, pct = done * 100 / rows.count
            out.summary = .init(text: "You've unlocked \(done)/\(rows.count) (\(pct)%)",
                                pointsText: "\(earned) / \(total) points", percent: pct)
        }
        return out
    }

    // MARK: - Helpers

    static func unquote(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) }

    static func tokens(_ line: String) -> [String] {
        matches("\"([^\"]*)\"|([^\\s\"]+)", line).map { $0[1].isEmpty ? $0[2] : $0[1] }
    }

    /// Every match, as the whole text followed by its groups.
    static func matches(_ pattern: String, _ text: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    /// The trophy files are small, flat XML, so this avoids shipping an XML library.
    static func elements(_ name: String, in xml: String) -> [([String: String], String)] {
        matches("<\(name)\\s([^>]*?)(?:/>|>(.*?)</\(name)>)", xml).map { m in
            var attributes: [String: String] = [:]
            for a in matches("([\\w-]+)=\"([^\"]*)\"", m[1]) { attributes[a[1]] = a[2] }
            return (attributes, m[2])
        }
    }

    static func child(_ name: String, _ xml: String) -> String {
        var s = matches("<\(name)>(.*?)</\(name)>", xml).first?[1] ?? ""
        for (from, to) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: from, with: to)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    static func list(_ url: URL) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [] }
    static func modified(_ url: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
    }
}
