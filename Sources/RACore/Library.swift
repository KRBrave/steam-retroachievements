import Foundation

/// Games the user has played on RA that aren't installed yet, plus matching ROM files and hash checks for installing one.
enum Library {
    static let pageSize = 50
    static let maxCandidates = 2000
    static let notGames: Set<Int> = [100, 101]  // RA's "consoles" for hubs and events
    static let artworkMaxAge: TimeInterval = 30 * 86_400
    static let noBoxArt = "/Images/000002.png"

    static func load(shortcuts: [ShortcutInfo], services s: Services) async throws -> [BridgeHandler.LibraryGame] {
        var played: [RARecentGame] = []
        var seen = Set<Int>(), page = 0
        while true {
            let games = try await s.ra.recentlyPlayed(offset: page * pageSize), before = played.count
            for g in games where seen.insert(g.gameId).inserted { played.append(g) }
            // A full page with nothing new: RA is repeating itself.
            if games.count < pageSize || played.count == before { break }
            page += 1
        }
        var installed = Set<Int>()
        for shortcut in shortcuts {
            if let id = await s.matcher.installedGame(shortcut) ?? sameName(shortcut, in: played) { installed.insert(id) }
        }
        return played.compactMap { g in
            guard let consoleId = g.consoleId, !notGames.contains(consoleId), !installed.contains(g.gameId) else { return nil }
            let rawTitle = g.title ?? ""
            guard Titles.subsetName(rawTitle) == nil else { return nil }
            let iconURL = g.imageIcon.flatMap { $0.isEmpty ? nil : PanelBuilder.media + $0 } ?? ""
            let boxArtURL = g.imageBoxArt.flatMap { $0.isEmpty || $0 == noBoxArt ? nil : PanelBuilder.media + $0 }
            let minutes = s.ra.cachedProgress(gameId: g.gameId)?.value.userTotalPlaytime.map { ($0 + 59) / 60 } ?? 0
            return BridgeHandler.LibraryGame(
                gameId: g.gameId, consoleId: consoleId, title: Titles.display(rawTitle),
                consoleName: g.consoleName.flatMap { $0.isEmpty ? nil : $0 } ?? Consoles.byID(consoleId)?.name ?? "",
                iconURL: iconURL, boxArtURL: boxArtURL,
                lastPlayed: g.lastPlayed.map { max(0, Int($0.timeIntervalSince1970)) } ?? 0,
                unlocked: g.numAchieved ?? 0, total: g.achievementsTotal ?? 0, minutes: minutes
            )
        }
    }

    /// The played game a shortcut stands for by name, when its ROM couldn't be matched: RA doesn't know that version, or the
    /// shortcut starts a launcher this app can't read. nil for one that isn't about a ROM, like a PC game with the same name.
    static func sameName(_ s: ShortcutInfo, in played: [RARecentGame]) -> Int? {
        guard let consoles = consoles(of: s) else { return nil }
        let keys = Titles.keys(name: s.name, rom: EmulatorLaunch.parse(exe: s.exe, launchOptions: s.launchOptions)?.romPath)
        let hits = played.filter { g in
            guard let title = g.title, let console = g.consoleId, !notGames.contains(console), Titles.subsetName(title) == nil else { return false }
            return (consoles.isEmpty || consoles.contains(console)) && !keys.isDisjoint(with: Titles.keys(title))
        }
        // One shortcut is one game: the released one before a ~Prototype~ or ~Hack~, the latest played if the console isn't certain.
        return (hits.first { $0.title?.hasPrefix("~") != true } ?? hits.first)?.gameId
    }

    /// The consoles a shortcut's ROM can be for, from its emulator and the ROM's folders; empty when only the ROM shows it's an
    /// emulated game (or Steam hasn't said yet what it starts), nil when nothing does.
    private static func consoles(of s: ShortcutInfo) -> Set<Int>? {
        guard !s.exe.isEmpty else { return [] }
        // Quotes inside quotes: EmuDeck's "'/path/rom'", and the whole command of its PowerShell launchers in one word.
        let words = (EmulatorLaunch.tokenize(s.exe) + EmulatorLaunch.tokenize(s.launchOptions))
            .flatMap { $0.contains("'") ? EmulatorLaunch.tokenize($0.trimmingCharacters(in: CharacterSet(charactersIn: "&{} ")), backslashEscapes: false) : [$0] }
        let launch = EmulatorLaunch.parse(exe: s.exe, launchOptions: s.launchOptions)
        let roms = [launch?.romPath].compactMap { $0 } + words.filter { EmulatorLaunch.romExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        guard launch != nil || !roms.isEmpty else { return nil }
        let folders = Set(roms.flatMap { $0.split { $0 == "/" || $0 == "\\" }.dropLast() }.compactMap { Consoles.forFolder(String($0))?.id })
        let own = launch.map { Set(Consoles.candidates(emulator: $0.emulator, coreFile: $0.coreFile, fingerprints: [])) } ?? []
        let both = own.intersection(folders)
        return !both.isEmpty ? both : !own.isEmpty ? own : folders
    }

    static func candidates(consoleId: Int, title: String, folders: [String], existing: Set<String>, scanner: Scanner) -> [BridgeHandler.RomCandidate] {
        var ranked: [(score: Double, item: BridgeHandler.RomCandidate)] = []
        var seen = Set<String>()
        for folder in folders {
            for (path, folderConsole) in scanner.files(in: URL(fileURLWithPath: folder)) {
                guard folderConsole == consoleId || folderConsole == nil else { continue }
                let name = (path as NSString).lastPathComponent
                let score = SteamGridDB.score(title, Titles.clean(name))
                let likely = score >= SteamGridDB.minScore
                guard folderConsole != nil || likely, seen.insert(path).inserted else { continue }
                let item = BridgeHandler.RomCandidate(path: path, name: name, folder: (path as NSString).deletingLastPathComponent,
                                                      likely: likely, inSteam: existing.contains(path))
                ranked.append((score, item))
            }
        }
        return ranked.sorted { $0.score != $1.score ? $0.score > $1.score : $0.item.name < $1.item.name }
            .prefix(maxCandidates).map(\.item)
    }

    static func checkRom(_ p: BridgeHandler.CheckRomParams, services s: Services, installed: Installed, hasher: any Fingerprinting) async throws -> BridgeHandler.CheckRomResult {
        let resolvedPath = URL(fileURLWithPath: p.path).resolvingSymlinksInPath().path
        let scanner = Scanner(installed: installed, hasher: hasher)
        let pick = scanner.pickEmulator(consoleId: p.consoleId, override: p.emulator)
        let choices = EmulatorPreference.order(for: p.consoleId)
            .filter { installed.emulators[$0] != nil }
            .map { BridgeHandler.Choice(id: $0.rawValue, name: $0.displayName) }

        let status: String, message: String?, allowShortcut: Bool
        switch hasher.fingerprint(romPath: p.path, consoleId: p.consoleId) {
        case .unreadable(.missing):
            status = "missing"; message = "Can't find this file."; allowShortcut = false
        case .unreadable(.blocked):
            status = "blocked"; message = PanelBuilder.notice(.blocked, emulatorName: ""); allowShortcut = false
        case .unsupportedFormat:
            status = "unchecked"; message = "Couldn't check this ROM version. It may still unlock achievements."; allowShortcut = true
        case .hash(let hash):
            allowShortcut = true
            let list = try await s.ra.gameList(consoleId: p.consoleId)
            let ownedIds = Set([p.gameId] + (try await s.matcher.subsets(gameId: p.gameId, consoleId: p.consoleId)).map(\.id))
            if list.contains(where: { ownedIds.contains($0.id) && $0.hashes.contains(hash) }) {
                status = "match"; message = nil
            } else if let other = list.first(where: { $0.hashes.contains(hash) }) {
                status = "wrongGame"
                let baseTitle = baseName(for: other, in: list)
                message = "This ROM is \(Titles.display(baseTitle)), not \(p.title)\(p.title.hasSuffix(".") ? "" : ".")"
            } else {
                status = "unrecognized"
                message = "RetroAchievements doesn't recognize this ROM version, so it won't unlock achievements."
            }
        }

        let shortcut: ShortcutSpec? = if allowShortcut, let emulator = pick.emulator {
            Scanner.shortcut(for: ScanItem(romPath: resolvedPath, title: p.title, consoleId: p.consoleId, emulator: emulator,
                                           coreFile: pick.coreFile, status: .ready), installed: installed)
        } else { nil }
        let existing = p.shortcuts.first {
            EmulatorLaunch.parse(exe: $0.exe, launchOptions: $0.launchOptions)?.romPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == resolvedPath
        }
        return BridgeHandler.CheckRomResult(status: status, message: message, emulator: pick.emulator?.rawValue,
                                            emulatorChoices: choices, problem: pick.hint, shortcut: shortcut, existing: existing)
    }

    private static func baseName(for entry: RAGameListEntry, in list: [RAGameListEntry]) -> String {
        guard Titles.subsetName(entry.title) != nil else { return entry.title }
        let key = Titles.key(entry.title)
        return list.first { Titles.subsetName($0.title) == nil && Titles.key($0.title) == key }?.title
            ?? entry.title.replacingOccurrences(of: #"\s*\[Subset - [^\]]+\]"#, with: "", options: .regularExpression)
    }
}
