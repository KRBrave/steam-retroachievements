import Foundation

struct VitaSettings: Codable {
    var program, directory, profile: String?

    static func load(_ file: URL?) -> VitaSettings {
        file.flatMap { try? JSONDecoder().decode(VitaSettings.self, from: Data(contentsOf: $0)) } ?? VitaSettings()
    }
}

struct VitaGame { var title, titleId: String; var root: URL }

/// What Vita3K keeps on disk: installed games under ux0/app, trophies under ux0/user/<id>/trophy. Read-only.
enum VitaLibrary {
    static func isVita3K(_ exe: String) -> Bool {
        LocalTrophies.unquote(exe).split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased().contains("vita3k") ?? false
    }

    /// The folder that holds ux0: the one config.yml names, else the portable one, else Vita3K's usual place.
    static func defaultDirectory(_ program: String?, appData: String? = ProcessInfo.processInfo.environment["APPDATA"]) -> URL? {
        let usual = appData.map { URL(fileURLWithPath: $0).appendingPathComponent("Vita3K/Vita3K") }
        let folder = program.map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        let portable = folder?.appendingPathComponent("portable")
        let isPortable = portable.map(LocalTrophies.exists) ?? false
        let configs = isPortable ? [portable] : [folder, usual]
        for config in configs.compactMap({ $0?.appendingPathComponent("config.yml") }) {
            guard let yml = try? String(contentsOf: config, encoding: .utf8),
                  let raw = LocalTrophies.matches("(?:^|\\n)pref-path:[ \\t]*([^\\r\\n]*)", yml).first?[1] else { continue }
            let path = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            if !path.isEmpty, LocalTrophies.exists(URL(fileURLWithPath: path)) { return URL(fileURLWithPath: path) }
        }
        return isPortable ? portable?.appendingPathComponent("fs") : usual
    }

    static func games(_ data: URL) -> [VitaGame] {
        let apps = data.appendingPathComponent("ux0/app")
        return LocalTrophies.list(apps).compactMap { name -> VitaGame? in
            let root = apps.appendingPathComponent(name)
            guard let info = PS3File.read(root.appendingPathComponent("sce_sys/param.sfo")).flatMap(PS3File.sfo) ?? (LocalTrophies.exists(root.appendingPathComponent("sce_sys/param.sfo")) ? [:] : nil) else { return nil }
            // Updates and add-ons live elsewhere, so every folder here is a game.
            return VitaGame(title: (info["TITLE"] ?? name).replacingOccurrences(of: "\n", with: " "), titleId: name, root: root)
        }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The title id in a shortcut's launch options ("-r PCSE00001").
    static func titleId(_ launchOptions: String) -> String? {
        let tokens = LocalTrophies.tokens(launchOptions)
        if let i = tokens.firstIndex(where: { $0 == "-r" || $0 == "--installed-path" }), i + 1 < tokens.count { return tokens[i + 1].uppercased() }
        return tokens.first { !LocalTrophies.matches("^PCS[A-Z][0-9]{5}$", $0.uppercased()).isEmpty }?.uppercased()
    }

    /// Unlocked ids and Unix times from Vita3K's TROPUSR.DAT (little-endian; layout from np/src/trophy/context.cpp).
    static func unlocks(_ data: Data) -> [Int: Int] {
        let b = [UInt8](data)
        func le(_ at: Int, _ n: Int) -> UInt64 { (0..<n).reduce(0) { $0 | UInt64(b[at + $1]) << (8 * $1) } }
        // Magic, 128 earned bits and 128 hidden bits at the start; 128 times and 128 grades at the end.
        let times = b.count - 128 * 4 - 128 * 8
        guard times >= 48, le(0, 4) == 0x12D5819A else { return [:] }
        var out: [Int: Int] = [:]
        for id in 0..<128 where le(4 + (id >> 5) * 4, 4) & (1 << UInt64(id & 31)) != 0 {
            out[id] = Int(truncatingIfNeeded: le(times + id * 8, 8))
        }
        return out
    }

    static func sets(_ data: URL, titleId: String, user: String?) -> [LocalTrophies.TrophySet] {
        let shipped = data.appendingPathComponent("ux0/app/\(titleId)/sce_sys/trophy")
        let users = data.appendingPathComponent("ux0/user")
        let profiles = LocalTrophies.list(users).filter { user == nil || $0 == user }
        return LocalTrophies.list(shipped).filter { $0.hasPrefix("NPWR") }.sorted().compactMap { npId -> LocalTrophies.TrophySet? in
            // The user who played it last.
            let owner = profiles.max {
                LocalTrophies.modified(users.appendingPathComponent("\($0)/trophy/data/\(npId)/TROPUSR.DAT"))
                    < LocalTrophies.modified(users.appendingPathComponent("\($1)/trophy/data/\(npId)/TROPUSR.DAT"))
            }
            let conf = owner.map { users.appendingPathComponent("\($0)/trophy/conf/\(npId)") }
            let save = owner.map { users.appendingPathComponent("\($0)/trophy/data/\(npId)/TROPUSR.DAT") }
            lazy var archive = PS3File.read(shipped.appendingPathComponent("\(npId)/TROPHY.TRP"), limit: 64 << 20).flatMap(PS3File.Archive.init)
            // English first, then the default text; before the first launch both come from the game's own TROPHY.TRP.
            let names = ["TROP_01.SFM", "TROP_18.SFM", "TROP.SFM"]
            let found = names.lazy.compactMap { name -> String? in
                let bytes = conf.flatMap { PS3File.read($0.appendingPathComponent(name)) } ?? archive?[name]
                return bytes.map { String(decoding: $0, as: UTF8.self) }
            }.first
            guard let xml = found else { return nil }
            let earned = unlocks(save.flatMap { PS3File.read($0) } ?? Data())
            let title = LocalTrophies.child("title-name", xml)
            let trophies = LocalTrophies.elements("trophy", in: xml).compactMap { a, body -> LocalTrophies.Trophy? in
                guard let id = a["id"].flatMap({ Int($0) }) else { return nil }
                let file = String(format: "TROP%03d.PNG", id)
                let icon = (conf ?? shipped).appendingPathComponent(file)
                return .init(id: id, name: LocalTrophies.child("name", body), detail: LocalTrophies.child("detail", body), grade: a["ttype"] ?? "",
                             hidden: a["hidden"]?.hasPrefix("y") == true, unlockedAt: earned[id], icon: icon,
                             iconData: LocalTrophies.exists(icon) ? nil : archive?[file])
            }
            return .init(npId: npId, title: title.isEmpty ? titleId : title, trophies: trophies)
        }
    }
}

extension BridgeHandler {
    struct VitaOptions: Encodable {
        var program, path, profile: String?
        var customProgram, custom: Bool
        var profiles: [String]
        var games: Int
    }
    /// One change at a time; an empty string goes back to automatic.
    struct VitaSelection: Decodable { var locate: Bool?; var program, directory, profile: String? }

    private var vitaFile: URL? { folderFile?.deletingLastPathComponent().appendingPathComponent("vita3k.json") }

    private func vita(_ shortcuts: [ShortcutLine]) -> (settings: VitaSettings, program: String?, data: URL?) {
        let settings = VitaSettings.load(vitaFile)
        let program = settings.program ?? shortcuts.lazy.map { LocalTrophies.unquote($0.exe) }.first { VitaLibrary.isVita3K($0) }
        return (settings, program, settings.directory.map { URL(fileURLWithPath: $0) } ?? VitaLibrary.defaultDirectory(program))
    }

    /// nil when the shortcut doesn't start Vita3K.
    func vitaPanel(_ shortcut: ShortcutInfo) -> PanelPayload? {
        guard VitaLibrary.isVita3K(shortcut.exe) else { return nil }
        let settings = VitaSettings.load(vitaFile)
        let data = settings.directory.map { URL(fileURLWithPath: $0) } ?? VitaLibrary.defaultDirectory(LocalTrophies.unquote(shortcut.exe))
        guard let data, let id = VitaLibrary.titleId(shortcut.launchOptions),
              LocalTrophies.exists(data.appendingPathComponent("ux0/app/\(id)")) else {
            var out = PanelPayload(state: .error)
            out.message = "Couldn't find this PS Vita game. Check the Vita3K data folder in Settings, and that the Launch Options contain -r and the game's ID."
            return out
        }
        let sets = VitaLibrary.sets(data, titleId: id, user: settings.profile)
        guard !sets.isEmpty else {
            let shipped = LocalTrophies.list(data.appendingPathComponent("ux0/app/\(id)/sce_sys/trophy")).contains { $0.hasPrefix("NPWR") }
            var out = PanelPayload(state: shipped ? .error : .noSet)
            out.message = shipped ? "Couldn't read this PS Vita game's trophies. Start it once in Vita3K." : "This PS Vita game has no achievements."
            return out
        }
        return LocalTrophies.payload(sets, console: "PlayStation Vita")
    }

    func vitaOptions(_ shortcuts: [ShortcutLine]) -> VitaOptions {
        let (settings, program, data) = vita(shortcuts)
        return .init(program: program, path: data?.path, profile: settings.profile,
                     customProgram: settings.program != nil, custom: settings.directory != nil,
                     profiles: data.map { LocalTrophies.list($0.appendingPathComponent("ux0/user")).sorted() } ?? [],
                     games: data.map { VitaLibrary.games($0).count } ?? 0)
    }

    func configureVita(_ selection: VitaSelection) async throws -> SignInResult {
        guard let file = vitaFile else { return .init(error: "No settings directory.") }
        var config = VitaSettings.load(file)
        if selection.locate == true {
            guard let picked = await actions.chooseFile() else { return .init() }
            guard VitaLibrary.isVita3K(picked) else { return .init(error: "Choose Vita3K.exe.") }
            config.program = picked
        }
        if let program = selection.program, program.isEmpty { config.program = nil }
        if let dir = selection.directory {
            if !dir.isEmpty, !LocalTrophies.exists(URL(fileURLWithPath: dir).appendingPathComponent("ux0")) {
                return .init(error: "Choose the folder that contains ux0.")
            }
            config.directory = dir.isEmpty ? nil : dir
            config.profile = nil
        }
        if let profile = selection.profile { config.profile = profile.isEmpty ? nil : profile }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(config).write(to: file, options: .atomic)
        return .init()
    }

    /// Installed Vita games, ready to add or already in Steam, then any other Vita3K shortcuts.
    func vitaRows(_ shortcuts: [ShortcutLine]) -> [ScanRow] {
        let (_, program, data) = vita(shortcuts)
        let lines = shortcuts.filter { VitaLibrary.isVita3K($0.exe) }
        var used = Set<UInt32>()
        let choice = [Choice(id: "vita3k", name: "Vita3K")]

        var rows = (data.map(VitaLibrary.games) ?? []).map { game -> ScanRow in
            let line = lines.first { VitaLibrary.titleId($0.launchOptions) == game.titleId.uppercased() }
            if let appid = line?.appid { used.insert(appid) }
            var spec: ShortcutSpec?
            if line == nil, let program {
                let dir = program.lastIndex { $0 == "/" || $0 == "\\" }.map { String(program[...$0]) } ?? ""
                spec = ShortcutSpec(name: game.title, exe: "\"\(program)\"", launchOptions: "-r \(game.titleId)", startDir: "\"\(dir)\"", bundle: program)
            }
            let status: ScanRow.Status = line != nil ? .alreadyInSteam : program == nil ? .noEmulator : .ready
            let icon = game.root.appendingPathComponent("sce_sys/icon0.png")
            return ScanRow(id: "vita-" + game.titleId, title: line?.name ?? game.title, folder: game.root.path, status: status,
                           statusText: status == .noEmulator ? "Locate Vita3K in Settings, under PS Vita." : status == .ready ? game.titleId : "Already in Steam",
                           consoleId: nil, consoleName: "PlayStation Vita", emulator: "vita3k", emulatorChoices: choice,
                           shortcut: spec, appid: line?.appid, iconPath: LocalTrophies.exists(icon) ? icon.path : nil)
        }
        rows += lines.compactMap { line -> ScanRow? in
            guard let appid = line.appid, !used.contains(appid) else { return nil }
            return ScanRow(id: "steam-\(appid)", title: line.name ?? "PS Vita game", folder: (LocalTrophies.unquote(line.exe) as NSString).deletingLastPathComponent,
                           status: .alreadyInSteam, statusText: "Already in Steam", consoleId: nil, consoleName: "PlayStation Vita",
                           emulator: "vita3k", emulatorChoices: choice, appid: appid)
        }
        return rows
    }
}
