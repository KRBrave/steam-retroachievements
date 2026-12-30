import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Puts trophy text into English with Google Translate's public endpoint (no key, unofficial).
/// Only trophy and game titles and descriptions are sent. Results are kept on disk, so each text goes out once.
actor TrophyTranslator {
    typealias Send = @Sendable (URLRequest) async throws -> Data

    static let shared = TrophyTranslator(
        file: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("SteamRetroAchievements/trophy-translations.json"),
        send: { request in
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw NSError(domain: "Translator", code: status, userInfo: [NSLocalizedDescriptionKey: "the translator answered with HTTP \(status)"]) }
            return data
        })

    private let file: URL?
    private let send: Send
    private var cache: [String: String]
    private var retryAt = Date.distantPast
    private var lastFailure: String?
    private var googleRetryAt = Date.distantPast

    init(file: URL?, send: @escaping Send) {
        self.file = file
        self.send = send
        cache = file.flatMap { try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: $0)) } ?? [:]
    }

    /// `force` is the button: retry at once, including texts that came back unchanged, and say what happened.
    func translate(_ panel: PanelPayload, force: Bool = false) async -> PanelPayload {
        guard panel.state == "matched" else { return panel }
        let pages = [panel] + panel.subsets
        var texts = pages.map { $0.game?.title ?? "" } + pages.flatMap(\.achievements).compactMap(\.group)
        for row in pages.flatMap(\.achievements) {
            // A masked hidden trophy has its real text in the secret fields.
            texts += row.secretTitle == nil ? [row.title, row.description] : [row.secretTitle ?? "", row.secretDescription ?? ""]
        }
        if force {
            retryAt = .distantPast
            googleRetryAt = .distantPast
            for text in texts.map(Self.oneLine) where cache[text] == text { cache[text] = nil }
        }
        let isEnglish = texts.allSatisfy { $0.unicodeScalars.allSatisfy { $0.isASCII || !$0.properties.isAlphabetic } }
        let failure = force || !isEnglish ? await fetch(texts) : nil

        var out = panel
        out.canTranslate = true
        let changed = Set(texts.map(Self.oneLine)).filter { cache[$0] != nil && cache[$0] != $0 }.count
        if let failure {
            out.translationNote = "Translation failed: \(failure)"
        } else if force {
            out.translationNote = changed == 0 ? "The text came back unchanged." : "Translated \(changed) texts."
        }
        let table = cache
        let english = { (s: String) -> String in table[TrophyTranslator.oneLine(s)] ?? s }
        out = Self.apply(english, to: out)
        out.subsets = out.subsets.map { Self.apply(english, to: $0) }
        return out
    }

    private static func apply(_ english: (String) -> String, to page: PanelPayload) -> PanelPayload {
        var out = page
        if let title = out.game?.title { out.game?.title = english(title) }
        for i in out.achievements.indices {
            out.achievements[i].group = out.achievements[i].group.map(english)
            if out.achievements[i].secretTitle == nil {
                out.achievements[i].title = english(out.achievements[i].title)
                out.achievements[i].description = english(out.achievements[i].description)
            } else {
                out.achievements[i].secretTitle = out.achievements[i].secretTitle.map(english)
                out.achievements[i].secretDescription = out.achievements[i].secretDescription.map(english)
            }
        }
        return out
    }

    /// The reason when it failed. Google first; while it refuses, MyMemory (free, 5,000 characters a day).
    private func fetch(_ texts: [String]) async -> String? {
        var seen = Set<String>()
        let wanted = texts.map(Self.oneLine).filter { !$0.isEmpty && cache[$0] == nil && seen.insert($0).inserted }
        guard !wanted.isEmpty else { return nil }
        var failure: String?
        if Date() >= googleRetryAt {
            do {
                for batch in Self.batches(wanted, bytes: 2500) {
                    let lines = try await request(batch.joined(separator: "\n"))
                    // Never fall back to one request per text here: that burst is what gets an address refused.
                    guard lines.count == batch.count else { throw URLError(.cannotParseResponse) }
                    for (from, to) in zip(batch, lines) { cache[from] = to }
                    save()
                }
            } catch {
                googleRetryAt = Date().addingTimeInterval(3600)
                failure = error.localizedDescription
            }
        }
        let left = wanted.filter { cache[$0] == nil }
        guard !left.isEmpty else { return nil }
        guard Date() >= retryAt else { return lastFailure }
        // MyMemory has to be told the language. The whole set is in one, so judge it from all the texts.
        guard let language = Self.language(texts.joined()) else { return failure ?? "Google is refusing requests for now" }
        do {
            for batch in Self.batches(left, bytes: 450) {
                var lines = try await myMemory(batch.joined(separator: "\n"), from: language)
                if lines.count != batch.count {
                    lines = []
                    for text in batch { lines.append(try await myMemory(text, from: language).joined(separator: " ")) }
                }
                for (from, to) in zip(batch, lines) { cache[from] = to }
                save()
            }
            lastFailure = nil
        } catch {
            retryAt = Date().addingTimeInterval(600)
            lastFailure = error.localizedDescription
            return lastFailure
        }
        return nil
    }

    private func save() {
        guard let file else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: file, options: .atomic)
    }

    static func batches(_ texts: [String], bytes: Int) -> [[String]] {
        var out: [[String]] = [], size = 0
        for text in texts {
            let n = text.utf8.count + 1
            if out.isEmpty || size + n > bytes { out.append([]); size = 0 }
            out[out.count - 1].append(text)
            size += n
        }
        return out
    }

    /// Only the scripts that give the language away; nil for Latin ones.
    static func language(_ text: String) -> String? {
        let has = { (range: ClosedRange<UInt32>) in text.unicodeScalars.contains { range.contains($0.value) } }
        if has(0x3040...0x30FF) { return "ja" }
        if has(0xAC00...0xD7AF) { return "ko" }
        if has(0x0400...0x04FF) { return "ru" }
        if has(0x4E00...0x9FFF) { return "zh" }
        return nil
    }

    private func myMemory(_ text: String, from language: String) async throws -> [String] {
        var parts = URLComponents(string: "https://api.mymemory.translated.net/get")!
        parts.queryItems = [.init(name: "q", value: text), .init(name: "langpair", value: "\(language)|en"), .init(name: "mt", value: "1")]
        var request = URLRequest(url: parts.url!)
        request.timeoutInterval = 15
        guard let root = try JSONSerialization.jsonObject(with: try await send(request)) as? [String: Any],
              "\(root["responseStatus"] ?? "")" == "200",
              let translated = (root["responseData"] as? [String: Any])?["translatedText"] as? String else {
            throw NSError(domain: "MyMemory", code: 0, userInfo: [NSLocalizedDescriptionKey: "MyMemory refused too (its daily free limit may be used up)"])
        }
        return translated.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func request(_ text: String) async throws -> [String] {
        let base = "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=en&dt=t"
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let query = "q=" + (text.addingPercentEncoding(withAllowedCharacters: safe) ?? "")
        var post = URLRequest(url: URL(string: base)!)
        post.httpMethod = "POST"
        post.setValue("application/x-www-form-urlencoded;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        post.httpBody = Data(query.utf8)
        return try await lines(post)
    }

    private func lines(_ original: URLRequest) async throws -> [String] {
        var request = original
        request.timeoutInterval = 15
        request.setValue("Mozilla/5.0 (Windows NT 10.0; Win64; x64)", forHTTPHeaderField: "User-Agent")
        // [[["translated", "original", ...], ...], null, "ja", ...]
        guard let root = try JSONSerialization.jsonObject(with: try await send(request)) as? [Any],
              let parts = root.first as? [[Any]] else { throw URLError(.cannotParseResponse) }
        return parts.compactMap { $0.first as? String }.joined()
            .split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func oneLine(_ s: String) -> String {
        s.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
