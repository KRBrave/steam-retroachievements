import Foundation

struct XboxSettings: Codable {
    var program, directory, profile: String?
    var folders: [String]?

    static func load(_ file: URL?) -> XboxSettings {
        file.flatMap { try? JSONDecoder().decode(XboxSettings.self, from: Data(contentsOf: $0)) } ?? XboxSettings()
    }
}

struct X360Game { var title, titleId: String; var path: URL }

/// Xbox 360 games and Xenia's achievement files. Read-only. Numbers on the console are big-endian.
enum XboxLibrary {
    static func isXenia(_ exe: String) -> Bool {
        LocalTrophies.unquote(exe).split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased().contains("xenia") ?? false
    }

    private static func be(_ b: [UInt8], _ at: Int, _ n: Int) -> UInt64 {
        guard at >= 0, at + n <= b.count else { return 0 }
        return b[at..<at + n].reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func utf16(_ b: [UInt8], _ at: inout Int) -> String {
        var units: [UInt16] = []
        while at + 1 < b.count {
            let unit = UInt16(b[at]) << 8 | UInt16(b[at + 1])
            at += 2
            if unit == 0 { break }
            units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
    }

    // MARK: - Title ids

    private static func read(_ file: FileHandle, _ offset: UInt64, _ count: Int) -> [UInt8] {
        guard (try? file.seek(toOffset: offset)) != nil, let data = try? file.read(upToCount: count) else { return [] }
        return [UInt8](data)
    }

    /// The title id (and, for a packaged game, its name) from a .xex, a packaged game or a disc image.
    static func identify(_ path: URL) -> (id: String, title: String?)? {
        guard let file = try? FileHandle(forReadingFrom: path) else { return nil }
        defer { try? file.close() }
        let magic = String(decoding: read(file, 0, 4), as: UTF8.self)
        if magic == "XEX2" { return xexTitleId(file, at: 0).map { ($0, nil) } }
        if ["CON ", "LIVE", "PIRS"].contains(magic) {
            let header = read(file, 0, 0x520)
            // Installed games, disc games on the drive and arcade titles; not saves or add-ons.
            guard [0x4000, 0x7000, 0xD0000].contains(be(header, 0x344, 4)) else { return nil }
            var at = 0x411
            let name = utf16(header, &at)
            return (String(format: "%08X", UInt32(be(header, 0x360, 4))), name.isEmpty ? nil : name)
        }
        guard path.pathExtension.lowercased() == "iso", let start = defaultXex(file) else { return nil }
        return xexTitleId(file, at: start).map { ($0, nil) }
    }

    private static func xexTitleId(_ file: FileHandle, at start: UInt64) -> String? {
        let header = read(file, start, 24)
        guard header.count == 24, String(decoding: header[0..<4], as: UTF8.self) == "XEX2" else { return nil }
        let count = min(Int(be(header, 20, 4)), 256)
        let entries = read(file, start + 24, count * 8)
        for i in 0..<count where be(entries, i * 8, 4) == 0x00040006 {  // execution info
            let info = read(file, start + be(entries, i * 8 + 4, 4), 24)
            return info.count == 24 ? String(format: "%08X", UInt32(be(info, 12, 4))) : nil
        }
        return nil
    }

    /// Where default.xex starts inside a disc image (XDVDFS; its numbers are little-endian).
    private static func defaultXex(_ file: FileHandle) -> UInt64? {
        let le = { (b: [UInt8], at: Int, n: Int) -> Int in
            at + n <= b.count ? (0..<n).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } : 0
        }
        for base: UInt64 in [0, 0xFD90000, 0x2080000, 0x18300000] {
            let volume = read(file, base + 0x10000, 32)
            guard volume.count == 32, String(decoding: volume[0..<20], as: UTF8.self) == "MICROSOFT*XBOX*MEDIA" else { continue }
            let root = read(file, base + UInt64(le(volume, 20, 4)) * 2048, min(le(volume, 24, 4), 1 << 20))
            var pending = [0], visited = Set<Int>()
            while let at = pending.popLast() {
                guard at + 14 <= root.count, visited.insert(at).inserted else { continue }
                let length = Int(root[at + 13])
                if at + 14 + length <= root.count, String(decoding: root[at + 14..<at + 14 + length], as: UTF8.self).lowercased() == "default.xex" {
                    return base + UInt64(le(root, at + 4, 4)) * 2048
                }
                for side in [le(root, at, 2), le(root, at + 2, 2)] where side != 0 && side != 0xFFFF { pending.append(side * 4) }
            }
        }
        return nil
    }

    static func games(in folders: [String]) -> [X360Game] {
        var out: [X360Game] = [], seen = Set<String>()
        func look(_ dir: URL, _ depth: Int) {
            let names = LocalTrophies.list(dir)
            let xex = names.first { $0.lowercased() == "default.xex" }
            for name in names.sorted() {
                let path = dir.appendingPathComponent(name)
                var isFolder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path.path, isDirectory: &isFolder) else { continue }
                if isFolder.boolValue {
                    // An extracted game keeps everything below the folder of its default.xex.
                    if depth > 0, xex == nil { look(path, depth - 1) }
                    continue
                }
                let ext = path.pathExtension.lowercased()
                guard name == xex || ext == "iso" || ext.isEmpty, let found = identify(path) else { continue }
                let fallback = name == xex ? dir.lastPathComponent : path.deletingPathExtension().lastPathComponent
                if seen.insert(path.path.lowercased()).inserted { out.append(.init(title: found.title ?? fallback, titleId: found.id, path: path)) }
            }
        }
        for folder in folders { look(URL(fileURLWithPath: folder), 4) }
        return out.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    // MARK: - Achievements

    /// Xenia's content folders: the chosen one, else next to a portable Xenia or in Documents.
    static func contentFolders(_ chosen: String?, _ program: String?, home: String? = ProcessInfo.processInfo.environment["USERPROFILE"]) -> [URL] {
        if let chosen { return [URL(fileURLWithPath: chosen)] }
        var out: [URL] = []
        if let program { out.append(URL(fileURLWithPath: program).deletingLastPathComponent().appendingPathComponent("content")) }
        if let home { out.append(URL(fileURLWithPath: home).appendingPathComponent("Documents/Xenia/content")) }
        return out.filter(LocalTrophies.exists)
    }

    static func profiles(_ content: [URL]) -> [String] {
        Set(content.flatMap(LocalTrophies.list).filter { $0.count == 16 && $0 != "0000000000000000" && UInt64($0, radix: 16) != nil }).sorted()
    }

    /// The achievement file of whoever played the title last.
    static func gpd(_ content: [URL], titleId: String, profile: String?) -> URL? {
        content.flatMap { root in
            profiles([root]).filter { profile == nil || $0 == profile }
                .map { root.appendingPathComponent("\($0)/FFFE07D1/00010000/\($0)/\(titleId).gpd") }
        }.filter(LocalTrophies.exists).max { LocalTrophies.modified($0) < LocalTrophies.modified($1) }
    }

    /// An XDBF file: the game's name and its achievements with their pictures.
    static func achievements(_ data: Data, titleId: String = "") -> (title: String, list: [LocalTrophies.Trophy])? {
        let b = [UInt8](data)
        guard b.count >= 24, be(b, 0, 4) == 0x58444246 else { return nil }
        let slots = Int(be(b, 8, 4)), used = Int(be(b, 12, 4)), free = Int(be(b, 16, 4))
        guard used <= slots, slots <= 100_000, free <= 100_000 else { return nil }
        let start = 24 + slots * 18 + free * 8
        var title = "", images: [UInt64: Data] = [:], found: [(LocalTrophies.Trophy, UInt64)] = []
        for i in 0..<used {
            let e = 24 + i * 18
            let section = be(b, e, 2), id = be(b, e + 2, 8), offset = start + Int(be(b, e + 10, 4)), size = Int(be(b, e + 14, 4))
            guard size > 0, offset >= start, offset + size <= b.count else { continue }
            let entry = Array(b[offset..<offset + size])
            if section == 2 { images[id] = Data(entry) }
            if section == 5, id == 0x8000 { var at = 0; title = utf16(entry, &at) }
            // The same section also holds sync lists; an achievement starts with its own size.
            guard section == 1, size >= 28, be(entry, 0, 4) == 28 else { continue }
            let flags = be(entry, 16, 4), time = be(entry, 20, 8)
            let earned = flags & 0x20000 != 0
            var at = 28
            let name = utf16(entry, &at), done = utf16(entry, &at), todo = utf16(entry, &at)
            let trophy = LocalTrophies.Trophy(
                id: Int(be(entry, 4, 4)), name: name, detail: earned || flags & 8 == 0 ? done : todo, grade: "",
                hidden: flags & 8 == 0,  // without "show unachieved" the console keeps it secret until earned
                unlockedAt: earned ? max(0, Int(time / 10_000_000) - 11_644_473_600) : nil,
                icon: URL(fileURLWithPath: "/"), points: Int(be(entry, 12, 4)))
            found.append((trophy, be(entry, 8, 4)))
        }
        let list = found.map { pair -> LocalTrophies.Trophy in
            var trophy = pair.0
            trophy.iconData = images[pair.1]
            // Xenia saves a picture only once it's earned; Microsoft's server has them all, by the same number.
            if trophy.iconData == nil, !titleId.isEmpty {
                trophy.remoteIcon = "https://image-ssl.xboxlive.com/global/t.\(titleId.lowercased())/ach/0/\(String(pair.1, radix: 16))"
            }
            return trophy
        }
        return (title, list.sorted { $0.id < $1.id })
    }
}

extension BridgeHandler {
    struct XboxOptions: Encodable {
        var program, path, profile: String?
        var customProgram, custom: Bool
        var profiles, folders: [String]
    }
    /// One change at a time; an empty string goes back to automatic.
    struct XboxSelection: Decodable { var locate: Bool?; var program, directory, profile, addFolder, removeFolder: String? }

    private var xboxFile: URL? { folderFile?.deletingLastPathComponent().appendingPathComponent("xenia.json") }

    private func xbox(_ shortcuts: [ShortcutLine]) -> (settings: XboxSettings, program: String?) {
        let settings = XboxSettings.load(xboxFile)
        return (settings, settings.program ?? shortcuts.lazy.map { LocalTrophies.unquote($0.exe) }.first { XboxLibrary.isXenia($0) })
    }

    /// nil when the shortcut doesn't start Xenia.
    func xboxPanel(_ shortcut: ShortcutInfo) -> PanelPayload? {
        guard XboxLibrary.isXenia(shortcut.exe) else { return nil }
        let settings = XboxSettings.load(xboxFile)
        let fail = { (message: String) -> PanelPayload in
            var out = PanelPayload(state: .error)
            out.message = message
            return out
        }
        let file = LocalTrophies.tokens(shortcut.launchOptions).map { URL(fileURLWithPath: $0) }.first { LocalTrophies.exists($0) }
        guard let file, let found = XboxLibrary.identify(file) else {
            return fail("Couldn't read this Xbox 360 game. Put the path to its .iso, default.xex or game package in the Launch Options.")
        }
        let content = XboxLibrary.contentFolders(settings.directory, LocalTrophies.unquote(shortcut.exe))
        guard let gpd = XboxLibrary.gpd(content, titleId: found.id, profile: settings.profile),
              let data = PS3File.read(gpd, limit: 64 << 20), let parsed = XboxLibrary.achievements(data, titleId: found.id) else {
            return fail("No Xbox 360 achievements saved yet. Start the game once in Xenia Canary, signed in to a profile.")
        }
        guard !parsed.list.isEmpty else {
            var out = PanelPayload(state: .noSet)
            out.message = "This Xbox 360 game has no achievements."
            return out
        }
        let number = (Int(found.id, radix: 16) ?? 1) % 100_000
        let title = parsed.title.isEmpty ? found.title ?? found.id : parsed.title
        return LocalTrophies.payload([.init(npId: "XBOX" + String(format: "%05d", number), title: title, trophies: parsed.list)], console: "Xbox 360")
    }

    func xboxOptions(_ shortcuts: [ShortcutLine]) -> XboxOptions {
        let (settings, program) = xbox(shortcuts)
        let content = XboxLibrary.contentFolders(settings.directory, program)
        return .init(program: program, path: content.first?.path, profile: settings.profile,
                     customProgram: settings.program != nil, custom: settings.directory != nil,
                     profiles: XboxLibrary.profiles(content), folders: settings.folders ?? [])
    }

    func configureXbox(_ selection: XboxSelection) async throws -> SignInResult {
        guard let file = xboxFile else { return .init(error: "No settings directory.") }
        var config = XboxSettings.load(file)
        if selection.locate == true {
            guard let picked = await actions.chooseFile() else { return .init() }
            guard XboxLibrary.isXenia(picked) else { return .init(error: "Choose xenia_canary.exe.") }
            config.program = picked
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

    /// Games in the chosen folders, ready to add or already in Steam, then any other Xenia shortcuts.
    func xboxRows(_ shortcuts: [ShortcutLine]) -> [ScanRow] {
        let (settings, program) = xbox(shortcuts)
        let lines = shortcuts.filter { XboxLibrary.isXenia($0.exe) }
        let normal = { (s: String) in s.replacingOccurrences(of: "\\", with: "/").lowercased() }
        var used = Set<UInt32>()
        let choice = [Choice(id: "xenia", name: "Xenia")]

        var rows = XboxLibrary.games(in: settings.folders ?? []).map { game -> ScanRow in
            let line = lines.first { line in LocalTrophies.tokens(line.launchOptions).contains { normal($0) == normal(game.path.path) } }
            if let appid = line?.appid { used.insert(appid) }
            var spec: ShortcutSpec?
            if line == nil, let program {
                #if os(Windows)
                let path = game.path.path.replacingOccurrences(of: "/", with: "\\")
                #else
                let path = game.path.path
                #endif
                let dir = program.lastIndex { $0 == "/" || $0 == "\\" }.map { String(program[...$0]) } ?? ""
                spec = ShortcutSpec(name: game.title, exe: "\"\(program)\"", launchOptions: "\"\(path)\"", startDir: "\"\(dir)\"", bundle: program)
            }
            let status: ScanRow.Status = line != nil ? .alreadyInSteam : program == nil ? .noEmulator : .ready
            return ScanRow(id: "x360-" + game.path.path, title: line?.name ?? game.title, folder: game.path.deletingLastPathComponent().path, status: status,
                           statusText: status == .noEmulator ? "Locate Xenia in Settings, under Xbox 360." : status == .ready ? game.titleId : "Already in Steam",
                           consoleId: nil, consoleName: "Xbox 360", emulator: "xenia", emulatorChoices: choice, shortcut: spec, appid: line?.appid)
        }
        rows += lines.compactMap { line -> ScanRow? in
            guard let appid = line.appid, !used.contains(appid) else { return nil }
            return ScanRow(id: "steam-\(appid)", title: line.name ?? "Xbox 360 game", folder: (LocalTrophies.unquote(line.exe) as NSString).deletingLastPathComponent,
                           status: .alreadyInSteam, statusText: "Already in Steam", consoleId: nil, consoleName: "Xbox 360",
                           emulator: "xenia", emulatorChoices: choice, appid: appid)
        }
        return rows
    }
}
