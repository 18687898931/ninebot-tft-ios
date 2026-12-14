import Foundation
import Network

/// 保证 continuation 只被 resume 一次
final class ResumeBox {
    private let lock = NSLock()
    private var done = false

    func once(_ f: () -> Void) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        f()
    }
}

enum TCPError: LocalizedError {
    case badHost
    case timeout
    case eof
    case refused(String)

    var errorDescription: String? {
        switch self {
        case .badHost: return "地址不合法"
        case .timeout: return "连接超时（车通电了？连着 Ninebot 热点？）"
        case .eof: return "连接被车机关闭"
        case .refused(let m): return m
        }
    }
}

/// 简易 TCP 客户端：连接 / 发送 / 按字节数精确读取（带内部缓冲）
final class TCPStream {
    private var conn: NWConnection?
    private var buf = Data()
    private let queue = DispatchQueue(label: "tcp.stream")

    func connect(host: String, port: UInt16, timeout: Double = 6) async throws {
        guard let p = NWEndpoint.Port(rawValue: port) else { throw TCPError.badHost }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        self.conn = c
        self.buf = Data()

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = ResumeBox()
            c.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    box.once { cont.resume() }
                case .failed(let e):
                    box.once { cont.resume(throwing: TCPError.refused(e.localizedDescription)) }
                default:
                    break
                }
            }
            c.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + timeout) {
                box.once {
                    cont.resume(throwing: TCPError.timeout)
                    c.cancel()
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        guard let c = conn else { throw TCPError.eof }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            c.send(content: data, completion: .contentProcessed { err in
                if let err = err {
                    cont.resume(throwing: err)
                } else {
                    cont.resume()
                }
            })
        }
    }

    func read(_ n: Int) async throws -> Data {
        while buf.count < n {
            let chunk = try await recvChunk()
            if chunk.isEmpty { throw TCPError.eof }
            buf.append(chunk)
        }
        let out = Data(buf.prefix(n))
        buf.removeFirst(n)
        return out
    }

    private func recvChunk() async throws -> Data {
        guard let c = conn else { throw TCPError.eof }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, err in
                if let err = err {
                    cont.resume(throwing: err)
                } else if let d = data, !d.isEmpty {
                    cont.resume(returning: d)
                } else if isComplete {
                    cont.resume(returning: Data())
                } else {
                    cont.resume(returning: Data())
                }
            }
        }
    }

    func close() {
        conn?.cancel()
        conn = nil
        buf = Data()
    }
}

// MARK: - 小端工具

func le32(_ v: UInt32) -> Data {
    var x = v.littleEndian
    return Data(bytes: &x, count: 4)
}

func le32i(_ v: Int32) -> Data {
    var x = v.littleEndian
    return Data(bytes: &x, count: 4)
}

func readLE32(_ d: Data, _ off: Int) -> UInt32 {
    guard off + 4 <= d.count else { return 0 }
    var v: UInt32 = 0
    withUnsafeMutableBytes(of: &v) { raw in
        d.copyBytes(to: raw, from: off..<(off + 4))
    }
    return UInt32(littleEndian: v)
}

func readLE32i(_ d: Data, _ off: Int) -> Int32 {
    return Int32(bitPattern: readLE32(d, off))
}

// MARK: - CRC32（与 zlib 一致）

enum CRC32 {
    private static let table: [UInt32] = {
        var t = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            t[i] = c
        }
        return t
    }()

    static func calc(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for b in data {
            crc = table[Int((crc ^ UInt32(b)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFFFFFF
    }
}
