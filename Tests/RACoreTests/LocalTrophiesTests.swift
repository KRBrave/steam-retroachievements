import Foundation
import Testing
@testable import RACore

private func write(_ text: Data, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url)
}

private let conf = Data("""
<trophyconf><title-name>Test &amp; Game</title-name>
<trophy id="000" hidden="yes" ttype="P"><name>Secret</name><detail>d</detail></trophy>
<trophy id="001" hidden="no" ttype="B"><name>First</name><detail>Do it</detail></trophy>
</trophyconf>
""".utf8)

private func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

@Test func readsShadPs4Trophies() throws {
    let root = temp()
    try write(Data(), root.appendingPathComponent("game/eboot.bin"))
    try write(Data("\0\u{1}NPWR00002_00\0".utf8), root.appendingPathComponent("game/sce_sys/npbind.dat"))
    let data = root.appendingPathComponent("shadPS4")
    try write(conf, data.appendingPathComponent("trophy/NPWR00002_00/Xml/TROP.XML"))
    try write(Data(#"<trophyconf><trophy id="001" ttype="B" unlockstate="true" timestamp="2000"/></trophyconf>"#.utf8),
              data.appendingPathComponent("home/1000/trophy/NPWR00002_00.xml"))
    let shortcut = ShortcutInfo(appid: 2, name: "g", exe: root.appendingPathComponent("shadPS4.exe").path,
                                launchOptions: "-g \"\(root.appendingPathComponent("game/eboot.bin").path)\"")
    let panel = try #require(LocalTrophies.panel(for: shortcut, appData: root.path))
    #expect(panel.summary?.percent == 50)
    #expect(panel.achievements.first?.unlockedAt == 2000)
}

@Test func readsOldShadPs4Trophies() throws {
    let root = temp()
    let xml = #"<trophyconf><title-name>Old</title-name><trophy id="000" ttype="B" unlockstate="true" timestamp="3000"><name>A</name><detail>b</detail></trophy></trophyconf>"#
    try write(Data(xml.utf8), root.appendingPathComponent("user/game_data/CUSA00003/TrophyFiles/trophy00/Xml/TROP.XML"))
    let shortcut = ShortcutInfo(appid: 4, name: "g", exe: root.appendingPathComponent("shadPS4.exe").path, launchOptions: "-g CUSA00003")
    let panel = try #require(LocalTrophies.panel(for: shortcut, appData: nil))
    #expect(panel.achievements.first?.unlockedAt == 3000)
}

@Test func translatesTrophyText() async throws {
    let translator = TrophyTranslator(file: nil) { _ in Data(#"[[["Game\n","x"],["Title\n","y"],["Text","z"]],null,"ja"]"#.utf8) }
    var panel = PanelPayload(state: "matched")
    panel.achievements = [.init(id: 1, title: "題", description: "文", points: 0, badgeURL: "", unlocked: false, hardcore: false,
                                unlockedText: nil, rarityText: nil, unlockedDay: nil, rarity: nil, unlockedAt: nil, missable: false)]
    panel.game = .init(id: -1, title: "ゲーム", consoleName: "PlayStation 3", iconURL: "", raURL: "", details: [])
    let out = await translator.translate(panel)
    #expect(out.game?.title == "Game")
    #expect(out.achievements.first?.title == "Title")
    #expect(out.achievements.first?.description == "Text")
}

@Test func usesMyMemoryWhenGoogleRefuses() async throws {
    let translator = TrophyTranslator(file: nil) { request in
        if request.url?.host == "translate.googleapis.com" { throw URLError(.badServerResponse) }
        return Data(#"{"responseStatus":200,"responseData":{"translatedText":"Title"}}"#.utf8)
    }
    var panel = PanelPayload(state: "matched")
    panel.game = .init(id: -1, title: "ゲーム", consoleName: "PlayStation 3", iconURL: "", raURL: "", details: [])
    let out = await translator.translate(panel)
    #expect(out.game?.title == "Title")
    #expect(out.translationNote == nil)
}

@Test func keepsTrophySetsApart() {
    let trophy = LocalTrophies.Trophy(id: 0, name: "A", detail: "", grade: "B", hidden: false, unlockedAt: nil, icon: temp())
    let panel = LocalTrophies.payload([.init(npId: "NPWR00001_00", title: "One", trophies: [trophy]),
                                       .init(npId: "NPWR00002_00", title: "Two", trophies: [trophy])])
    #expect(panel.game?.title == "One")
    #expect(panel.subsets.map { $0.game?.title } == ["Two"])
    #expect(panel.subsets.first?.achievements.first?.id == 1000)
}

@Test func findsShadPs4Games() throws {
    let root = temp()
    for name in ["CUSA00001", "CUSA00001-patch"] {
        try write(Data(), root.appendingPathComponent("games/\(name)/eboot.bin"))
        try write(Data(), root.appendingPathComponent("games/\(name)/sce_sys/param.sfo"))
    }
    let games = root.appendingPathComponent("games").path
    let json = try JSONSerialization.data(withJSONObject: ["General": ["install_dirs": [["path": games, "enabled": true]]]])
    try write(json, root.appendingPathComponent("data/config.json"))
    let dirs = PS4Library.installDirs(root.appendingPathComponent("data"))
    #expect(dirs == [games])
    #expect(PS4Library.games(in: dirs).map(\.titleId) == ["CUSA00001"])
}

@Test func readsVita3KTrophies() throws {
    let data = temp()
    let app = data.appendingPathComponent("ux0/app/PCSE00001/sce_sys")
    try write(Data(), app.appendingPathComponent("param.sfo"))
    try write(Data(), app.appendingPathComponent("trophy/NPWR00007_00/TROPHY.TRP"))
    let user = data.appendingPathComponent("ux0/user/00/trophy")
    try write(conf, user.appendingPathComponent("conf/NPWR00007_00/TROP.SFM"))
    // Trophy 1 unlocked at Unix time 1234.
    var save = [UInt8](repeating: 0, count: 48 + 128 * 12)
    save.replaceSubrange(0..<4, with: [0x9A, 0x81, 0xD5, 0x12])
    save[4] = 0b10
    let time = save.count - 128 * 12 + 8
    save.replaceSubrange(time..<time + 2, with: [0xD2, 0x04])
    try write(Data(save), user.appendingPathComponent("data/NPWR00007_00/TROPUSR.DAT"))

    #expect(VitaLibrary.games(data).map(\.titleId) == ["PCSE00001"])
    #expect(VitaLibrary.titleId("-r PCSE00001") == "PCSE00001")
    let sets = VitaLibrary.sets(data, titleId: "PCSE00001", user: nil)
    #expect(sets.first?.trophies.first { $0.id == 1 }?.unlockedAt == 1234)
    #expect(sets.first?.trophies.first { $0.id == 0 }?.unlockedAt == nil)
}

@Test func leavesOtherShortcutsAlone() {
    #expect(LocalTrophies.panel(for: ShortcutInfo(appid: 3, name: "g", exe: "retroarch.exe", launchOptions: "")) == nil)
}
