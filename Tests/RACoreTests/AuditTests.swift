import Foundation
import Testing
@testable import RACore


/// Another account on the same computer must not be shown the first one's progress, leaderboards or playtime.
@Test func switchingAccountForgetsTheOldOnesData() {
    let data = tempDir(), offline = FakeTransport { _ in (Data(), 500) }
    let open = { (name: String) in Services(credentials: RACredentials(username: name, apiKey: "k"), dataDirectory: data, transport: offline) }
    let alice = open("Alice")
    alice.ra.cache.put("gamelist-7", [smbEntry])
    for key in ["progress-1446", "leaderboards-1446", "masters-1446"] { alice.ra.cache.put(key, 1) }
    _ = alice.playtimeHistory.lastTwoWeeks(gameId: 1446, total: 60, lastPlayed: Date())
    let kept = { (s: Services, key: String) in s.ra.cache.get(key, as: Int.self) != nil }

    #expect(kept(open("alice"), "progress-1446"))  // the same account, typed differently
    let bob = open("Bob")
    for key in ["progress-1446", "leaderboards-1446", "masters-1446"] { #expect(!kept(bob, key)) }
    #expect(!FileManager.default.fileExists(atPath: data.appendingPathComponent("playtime.json").path))
    #expect(bob.ra.cache.get("gamelist-7", as: [RAGameListEntry].self) != nil)  // RA's own list, the same for everyone
}

/// Data saved by a version that didn't note the account belongs to whoever is signed in.
@Test func updatingKeepsTheSavedProgress() {
    let data = tempDir()
    DiskCache(directory: data.appendingPathComponent("cache")).put("progress-1", 1)
    #expect(Services(credentials: creds, dataDirectory: data).ra.cache.get("progress-1", as: Int.self)?.value == 1)
}

/// Hashing the archive's own bytes would call a good ROM unrecognized.
@Test(arguments: ["zip", "7z"]) func damagedArchiveIsUnchecked(ext: String) throws {
    let url = tempDir().appendingPathComponent("game.\(ext)")
    try Data((0..<4096).map { UInt8($0 % 7) }).write(to: url)
    #expect(RomHasher().fingerprint(romPath: url.path, consoleId: 7) == .unsupportedFormat)
    #expect(RomHasher().allFingerprints(romPath: url.path) == [])
}

@Test func scanLeavesOutFilesThatArentGames() {
    let root = tempDir()
    for name in ["Game.sfc", "Thumbs.db", "desktop.ini", "Readme.html", "Site.url", "Game.lnk", "gamelist.json", "Game.webp", "Game.ips", "Game.bps",
                 "Game.state1", "Game.state.auto", "Game.rtc", "dump.log", "Preview.mp4"] { touch(root, "snes/\(name)") }
    let items = Scanner(installed: installed(cores: ["snes9x"]), hasher: PathHasher(byFile: [:]))
        .scan(folder: root, existingRomPaths: [], consoleOverrides: [:], emulatorOverrides: [:])
    #expect(items.map { ($0.romPath as NSString).lastPathComponent } == ["Game.sfc"])
}

/// A time alone reads as today, however old the copy is.
@Test func lastUpdatedNamesTheDayWhenItIsntToday() {
    let old = Date(timeIntervalSinceNow: -3 * 86_400)
    let time = PanelBuilder.formatter(.none, .short, .current, .current)
    #expect(PanelBuilder.lastUpdated(Date()) == "Last updated " + time.string(from: Date()))
    #expect(PanelBuilder.lastUpdated(old) != "Last updated " + time.string(from: old))
}

/// "md" is a Mega Drive ROM as well as Markdown: nothing that can be a game may be on the skip list.
@Test func scanSkipsNoRomExtension() {
    #expect(Scanner.skipped.isDisjoint(with: EmulatorLaunch.romExtensions))
}
