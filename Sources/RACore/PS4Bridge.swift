import Foundation

struct PS4Settings: Codable {
    var program, directory, profile, old: String?
    var folders: [String]?

    static func load(_ file: URL?) -> PS4Settings {
        file.flatMap { try? JSONDecoder().decode(PS4Settings.self, from: Data(contentsOf: $0)) } ?? PS4Settings()
    }
}

struct PS4Game { var title, titleId: String; var root: URL }

/// What shadPS4 keeps on disk: where its games are. Read-only.
enum PS4Library {
    static func defaultDirectory(_ program: String?) -> URL? {
        // A "user" folder next to the program makes that install portable.
        if let program {
            let user = URL(fileURLWithPath: program).deletingLastPathComponent().appendingPathComponent("user")
            if LocalTrophies.exists(user) { return user }
        }
        return ProcessInfo.processInfo.environment["APPDATA"].map { URL(fileURLWithPath: $0).appendingPathComponent("shadPS4") }
    }

    /// The game folders set up in shadPS4: config.json (current builds) and config.toml (older ones).
    static func installDirs(_ data: URL) -> [String] {
        var out: [String] = []
        if let bytes = try? Data(contentsOf: data.appendingPathComponent("config.json")),
           let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
           let general = root["General"] as? [String: Any], let dirs = general["install_dirs"] as? [[String: Any]] {
            out += dirs.filter { $0["enabled"] as? Bool != false }.compactMap { $0["path"] as? String }
        }
        if let toml = try? String(contentsOf: data.appendingPathComponent("config.toml"), encoding: .utf8),
           let list = LocalTrophies.matches("installDirs\\s*=\\s*\\[(.*?)\\]", toml).first?[1] {
            // "double quoted" with escapes, or 'literal'.
            out += LocalTrophies.matches("\"((?:[^\"\\\\]|\\\\.)*)\"|'([^']*)'", list)
                .map { $0[1].isEmpty ? $0[2] : $0[1].replacingOccurrences(of: "\\\\", with: "\\") }
        }
        var seen = Set<String>()
        return out.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    static func games(in folders: [String]) -> [PS4Game] {
        var out: [PS4Game] = [], seen = Set<String>()
        func look(_ dir: URL, _ depth: Int) {
            let name = dir.lastPathComponent
            // Updates and mods sit beside their game and aren't games of their own.
            if ["-patch", "-update", "-mods"].contains(where: { name.lowercased().hasSuffix($0) }) { return }
            let sfo = dir.appendingPathComponent("sce_sys/param.sfo")
            if LocalTrophies.exists(dir.appendingPathComponent("eboot.bin")), LocalTrophies.exists(sfo) {
                let info = PS3File.read(sfo).flatMap(PS3File.sfo)
                let id = info?["TITLE_ID"] ?? name
                if seen.insert(dir.path.lowercased()).inserted { out.append(.init(title: info?["TITLE"] ?? name, titleId: id, root: dir)) }
            } else if depth > 0 {
                for child in LocalTrophies.list(dir) { look(dir.appendingPathComponent(child), depth - 1) }
            }
        }
        for folder in folders { look(URL(fileURLWithPath: folder), 2) }
        return out.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}

extension BridgeHandler {
    struct PS4Folder: Encodable { var path: String; var fromEmulator: Bool }
    struct PS4Options: Encodable {
        var program, path, profile, old: String?
        var customProgram, custom: Bool
        var profiles: [String]
        var folders: [PS4Folder]
    }
    /// One change at a time; an empty string goes back to automatic.
    struct PS4Selection: Decodable { var locate, locateOld: Bool?; var program, directory, profile, addFolder, removeFolder: String? }

    var ps4File: URL? { folderFile?.deletingLastPathComponent().appendingPathComponent("shadps4.json") }

    private static func ps4Program(_ settings: PS4Settings, _ shortcuts: [ShortcutLine]) -> String? {
        settings.program ?? shortcuts.lazy.map { LocalTrophies.unquote($0.exe) }.first { isShadPS4($0) }
    }

    static func isShadPS4(_ exe: String) -> Bool {
        LocalTrophies.unquote(exe).split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased().contains("shadps") ?? false
    }

    func ps4Panel(_ shortcut: ShortcutInfo) -> PanelPayload? {
        let settings = PS4Settings.load(ps4File)
        return LocalTrophies.panel(for: shortcut, data: settings.directory.map { URL(fileURLWithPath: $0) }, user: settings.profile)
    }

    func ps4Options(_ shortcuts: [ShortcutLine]) -> PS4Options {
        let settings = PS4Settings.load(ps4File)
        let program = Self.ps4Program(settings, shortcuts)
        let root = settings.directory.map { URL(fileURLWithPath: $0) } ?? PS4Library.defaultDirectory(program)
        let own = settings.folders ?? []
        let theirs = root.map(PS4Library.installDirs) ?? []
        return .init(program: program, path: root?.path, profile: settings.profile, old: settings.old,
                     customProgram: settings.program != nil, custom: settings.directory != nil,
                     profiles: root.map { LocalTrophies.list($0.appendingPathComponent("home")).sorted() } ?? [],
                     folders: theirs.map { .init(path: $0, fromEmulator: true) } + own.filter { !theirs.contains($0) }.map { .init(path: $0, fromEmulator: false) })
    }

    func configurePS4(_ selection: PS4Selection) async throws -> SignInResult {
        guard let file = ps4File else { return .init(error: "No settings directory.") }
        var config = PS4Settings.load(file)
        if selection.locate == true {
            guard let picked = await actions.chooseFile() else { return .init() }
            guard Self.isShadPS4(picked) else { return .init(error: "Choose shadPS4.exe or the shadPS4 launcher.") }
            config.program = picked
        }
        if selection.locateOld == true {
            guard let picked = await actions.chooseFile() else { return .init() }
            guard Self.isShadPS4(picked) else { return .init(error: "Choose the older shadPS4's shadps4.exe.") }
            config.old = picked
        }
        if let program = selection.program, program.isEmpty { config.program = nil }
        if let dir = selection.directory {
            config.directory = dir.isEmpty ? nil : dir
            config.profile = nil
        }
        if let profile = selection.profile { config.profile = profile.isEmpty ? nil : profile }
        if let folder = selection.addFolder, !(config.folders ?? []).contains(folder) { config.folders = (config.folders ?? []) + [folder] }
        if let folder = selection.removeFolder { config.folders?.removeAll { $0 == folder } }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(config).write(to: file, options: .atomic)
        return .init()
    }

    /// Installed PS4 games, ready to add or already in Steam, then any other shadPS4 shortcuts.
    func ps4Rows(_ shortcuts: [ShortcutLine]) -> [ScanRow] {
        let program = Self.ps4Program(PS4Settings.load(ps4File), shortcuts)
        let folders = ps4Options(shortcuts).folders.map(\.path)
        let lines = shortcuts.filter { Self.isShadPS4($0.exe) }
        let normal = { (s: String) in s.replacingOccurrences(of: "\\", with: "/").lowercased() }
        var used = Set<UInt32>()
        let choice = [Choice(id: "shadps4", name: "shadPS4")]

        var rows = PS4Library.games(in: folders).map { game -> ScanRow in
            let eboot = game.root.appendingPathComponent("eboot.bin").path
            let line = lines.first { line in
                LocalTrophies.tokens(line.launchOptions).contains { normal($0) == normal(eboot) || $0.uppercased() == game.titleId }
            }
            if let appid = line?.appid { used.insert(appid) }
            var spec: ShortcutSpec?
            if line == nil, let program {
                #if os(Windows)
                let path = eboot.replacingOccurrences(of: "/", with: "\\")
                #else
                let path = eboot
                #endif
                let name = program.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { $0.lowercased() } ?? ""
                let dir = program.lastIndex { $0 == "/" || $0 == "\\" }.map { String(program[...$0]) } ?? ""
                // The launcher needs -d to start the game with its default version instead of opening its window.
                spec = ShortcutSpec(name: game.title, exe: "\"\(program)\"", launchOptions: (name.contains("launcher") ? "-d " : "") + "-g \"\(path)\"",
                                    startDir: "\"\(dir)\"", bundle: program)
            }
            let status: ScanRow.Status = line != nil ? .alreadyInSteam : program == nil ? .noEmulator : .ready
            let icon = game.root.appendingPathComponent("sce_sys/icon0.png")
            return ScanRow(id: "ps4-" + game.root.path, title: line?.name ?? game.title, folder: game.root.path, status: status,
                           statusText: status == .noEmulator ? "Locate shadPS4 in Settings, under PlayStation 4." : status == .ready ? game.titleId : "Already in Steam",
                           consoleId: nil, consoleName: "PlayStation 4", emulator: "shadps4", emulatorChoices: choice,
                           shortcut: spec, appid: line?.appid, iconPath: LocalTrophies.exists(icon) ? icon.path : nil)
        }
        rows += lines.compactMap { line -> ScanRow? in
            guard let appid = line.appid, !used.contains(appid) else { return nil }
            return ScanRow(id: "steam-\(appid)", title: line.name ?? "PlayStation 4 game", folder: (LocalTrophies.unquote(line.exe) as NSString).deletingLastPathComponent,
                           status: .alreadyInSteam, statusText: "Already in Steam", consoleId: nil, consoleName: "PlayStation 4",
                           emulator: "shadps4", emulatorChoices: choice, appid: appid)
        }
        return rows
    }
}
