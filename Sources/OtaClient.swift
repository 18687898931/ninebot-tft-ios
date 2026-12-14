import Foundation
import CryptoKit

/// 16868 端口：TFT 固件刷写（5A A5 com_protocol v3）
@MainActor
final class OtaClient {
    private let tcp = TCPStream()

    static let packetSize = 128
    private let srcApp: UInt8 = 0x3E
    private let dstTft: UInt8 = 0x23
    private let cmdBegin: UInt8 = 0x07
    private let cmdWrite: UInt8 = 0x08
    private let cmdCrc: UInt8 = 0x09
    private let cmdReset: UInt8 = 0x0A
    private let cmdResp: UInt8 = 0x0B

    var onLog: ((String) -> Void)?
    var onProgress: ((Double) -> Void)?

    private func log(_ s: String) {
        onLog?(s)
    }

    private func frame(_ cmd: UInt8, _ index: UInt8, _ payload: Data = Data()) -> Data {
        var body = Data()
        body.append(UInt8(payload.count & 0xFF))
        body.append(srcApp)
        body.append(dstTft)
        body.append(cmd)
        body.append(index)
        body.append(payload)

        var sum: UInt32 = 0
        for b in body { sum &+= UInt32(b) }
        let cs = UInt16((~sum) & 0xFFFF)

        var out = Data([0x5A, 0xA5])
        out.append(body)
        out.append(UInt8(cs & 0xFF))
        out.append(UInt8((cs >> 8) & 0xFF))
        return out
    }

    private func resp() async throws -> Data {
        // 找帧头 5A A5
        var b1 = try await tcp.read(1)
        while b1[0] != 0x5A {
            b1 = try await tcp.read(1)
        }
        let b2 = try await tcp.read(1)
        if b2[0] != 0xA5 {
            return try await resp()
        }
        let head = try await tcp.read(3) // len, src, dst
        let len = Int(head[0])
        let rest = try await tcp.read(len + 3) // cmd, idx, payload..., cs(2)
        var full = Data([0x5A, 0xA5])
        full.append(head)
        full.append(rest)

        // 校验和
        let bodyLen = 5 + len
        var sum: UInt32 = 0
        for i in 2..<(2 + bodyLen) { sum &+= UInt32(full[i]) }
        let want = UInt16((~sum) & 0xFFFF)
        let got = UInt16(full[full.count - 2]) | (UInt16(full[full.count - 1]) << 8)
        if want != got {
            return try await resp()
        }
        let cmd = full[5]
        if cmd == cmdResp && full[4] == dstTft {
            return full
        }
        return try await resp()
    }

    private func iapCrc(_ d: Data) -> UInt32 {
        var sum: UInt32 = 0
        for b in d { sum &+= UInt32(b) }
        return (~sum) & 0xFFFFFFFF
    }

    func testConnect(host: String) async throws {
        try await tcp.connect(host: host, port: 16868, timeout: 5)
        log("✓ \(host):16868 已连通")
        tcp.close()
    }

    /// brief = true 时只发 BEGIN 做体检，不写任何数据
    func flash(path: URL, host: String, brief: Bool = false) async throws {
        let fw = try Data(contentsOf: path)
        let md5 = Insecure.MD5.hash(data: fw)
        let md5Data = Data(md5)

        log("固件 \(path.lastPathComponent)")
        log("  \(byteStr(fw.count))  md5=\(md5Data.hex.prefix(12))")
        log("连接 \(host):16868 ...")

        try await tcp.connect(host: host, port: 16868, timeout: 6)

        // BEGIN
        var beginPayload = Data()
        beginPayload.append(le32(UInt32(fw.count)))
        beginPayload.append(md5Data)
        try await tcp.send(frame(cmdBegin, 0, beginPayload))
        let r = try await resp()
        let st = r.count > 6 ? r[6] : 255
        let plen = Int(r[2])
        let payload = r.count >= 7 + plen ? r.subdata(in: 7..<(7 + plen)) : Data()

        if st != 0 {
            log("✗ BEGIN 被拒 status=\(st)")
            tcp.close()
            throw TCPError.refused("屏不收这个包（status=\(st)）")
        }

        var window = 128
        if payload.count >= 3 {
            window = Int(payload[1]) | (Int(payload[2]) << 8)
        }
        if window <= 0 || window > 255 { window = 128 }
        let resume = payload.count >= 7 ? readLE32i(payload, 3) : -1
        let total = (fw.count + Self.packetSize - 1) / Self.packetSize
        log("✓ BEGIN ok  窗口=\(window)  共 \(total) 包")
        log("  建议先下电锁车 30 秒再上电，确保写的是新镜像")

        if brief {
            log("体检完成，没有写入任何数据。")
            tcp.close()
            return
        }

        var idx = resume >= 0 ? Int(resume) + 1 : 0
        var retry = 0
        var drops = 0
        let t0 = Date()

        while idx < total {
            let end = min(total - 1, ((idx / window) + 1) * window - 1)
            do {
                for i in idx...end {
                    let a = i * Self.packetSize
                    let b = min(fw.count, a + Self.packetSize)
                    let chunk = fw.subdata(in: a..<b)
                    try await tcp.send(frame(cmdWrite, UInt8(i % window), chunk))
                }
                let wr = try await resp()
                let wst = wr.count > 6 ? wr[6] : 255
                let wplen = Int(wr[2])
                let wdata = wr.count >= 7 + wplen ? wr.subdata(in: 7..<(7 + wplen)) : Data()
                let acked = wdata.count >= 4 ? readLE32i(wdata, 0) : Int32(end)

                if wst == 5 && retry < 5 {
                    retry += 1
                    if acked >= -1 && Int(acked) < total { idx = Int(acked) + 1 }
                    log("  [重传 \(retry)/5] 从包 \(idx) 继续")
                    continue
                }
                if wst != 0 {
                    log("✗ WRITE 失败 status=\(wst)")
                    tcp.close()
                    throw TCPError.refused("写入被拒 status=\(wst)")
                }
                retry = 0
                idx = end + 1
                onProgress?(Double(idx) / Double(total))
            } catch {
                drops += 1
                log("  [断线 \(drops)/10] \(error.localizedDescription)")
                if drops > 10 {
                    tcp.close()
                    throw TCPError.refused("断太多次，Wi-Fi 可能掉回蜂窝了")
                }
                tcp.close()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                try await tcp.connect(host: host, port: 16868, timeout: 8)
                try await tcp.send(frame(cmdBegin, 0, beginPayload))
                let rb = try await resp()
                if rb.count > 6 && rb[6] != 0 {
                    tcp.close()
                    throw TCPError.refused("重连后 BEGIN 被拒 \(rb[6])")
                }
                let rplen = Int(rb[2])
                let rp = rb.count >= 7 + rplen ? rb.subdata(in: 7..<(7 + rplen)) : Data()
                let rs = rp.count >= 7 ? readLE32i(rp, 3) : -1
                log("  [续传] 屏已收 \(rs + 1) 包")
                if rs >= 0 { idx = Int(rs) + 1 }
                retry = 0
            }
        }

        let dt = Date().timeIntervalSince(t0)
        log(String(format: "✓ 写入完成  %.1fs", dt))

        try await tcp.send(frame(cmdCrc, 0, le32(iapCrc(fw))))
        let cr = try await resp()
        let cst = cr.count > 6 ? cr[6] : 255
        log("CRC status=\(cst)")
        if cst != 0 {
            tcp.close()
            throw TCPError.refused("整包 CRC 校验失败，屏不会用这份固件")
        }

        try await tcp.send(frame(cmdReset, 0))
        try? await Task.sleep(nanoseconds: 600_000_000)
        log("✓ RESET 已发，仪表开始重启")
        log("★ 现在下电、锁车、等满 30 秒再上电看屏幕")
        tcp.close()
    }

    func abort() { tcp.close() }
}

func byteStr(_ n: Int) -> String {
    if n >= 1_048_576 { return String(format: "%.1fMB", Double(n) / 1_048_576.0) }
    if n >= 1024 { return "\(n / 1024)KB" }
    return "\(n)B"
}

extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}
