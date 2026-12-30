import Foundation
#if os(Windows)
import WinSDK
#endif

/// Local, read-only. Serial identifies the game, TROPDIR identifies its sets,
/// and the selected user owns the state. No title guesses or RA match records.
struct RPCS3Trophies {
    let library: RPCS3Library
    let game: RPCS3Game

    struct Snapshot: Equatable {
        var profile: String
        var states: [String: PS3File.State]
        var sets: [String]
        /// Installed sets whose state can't be read right now.
        var unreadable = Set<String>()

        func states(of id: String) -> [String: PS3File.State] { states.filter { $0.key.hasPrefix("rpcs3:\(id):") } }
    }

    private func folder(_ id: String) -> URL { library.trophies.appendingPathComponent(id) }
    private func key(_ id: String, _ number: Int) -> String { "rpcs3:\(id):\(number)" }

    /// When each set's state was last saved, by the file that holds it. On Windows a save fails while anyone has that file open, even to
    /// ask its date, and RPCS3 doesn't try again: the trophy would be lost. So this asks the folder, which is never in the way.
    func saved() -> [String: Date?] {
        Dictionary(uniqueKeysWithValues: game.sets.keys.map { id in
            let path = folder(id).appendingPathComponent("TROPUSR.DAT").path
            #if os(Windows)
            var found = WIN32_FIND_DATAW()
            // The prefix: without it, Windows doesn't find paths over 260 characters.
            let name = path.dropFirst().hasPrefix(":") ? #"\\?\"# + path.replacingOccurrences(of: "/", with: #"\"#) : path
            guard let handle = (Array(name.utf16) + [0]).withUnsafeBufferPointer({ FindFirstFileW($0.baseAddress, &found) }), handle != INVALID_HANDLE_VALUE else { return (path, nil) }
            FindClose(handle)
            let ticks = UInt64(found.ftLastWriteTime.dwHighDateTime) << 32 | UInt64(found.ftLastWriteTime.dwLowDateTime)
            return (path, Date(timeIntervalSince1970: Double(ticks) / 1e7 - 11_644_473_600))
            #else
            return (path, (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)
            #endif
        })
    }

    // RPCS3 replaces TROPUSR.DAT on save. Read only the small state tables on
    // the existing running-shortcut timer. A torn/locked file is never a reset:
    // nil when it leaves nothing to show, else the set is named in `unreadable`.
    func snapshot() -> Snapshot? {
        var states = [String: PS3File.State](), unreadable = Set<String>()
        for id in game.sets.keys {
            let dir = folder(id)
            guard FileManager.default.fileExists(atPath: dir.path) else { continue }
            guard let bytes = PS3File.read(dir.appendingPathComponent("TROPUSR.DAT")),
                  let table = PS3File.states(bytes) else { unreadable.insert(id); continue }
            for (number, state) in table { states[key(id, number)] = state }
        }
        if states.isEmpty, !unreadable.isEmpty { return nil }
        return Snapshot(profile: library.trophies.path, states: states, sets: game.sets.keys.sorted(), unreadable: unreadable)
    }

    func panel(_ snapshot: Snapshot?, artwork: Bool = true) -> PanelPayload {
        var p = PanelPayload(state: "noSet", message: "No trophy set found for this game.", consoleId: Consoles.ps3.id)
        p.provider = "rpcs3"
        var details = [PanelPayload.Detail(label: "Serial", value: game.serial), .init(label: "RPCS3 user", value: library.profile)]
        if let region = game.region { details.append(.init(label: "Region", value: region)) }
        let cover = artwork ? PS3File.png(PS3File.read(game.icon)) : nil
        p.game = .init(localID: game.key, title: game.title, consoleName: Consoles.ps3.name, iconURL: cover ?? "", raURL: "", details: details)
        guard !game.sets.isEmpty else { return p }
        p.state = "error"
        p.message = "Trophy data is incomplete or busy. Waiting for RPCS3."
        guard let snapshot else { return p }
        let full = PanelBuilder.formatter(.medium, .short, .current, .current)
        let day = PanelBuilder.dayText(.current, .current)
        var rows = [PanelPayload.Row](), skipped = 0
        for id in snapshot.sets {
            guard let path = game.sets[id], !snapshot.unreadable.contains(id) else { skipped += 1; continue }
            let dir = folder(id)
            lazy var archive = PS3File.read(path, limit: 64 << 20).flatMap(PS3File.Archive.init)
            let localized = "TROP_\(library.language).SFM"
            let sources = [localized, "TROPCONF.SFM", "TROP.SFM"]
            let installed = sources.lazy.compactMap { PS3File.read(dir.appendingPathComponent($0)).flatMap(TrophyMetadata.parse) }.first
            let metadata = installed ?? [localized, "TROP.SFM", "TROPCONF.SFM"].lazy.compactMap { archive?[$0].flatMap(TrophyMetadata.parse) }.first
            guard let metadata, metadata.communicationID.map({ $0 == id || $0 == String(id.prefix(9)) }) ?? true else {
                p.message = "Trophy information unavailable. Start this game in RPCS3 to install its trophies."
                skipped += 1
                continue
            }
            for entry in metadata.entries {
                let identifier = key(id, entry.id)
                // None for a trophy that a game update added: RPCS3 keeps the old, shorter TROPUSR.DAT next to the new list.
                let state = snapshot.states[identifier]
                let unlocked = state?.earned == true, date = state?.date
                let hidden = entry.hidden && !unlocked
                let file = String(format: "TROP%03d.PNG", entry.id)
                let image = artwork && !hidden ? PS3File.png(PS3File.read(dir.appendingPathComponent(file))) ?? PS3File.png(archive?[file]) : nil
                let group = entry.group.flatMap { gid in
                    gid.isEmpty ? nil : metadata.groups[gid] ?? "Group " + gid
                }
                rows.append(.init(localID: identifier,
                                  title: hidden ? "Hidden trophy" : entry.name,
                                  description: hidden ? "Earn this trophy to reveal its details." : entry.detail,
                                  grade: entry.grade, group: group ?? (game.sets.count > 1 ? id : nil),
                                  badgeURL: image ?? "", unlocked: unlocked, hardcore: false,
                                  unlockedText: date.map { "Earned " + full.string(from: $0) },
                                  unlockedDay: date.map(day), unlockedAt: date.map { Int($0.timeIntervalSince1970) }, missable: false,
                                  secretTitle: hidden ? entry.name : nil, secretDescription: hidden ? entry.detail : nil))
            }
        }
        guard !rows.isEmpty else { return p }
        p.achievements = rows.sorted {
            if $0.unlocked != $1.unlocked { return $0.unlocked }
            return ($0.unlockedAt ?? 0) > ($1.unlockedAt ?? 0)
        }
        let earned = rows.filter(\.unlocked)
        let percent = earned.count * 100 / rows.count
        p.summary = .init(text: "\(earned.count)/\(rows.count) trophies (\(percent)%)", pointsText: "", percent: percent)
        p.state = "matched"
        p.message = nil
        if skipped > 0 { p.notice = "\(skipped) of this game's \(snapshot.sets.count) trophy sets can't be read, so its trophies aren't shown." }
        return p
    }
}

struct RPCS3Session {
    var previous: RPCS3Trophies.Snapshot?
    var announced = Set<String>()
    var since: Date

    /// `offset`: how far the clock that dates the trophies is ahead.
    mutating func changes(_ current: RPCS3Trophies.Snapshot, now: Date, offset: TimeInterval = 0) -> Set<String> {
        defer { previous = current }
        if let previous, previous.profile != current.profile {
            since = now
            announced.removeAll()
            return []
        }
        var fresh = Set<String>()
        // The first look comes a few seconds after the game started: what was earned in between is new too.
        for (key, state) in current.states where state.earned && previous?.states[key]?.earned != true {
            // Imports and RPCN sync can add historical entries mid-session.
            guard let date = state.date?.addingTimeInterval(-offset), date >= since, date <= now.addingTimeInterval(2),
                  announced.insert(key).inserted else { continue }
            fresh.insert(key)
        }
        return fresh
    }
}

/// One watcher per running Steam shortcut. No background work while idle.
actor RPCS3Monitor {
    struct Update: Encodable {
        var panel: PanelPayload?
        var unlocks: [String] = []
        /// The game has to be looked up again: the settings changed, or it wasn't found.
        var restart = false
    }
    private var sessions = [UInt32: RPCS3Session]()
    private var running = [UInt32: RPCS3Trophies]()
    private var read = [UInt32: [String: Date?]]()

    /// What this shortcut was found to be when it started.
    func provider(_ appid: UInt32) -> RPCS3Trophies? { running[appid] }

    func reset(_ appid: UInt32? = nil) {
        if let appid {
            sessions[appid] = nil
            running[appid] = nil
            read[appid] = nil
        } else {
            sessions.removeAll()
            running.removeAll()
            read.removeAll()
        }
    }

    /// `since`: when the game started.
    func poll(_ provider: RPCS3Trophies, appid: UInt32, start: Bool, since: Date? = nil) -> Update {
        if start { reset(appid) }
        running[appid] = provider
        // Opens the files only after a save, and once it's over: the Platinum is saved right after the last trophy.
        let saved = provider.saved()
        if !start, saved == read[appid] || saved.values.contains(where: { $0.map { abs($0.timeIntervalSinceNow) < 1 } ?? false }) { return Update() }
        guard var current = provider.snapshot() else { return Update() }
        read[appid] = current.unreadable.isEmpty ? saved : nil
        // A set RPCS3 is writing keeps what it last said.
        if let previous = sessions[appid]?.previous, previous.profile == current.profile {
            for id in current.unreadable {
                let kept = previous.states(of: id)
                if !kept.isEmpty { current.states.merge(kept) { $1 }; current.unreadable.remove(id) }
            }
        }
        guard sessions[appid]?.previous != current else { return Update() }
        let panel = provider.panel(current)
        guard panel.state != "error" else { read[appid] = nil; return Update() }
        let now = Date()
        var session = sessions[appid] ?? RPCS3Session(since: since ?? now)
        let fresh = session.changes(current, now: now, offset: provider.library.clockOffset(provider.game.serial))
        sessions[appid] = session
        return Update(panel: panel, unlocks: Array(fresh))
    }
}
