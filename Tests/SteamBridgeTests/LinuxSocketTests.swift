#if os(Linux)
import Foundation
import Testing
@testable import SteamBridge
#if canImport(Musl)
import Musl
private let stream = SOCK_STREAM
#else
import Glibc
private let stream = Int32(SOCK_STREAM.rawValue)
#endif

/// A DevTools server for one connection: finishes the handshake, then sends each message as one frame, the way Steam does.
private func serve(_ messages: [String]) throws -> URL {
    let listener = socket(AF_INET, stream, 0)
    var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
    let bound = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { a in
        bind(listener, a, size) == 0 && listen(listener, 1) == 0 && getsockname(listener, a, &size) == 0
    } }
    try #require(bound)
    Thread.detachNewThread {
        let client = accept(listener, nil, nil)
        var request = [UInt8](), byte: UInt8 = 0
        while !request.suffix(4).elementsEqual(Array("\r\n\r\n".utf8)), read(client, &byte, 1) == 1 { request.append(byte) }
        var out = Array("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: unchecked\r\n\r\n".utf8)
        for message in messages {
            let count = message.utf8.count
            out.append(0x81)
            let width = count < 126 ? 0 : count < 65536 ? 2 : 8
            out.append(width == 0 ? UInt8(count) : width == 2 ? 126 : 127)
            for shift in (0..<width).reversed() { out.append(UInt8(truncatingIfNeeded: count >> (shift * 8))) }
            out += message.utf8
        }
        var sent = 0
        while sent < out.count {
            let n = out[sent...].withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
            guard n > 0 else { break }
            sent += n
        }
        // Left open: the reader decides when it has everything.
    }
    return URL(string: "ws://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/devtools/page/1")!
}

/// Foundation hands a message over in pieces of about 4 KB there. Steam's answer to the module search is 45 KB, and Settings
/// sends every shortcut: a piece alone isn't JSON, so both waited for an answer that never came (issue #25).
@Test func bigMessagesArriveWholeOnLinux() async throws {
    // Two are full of braces, so that pieces also end in one; the biggest is the size of a picture.
    let x = UInt8(ascii: "x"), brace = UInt8(ascii: "}")
    let messages = [(10, x), (20_000, brace), (45_000, brace), (30, x), (5_000_000, x), (40, x)].enumerated().map { i, body in
        "{\"id\":\(i),\"value\":{\"a\":\"\(String(decoding: [UInt8](repeating: body.1, count: body.0), as: UTF8.self))\"}}"
    }
    let socket = try await DevToolsSocket.open(serve(messages), maximumMessageSize: 64 << 20)
    defer { socket.close() }
    let received = await withTaskGroup(of: [String]?.self) { group in
        group.addTask {
            var all: [String] = []
            for await text in socket.messages { all.append(text); if all.count == messages.count { break } }
            return all
        }
        group.addTask { try? await Task.sleep(for: .seconds(10)); return nil }
        let first = await group.next() ?? nil
        group.cancelAll()
        return first
    }
    #expect(received?.map(\.utf8.count) == messages.map(\.utf8.count))
    // Compared outside #expect: a failure would print the messages, and 5 MB of text stalls GitHub's log.
    let same = received == messages
    #expect(same)
}
#endif
