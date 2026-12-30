import Foundation

struct RPCS3Settings: Codable, Sendable {
    var directory: String?
    var profile: String?

    init(directory: String? = nil, profile: String? = nil) {
        self.directory = directory
        self.profile = profile
    }

    static func load(_ file: URL?) -> Self {
        guard let file, let bytes = PS3File.read(file) else { return .init() }
        return (try? JSONDecoder().decode(Self.self, from: bytes)) ?? .init()
    }
}

struct RPCS3Game: Sendable {
    let serial, title: String
    let root: URL
    let icon: URL
    let sets: [String: URL]
    var key: String { "rpcs3:" + serial }
    /// What RPCS3 starts.
    var boot: URL { PS3Disc(root)?.image ?? root.appendingPathComponent("USRDIR/EBOOT.BIN") }

    var region: String? {
        guard serial.hasPrefix("B") || serial.hasPrefix("NP") else { return nil }
        return ["U": "North America", "E": "Europe", "J": "Japan", "A": "Asia", "K": "Korea", "H": "Asia"][String(serial.dropFirst(2).prefix(1))]
    }
}

struct RPCS3Library {
    struct Profile: Encodable { let id, name: String }

    let directory, hdd, games: URL
    let profile, language: String
    let registered: [String: String]
    var home: URL { hdd.appendingPathComponent("home") }
    var trophies: URL { home.appendingPathComponent(profile + "/trophy") }

    /// nil for a shell that only starts a launcher script: its own folder says nothing about RPCS3's.
    static func defaultDirectory(exe: String) -> URL? {
        #if os(Windows)
        let name = exe.split { $0 == "/" || $0 == "\\" }.last?.lowercased() ?? ""
        if ["cmd", "cmd.exe", "powershell.exe", "pwsh.exe"].contains(name) || name.hasSuffix(".ps1") { return nil }
        let base = URL(fileURLWithPath: exe).deletingLastPathComponent()
        let portable = base.appendingPathComponent("portable")
        if FileManager.default.fileExists(atPath: portable.path) { return portable }
        if let dir = ProcessInfo.processInfo.environment["RPCS3_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).standardizedFileURL
        }
        return base
        #elseif os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/rpcs3")
        #else
        let home = FileManager.default.homeDirectoryForCurrentUser
        if exe.hasSuffix("/flatpak") { return home.appendingPathComponent(".var/app/net.rpcs3.RPCS3/config/rpcs3") }
        let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"] ?? home.appendingPathComponent(".config").path
        return URL(fileURLWithPath: config).appendingPathComponent("rpcs3")
        #endif
    }

    /// RPCS3 keeps its settings in `config` on Windows and next to `dev_hdd0` elsewhere.
    private static func config(_ name: String, in root: URL) -> [String: String] {
        let modern = root.appendingPathComponent("config/" + name)
        return fields(FileManager.default.fileExists(atPath: modern.path) ? modern : root.appendingPathComponent(name))
    }

    /// How far the console's clock, which dates the trophies, is ahead of this computer's: the game's own settings, else the global ones.
    /// shortcut: ignores a `--config` file in the shortcut and a Clocks Scale other than 100%, handle them if pop-ups go missing there.
    func clockOffset(_ serial: String) -> TimeInterval {
        let key = "Console time offset (s)"
        let value = Self.config("custom_configs/config_\(serial).yml", in: directory)[key] ?? Self.config("config.yml", in: directory)[key]
        return value.flatMap(TimeInterval.init) ?? 0
    }

    init(directory root: URL, profile selected: String? = nil) {
        directory = root
        func config(_ name: String) -> [String: String] { Self.config(name, in: root) }
        let vfs = config("vfs.yml")
        let base = vfs["$(EmulatorDir)"] ?? root.path
        func resolve(_ key: String, _ fallback: String) -> URL {
            let path = (vfs[key] ?? "$(EmulatorDir)" + fallback)
                .replacingOccurrences(of: "$(EmulatorDir)", with: base + "/")
            return URL(fileURLWithPath: path, relativeTo: root.appendingPathComponent("", isDirectory: true)).standardizedFileURL
        }
        hdd = resolve("/dev_hdd0/", "dev_hdd0")
        games = resolve("/games/", "games")
        registered = config("games.yml")
        let active = Self.fields(root.appendingPathComponent("GuiConfigs/persistent_settings.dat"), separator: "=")["active_user"]
        profile = [selected, active].compactMap { $0 }.first(where: Self.validProfile) ?? "00000001"
        let languages = ["Japanese", "English (US)", "French", "Spanish", "German", "Italian", "Dutch", "Portuguese (Portugal)",
                         "Russian", "Korean", "Chinese (Traditional)", "Chinese (Simplified)", "Finnish", "Swedish", "Danish",
                         "Norwegian", "Polish", "Portuguese (Brazil)", "English (UK)", "Turkish"]
        language = String(format: "%02d", languages.firstIndex(of: config("config.yml")["Language"] ?? "") ?? 1)
    }

    // RPCS3 emits scalar paths in games.yml and vfs.yml. Split once, preserving drive letters.
    static func fields(_ file: URL, separator: Character = ":") -> [String: String] {
        guard let bytes = PS3File.read(file), let text = String(data: bytes, encoding: .utf8) else { return [:] }
        func scalar(_ s: Substring) -> String {
            let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.hasPrefix("\""), v.hasSuffix("\"") {
                return (try? JSONDecoder().decode(String.self, from: Data(v.utf8))) ?? String(v.dropFirst().dropLast())
            }
            if v.hasPrefix("'"), v.hasSuffix("'") { return v.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'") }
            return v.components(separatedBy: " #")[0]
        }
        var map = [String: String]()
        for line in text.split(whereSeparator: \.isNewline) {
            let pair = line.split(separator: separator, maxSplits: 1)
            guard pair.count == 2, !line.hasPrefix("#") else { continue }
            let val = scalar(pair[1])
            if !val.isEmpty { map[scalar(pair[0])] = val }
        }
        return map
    }

    static func validProfile(_ s: String) -> Bool {
        s.utf8.count == 8 && s != "00000000" && s.utf8.allSatisfy { (48...57).contains($0) }
    }

    var profiles: [Profile] {
        PS3File.children(home).filter(Self.validProfile).map { id in
            let bytes = PS3File.read(home.appendingPathComponent(id + "/localusername"), limit: 1024)
            let name = bytes.flatMap { String(data: $0, encoding: .utf8) } ?? ""
            return Profile(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// A game's folder, the folder of its disc, its EBOOT.BIN or its disc image.
    func game(at path: URL) -> RPCS3Game? {
        var root = path
        if root.lastPathComponent.uppercased() == "EBOOT.BIN" { root.deleteLastPathComponent() }
        if root.lastPathComponent.uppercased() == "USRDIR" { root.deleteLastPathComponent() }
        if PS3File.exists(root.appendingPathComponent("PS3_GAME/PARAM.SFO")) {
            root.appendPathComponent("PS3_GAME")
        }
        guard let bytes = PS3File.read(root.appendingPathComponent("PARAM.SFO")), let sfo = PS3File.sfo(bytes),
              let serial = sfo["TITLE_ID"], Self.validSerial(serial),
              ["HG", "DG"].contains(sfo["CATEGORY"]), sfo["BOOTABLE"] != "0",
              PS3File.exists(root.appendingPathComponent("USRDIR/EBOOT.BIN")) else { return nil }
        let title = (sfo["TITLE_" + language] ?? sfo["TITLE"] ?? serial).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let localized = root.appendingPathComponent("ICON0_\(language).PNG")
        let icon = PS3File.exists(localized) ? localized : root.appendingPathComponent("ICON0.PNG")
        // Updates can add trophies to a disc which shipped without any.
        let patch = hdd.appendingPathComponent("game/" + serial)
        var roots = [root]
        if patch != root, let bytes = PS3File.read(patch.appendingPathComponent("PARAM.SFO")),
           let update = PS3File.sfo(bytes), update["CATEGORY"] == "GD", update["TITLE_ID"] == serial { roots.append(patch) }
        var sets = [String: URL]()
        for base in roots {
            let folder = base.appendingPathComponent("TROPDIR")
            for id in PS3File.children(folder) where id.range(of: #"^[A-Za-z0-9]{9}_[0-9]{2}$"#, options: .regularExpression) != nil {
                sets[id] = folder.appendingPathComponent(id + "/TROPHY.TRP")
            }
        }
        return RPCS3Game(serial: serial, title: title.isEmpty ? serial : title, root: root, icon: icon, sets: sets)
    }

    static func validSerial(_ id: String) -> Bool {
        id.range(of: #"^[A-Z0-9]{9}$"#, options: .regularExpression) != nil
    }

    func resolve(_ target: String) -> RPCS3Game? {
        let path = target.replacingOccurrences(of: "\\", with: "/")
        let id = path.replacingOccurrences(of: "%RPCS3_GAMEID%:", with: "").split(separator: "/").first.map(String.init) ?? ""
        if path.hasPrefix("%RPCS3_GAMEID%:") || path == id && Self.validSerial(id) {
            guard Self.validSerial(id) else { return nil }
            if let registered = registered[id], let game = game(at: URL(fileURLWithPath: registered)), game.serial == id { return game }
            if let game = game(at: hdd.appendingPathComponent("game/" + id)), game.serial == id { return game }
            return discover().first { $0.serial == id }
        }
        let vfs = path.replacingOccurrences(of: "%RPCS3_VFS%:", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if vfs.hasPrefix("dev_hdd0/game/") { return game(at: hdd.appendingPathComponent(String(vfs.dropFirst(9)))) }
        return game(at: URL(fileURLWithPath: path))
    }

    func discover(folders: [URL] = []) -> [RPCS3Game] {
        var result = [String: RPCS3Game](), visited = Set<String>()
        func visit(_ root: URL, depth: Int) {
            let key = MatchStore.key(root.resolvingSymlinksInPath().standardizedFileURL.path)
            guard visited.insert(key).inserted else { return }
            if let game = game(at: root) {
                if result[game.serial] == nil { result[game.serial] = game }
                return
            }
            guard depth > 0 else { return }
            let names = PS3File.children(root)
            if names.contains("PARAM.SFO") { return }
            for name in names where !name.hasPrefix(".") && name != "dev_hdd0" {
                let child = root.appendingPathComponent(name)
                var dir: ObjCBool = false
                if FileManager.default.fileExists(atPath: child.path, isDirectory: &dir), dir.boolValue || name.lowercased().hasSuffix(".iso") {
                    visit(child, depth: dir.boolValue ? depth - 1 : 0)
                }
            }
        }
        for path in registered.values.sorted() { visit(URL(fileURLWithPath: path), depth: 1) }
        visit(hdd.appendingPathComponent("game"), depth: 1)
        visit(games, depth: 5)
        for folder in folders { visit(folder, depth: 5) }
        return result.values.sorted { ($0.title, $0.serial) < ($1.title, $1.serial) }
    }
}
