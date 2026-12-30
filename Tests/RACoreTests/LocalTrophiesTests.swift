import Foundation
import Testing
@testable import RACore

private func write(_ text: Data, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url)
}

private func be(_ value: UInt64, _ bytes: Int) -> [UInt8] {
    (0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

/// One unlocked trophy (id 1) at Unix time 1000.
private func tropusr() -> Data {
    var b = be(0x818F54AD, 4) + be(0, 4) + be(1, 4) + be(0, 4) + [UInt8](repeating: 0, count: 32)
    b += be(6, 4) + be(0x60, 4) + be(1, 4) + be(1, 4) + be(80, 8) + be(0, 8)
    let tick: UInt64 = (62_135_596_800 + 1000) * 1_000_000
    b += be(6, 4) + be(0x60, 4) + be(0, 4) + be(0, 4) + be(1, 4) + be(1, 4) + be(0, 8) + be(tick, 8) + be(tick, 8) + [UInt8](repeating: 0, count: 64)
    return Data(b)
}

private let conf = Data("""
<trophyconf><title-name>Test &amp; Game</title-name>
<trophy id="000" hidden="yes" ttype="P"><name>Secret</name><detail>d</detail></trophy>
<trophy id="001" hidden="no" ttype="B"><name>First</name><detail>Do it</detail></trophy>
</trophyconf>
""".utf8)

private func temp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }

@Test func readsRpcs3Trophies() throws {
    let root = temp()
    try write(Data(), root.appendingPathComponent("disc/PS3_GAME/USRDIR/EBOOT.BIN"))
    try write(Data(), root.appendingPathComponent("disc/PS3_GAME/TROPDIR/NPWR00001_00/TROPHY.TRP"))
    let user = root.appendingPathComponent("dev_hdd0/home/00000001/trophy/NPWR00001_00")
    try write(conf, user.appendingPathComponent("TROPCONF.SFM"))
    try write(tropusr(), user.appendingPathComponent("TROPUSR.DAT"))
    let shortcut = ShortcutInfo(appid: 1, name: "g", exe: "\"\(root.appendingPathComponent("rpcs3.exe").path)\"",
                                launchOptions: "--no-gui \"\(root.appendingPathComponent("disc/PS3_GAME/USRDIR/EBOOT.BIN").path)\"")
    let panel = try #require(LocalTrophies.panel(for: shortcut))
    #expect(panel.state == "matched")
    #expect(panel.game?.title == "Test & Game")
    #expect(panel.achievements.map(\.title) == ["First", "Hidden trophy"])
    #expect(panel.achievements.first?.unlockedAt == 1000)
}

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

@Test func saysWhenAPs3GameHasNoTrophies() throws {
    let root = temp()
    try write(Data(), root.appendingPathComponent("disc/PS3_GAME/USRDIR/EBOOT.BIN"))
    try write(Data(), root.appendingPathComponent("disc/PS3_GAME/PARAM.SFO"))
    let shortcut = ShortcutInfo(appid: 5, name: "g", exe: root.appendingPathComponent("rpcs3.exe").path,
                                launchOptions: "\"\(root.appendingPathComponent("disc/PS3_GAME/USRDIR/EBOOT.BIN").path)\"")
    let panel = try #require(LocalTrophies.panel(for: shortcut))
    #expect(panel.state == "noSet")
    #expect(panel.message == "This PS3 game has no achievements.")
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

@Test func listsASetRpcs3HasNotUnpackedYet() throws {
    let root = temp()
    try write(Data(), root.appendingPathComponent("disc/PS3_GAME/USRDIR/EBOOT.BIN"))
    // A TRP holding one file, TROPCONF.SFM.
    var trp = be(0xDCA24D00, 4) + be(1, 4) + be(0, 8) + be(1, 4) + be(64, 4) + [UInt8](repeating: 0, count: 40)
    var name = [UInt8]("TROPCONF.SFM".utf8)
    name += [UInt8](repeating: 0, count: 32 - name.count)
    trp += name + be(128, 8) + be(UInt64(conf.count), 8) + [UInt8](repeating: 0, count: 16) + [UInt8](conf)
    try write(Data(trp), root.appendingPathComponent("disc/PS3_GAME/TROPDIR/NPWR00009_00/TROPHY.TRP"))
    let shortcut = ShortcutInfo(appid: 6, name: "g", exe: root.appendingPathComponent("rpcs3.exe").path,
                                launchOptions: "\"\(root.appendingPathComponent("disc/PS3_GAME/USRDIR/EBOOT.BIN").path)\"")
    let panel = try #require(LocalTrophies.panel(for: shortcut))
    #expect(panel.achievements.count == 2)
    #expect(panel.achievements.allSatisfy { !$0.unlocked })
}

@Test func keepsTrophySetsApart() {
    let trophy = LocalTrophies.Trophy(id: 0, name: "A", detail: "", grade: "B", hidden: false, unlockedAt: nil, icon: temp())
    let panel = LocalTrophies.payload([.init(npId: "NPWR00001_00", title: "One", trophies: [trophy]),
                                       .init(npId: "NPWR00002_00", title: "Two", trophies: [trophy])], .rpcs3)
    #expect(panel.game?.title == "One")
    #expect(panel.subsets.map { $0.game?.title } == ["Two"])
    #expect(panel.subsets.first?.achievements.first?.id == 1000)
}

@Test func leavesOtherShortcutsAlone() {
    #expect(LocalTrophies.panel(for: ShortcutInfo(appid: 3, name: "g", exe: "retroarch.exe", launchOptions: "")) == nil)
}
