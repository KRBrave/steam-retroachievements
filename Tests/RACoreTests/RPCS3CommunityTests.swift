import Foundation
import Testing
@testable import RACore

private let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
private let listed = #"{"return_code":0,"results":{"BLUS12345":{"title":"Cube","wiki-id":1079,"status":"Playable","date":"2020-05-02","thread":181087}}}"#
private let similar = #"{"return_code":2,"search_term":"Cube","results":{"BLUS99999":{"title":"Cube 2","wiki-id":7,"status":"Ingame","date":"2020-05-02","thread":8}}}"#

private func write(_ data: Data, _ root: URL, _ path: String) throws {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

/// A PS3 game in a folder, the shortcut that starts it, and an app that reaches rpcs3.net through `transport`.
private struct Setup {
    let dir = tempDir()
    var game: URL { dir.appendingPathComponent("Cube/PS3_GAME") }
    var shortcut: ShortcutInfo {
        ShortcutInfo(appid: 5, name: "PS3", exe: "\"\(dir.path)/rpcs3.exe\"", launchOptions: "--no-gui \"\(game.path)/USRDIR/EBOOT.BIN\"")
    }

    init() throws {
        try write(sfo("DG", "BLUS12345"), game, "PARAM.SFO")
        try write(Data([1]), game, "USRDIR/EBOOT.BIN")
    }

    func bridge(_ transport: any HTTPTransport) async throws -> BridgeHandler {
        let bridge = BridgeHandler(services: { nil }, actions: .init(), push: { _ in }, installed: { Installed(emulators: [:], coresDirectories: []) },
                                   folderFile: dir.appendingPathComponent("app/rom-folder.txt"), rpcs3: transport)
        _ = try await bridge.configurePS3(.init(directory: dir.path))
        return bridge
    }

    func about(_ bridge: BridgeHandler, fetch: Bool) async throws -> PS3About {
        struct Params: Encodable { var shortcut: ShortcutInfo; var fetch: Bool }
        return try JSONDecoder().decode(PS3About.self, from: try await bridge.handle(method: "ps3About", params: JSONEncoder().encode(Params(shortcut: shortcut, fetch: fetch))))
    }

    func picture(_ bridge: BridgeHandler, _ index: Int) async throws -> String? {
        struct Params: Encodable { var shortcut: ShortcutInfo; var index: Int }
        return try JSONDecoder().decode(String?.self, from: try await bridge.handle(method: "ps3Picture", params: JSONEncoder().encode(Params(shortcut: shortcut, index: index))))
    }

    func remove() { try? FileManager.default.removeItem(at: dir) }
}

@Test func ps3StatusIsLocalAndLinksComeFromRPCS3sSite() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    try write(Data(#"{"return_code":0,"results":{"BLUS12345":{"status":"Ingame","date":"2019-03-04","update":"","patchsets":[]}}}"#.utf8), setup.dir, "GuiConfigs/compat_database.dat")
    let transport = FakeTransport { _ in (Data(listed.utf8), 200) }, bridge = try await setup.bridge(transport)

    let first = try await setup.about(bridge, fetch: false)
    #expect(first.status == "Ingame" && first.day?.contains("2019") == true && first.url == "https://rpcs3.net/compatibility?g=BLUS12345")
    #expect(first.at.map { Calendar.current.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: Double($0))) } == DateComponents(year: 2019, month: 3, day: 4))
    #expect(first.forumURL == nil && first.wikiURL == nil && first.stale && transport.urls.isEmpty)

    let second = try await setup.about(bridge, fetch: true)
    #expect(second.forumURL == "https://forums.rpcs3.net/thread-181087.html" && second.wikiURL == "https://wiki.rpcs3.net/index.php?curid=1079")
    #expect(second.status == "Playable" && !second.stale)   // the site is newer than the copy RPCS3 downloaded
    #expect(transport.urls.map(\.absoluteString) == ["https://rpcs3.net/compatibility?api=v1&g=BLUS12345"])
    // Saved: the next visit has it all, and nothing to ask.
    #expect(try await setup.about(bridge, fetch: false) == second)
    #expect(transport.urls.count == 1)
}

@Test(arguments: ["not json", #"{"results":[]}"#, #"{"results":{"BLUS99999":{"status":"Playable","date":"2020-05-02"}}}"#, nil])
func ps3StatusFallsBackToTheSite(list: String?) async throws {
    let setup = try Setup()
    defer { setup.remove() }
    if let list { try write(Data(list.utf8), setup.dir, "GuiConfigs/compat_database.dat") }
    let bridge = try await setup.bridge(FakeTransport { _ in (Data(listed.utf8), 200) })
    #expect(try await setup.about(bridge, fetch: false) == PS3About(stale: true))
    let about = try await setup.about(bridge, fetch: true)
    #expect(about.status == "Playable" && about.day?.contains("2020") == true && about.forumURL != nil)
}

@Test(arguments: [similar, #"{"return_code":1}"#])
func ps3AnotherGamesAnswerIsNotThisOnes(answer: String) async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let transport = FakeTransport { _ in (Data(answer.utf8), 200) }, bridge = try await setup.bridge(transport)
    #expect(try await setup.about(bridge, fetch: true) == PS3About(stale: false))
    #expect(try await setup.about(bridge, fetch: false) == PS3About(stale: false))   // "not listed" is remembered too
}

@Test func ps3LinksNeedAnID() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let odd = #"{"return_code":0,"results":{"BLUS12345":{"wiki-id":null,"status":"Playable","date":"soon","thread":"1/../../evil"}}}"#
    let about = try await setup.about(setup.bridge(FakeTransport { _ in (Data(odd.utf8), 200) }), fetch: true)
    #expect(about.status == "Playable" && about.at == nil && about.day == nil && about.forumURL == nil && about.wikiURL == nil)
}

@Test func ps3FailedLookupsAreNotSavedAndKeepTheLastAnswer() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let failures: [any HTTPTransport] = [ThrowingTransport(), FakeTransport { _ in (Data(listed.utf8), 403) }, FakeTransport { _ in (Data("<html>Just a moment...</html>".utf8), 200) },
                                         FakeTransport { _ in (Data(#"{"return_code":-1}"#.utf8), 200) }]
    for transport in failures {
        #expect(try await setup.about(setup.bridge(transport), fetch: true) == PS3About(stale: true))
    }
    // An answer older than a week is shown, asked for again, and outlives a failure.
    let saved = PS3Listing(status: "Playable", date: "2020-05-02", thread: 3, wiki: 4)
    DiskCache(directory: setup.dir.appendingPathComponent("app/cache")).put("rpcs3-BLUS12345", saved, savedAt: Date(timeIntervalSinceNow: -8 * 86_400))
    for transport in failures {
        let about = try await setup.about(setup.bridge(transport), fetch: true)
        #expect(about.stale && about.status == "Playable" && about.forumURL == "https://forums.rpcs3.net/thread-3.html")
    }
}

@Test func ps3LinksMayOpenRPCS3sSitesOnly() {
    for url in ["https://rpcs3.net/compatibility?g=BLUS12345", "https://forums.rpcs3.net/thread-1.html", "https://wiki.rpcs3.net/index.php?curid=1"] {
        #expect(BridgeRouter.isAllowedExternalURL(url))
        #expect(!BridgeRouter.isAllowedExternalURL(url.replacingOccurrences(of: "https", with: "http")))
        #expect(!BridgeRouter.isAllowedExternalURL(url.replacingOccurrences(of: "rpcs3.net", with: "rpcs3.net.evil.example")))
    }
    #expect(!BridgeRouter.isAllowedExternalURL("https://other.rpcs3.net/") && !BridgeRouter.isAllowedExternalURL("https://evilrpcs3.net/"))
}

@Test func ps3PicturesAreTheGamesArtworkAndItsNewestScreenshots() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let bridge = try await setup.bridge(ThrowingTransport())
    for index in 0...1 { #expect(try await setup.picture(bridge, index) == nil) }

    func shot(_ name: String, _ byte: UInt8, age: Double, game: String = "BLUS12345", data: Data? = nil) throws {
        try write(data ?? png + [byte], setup.dir, "screenshots/\(game)/\(name)")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: setup.dir.appendingPathComponent("screenshots/\(game)/\(name)").path)
    }
    try write(png, setup.game, "PIC1.PNG")
    for i in 1...6 { try shot("BLUS12345_\(9 - i).png", UInt8(i), age: Double(i) * 60) }
    try shot("BLUS12345_new.png", 0, age: 1, data: Data("not a picture".utf8))
    try shot("BLUS12345_big.png", 0, age: 2, data: png + Data(count: 8 << 20))
    try shot("notes.txt", 0, age: 3)
    try shot("BLUS99999_1.png", 0, age: 4, game: "BLUS99999")
    #expect(try await setup.picture(bridge, 0) == PS3File.png(png))
    for i in 1...4 { #expect(try await setup.picture(bridge, i) == PS3File.png(png + [UInt8(i)])) }
    for index in [-1, 5, 6, Int.max] { #expect(try await setup.picture(bridge, index) == nil) }
}

@Test func ps3ArtworkIsReadFromADiscImage() async throws {
    let setup = try Setup()
    defer { setup.remove() }
    let image = setup.dir.appendingPathComponent("Cube.iso")
    try iso(["PS3_GAME/PARAM.SFO": sfo("DG", "BLUS12345"), "PS3_GAME/PIC1.PNG": png, "PS3_GAME/USRDIR/EBOOT.BIN": Data([1])]).write(to: image)
    let bridge = try await setup.bridge(ThrowingTransport())
    struct Params: Encodable { var shortcut: ShortcutInfo; var index = 0 }
    let shortcut = ShortcutInfo(appid: 5, name: "PS3", exe: setup.shortcut.exe, launchOptions: "--no-gui \"\(image.path)\"")
    let reply = try await bridge.handle(method: "ps3Picture", params: JSONEncoder().encode(Params(shortcut: shortcut)))
    #expect(try JSONDecoder().decode(String?.self, from: reply) == PS3File.png(png))
}
