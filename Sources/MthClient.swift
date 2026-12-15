import Foundation

/// 16869 端口：MTH1 主题包上传（.ntm）
final class MthClient {
    private let tcp = TCPStream()

    private let magic: UInt32 = 0x314D5448
    private let ntmMagic: UInt32 = 0x314D544E
    private let port: UInt16 = 16869
    private let chunk = 384
    private let maxBytes = 393_216
    private let slotBuiltin: UInt8 = 255

    private let opHello: UInt8 = 1
    private let opList: UInt8 = 2
    private let opBegin: UInt8 = 16
    private let opData: UInt8 = 17
    private let opCommit: UInt8 = 18
    private let opSelect: UInt8 = 32
    private let opDelete: UInt8 = 33

    private var reqId: Int32 = 100
    private var host: String = "192.168.1.1"

    var onLog: ((String) -> Void)?
    var onProgress: ((Double) -> Void)?

    private func log(_ s: String) { onLog?(s) }

    struct NtmInfo {
        var slug: String
        var title: String
        var total: Int
        var w: Int
        var h: Int
        var crc: UInt32
    }

    struct SlotInfo: Identifiable {
        var id: Int { slot }
        var slot: Int
        var used: Bool
        var size: Int
        var crc: UInt32
        var slug: String
        var title: String
    }

    static func parseNtm(_ d: Data) throws -> NtmInfo {
        guard d.count >= 128 else { throw TCPError.refused("文件太小，不是 .ntm") }
        guard d.count <= 393_216 else { throw TCPError.refused("超过 384KB 上限") }
        let m = readLE32(d, 0)
        guard m == 0x314D544E else { throw TCPError.refused("不是 NTM1 主题包") }
        let total = Int(readLE32(d, 8))
        guard total == d.count else { throw TCPError.refused("长度字段不符") }
        let w = Int(UInt16(d[20]) | (UInt16(d[21]) << 8))
        let h = Int(UInt16(d[22]) | (UInt16(d[23]) << 8))
        let slug = str(d, 28, 20)
        let title = str(d, 48, 32)
        return NtmInfo(slug: slug, title: title.isEmpty ? slug : title,
                       total: d.count, w: w, h: h, crc: CRC32.calc(d))
    }

    private static func str(_ d: Data, _ off: Int, _ len: Int) -> String {
        guard off + len <= d.count else { return "" }
        let sub = d.subdata(in: off..<(off + len))
        let bytes = sub.prefix { $0 != 0 }
        return String(data: Data(bytes), encoding: .utf8) ?? ""
    }

    private func buildPkt(op: UInt8, slot: UInt8, req: Int32, off: Int32,
                          length: Int32, crc: UInt32, payload: Data) -> Data {
        var p = Data()
        p.append(le32(magic))
        p.append(1)      // version
        p.append(op)
        p.append(slot)
        p.append(0)
        p.append(le32i(req))
        p.append(le32i(off))
        p.append(le32i(length))
        p.append(le32(crc))
        p.append(payload)
        return p
    }

    private func rpc(op: UInt8, slot: UInt8, off: Int32, length: Int32,
                     crc: UInt32, payload: Data = Data()) async throws -> Data {
        reqId += 1
        let pkt = buildPkt(op: op, slot: slot, req: reqId, off: off,
                           length: length, crc: crc, payload: payload)
        try await tcp.send(le32(UInt32(pkt.count)) + pkt)

        let hlen = try await tcp.read(4)
        let rlen = Int(readLE32(hlen, 0))
        guard rlen >= 24 && rlen <= 1200 else {
            throw TCPError.refused("响应长度异常 \(rlen)")
        }
        let rsp = try await tcp.read(rlen)
        let rm = readLE32(rsp, 0)
        guard rm == magic else { throw TCPError.refused("响应魔数不对") }
        let ver = rsp[4]
        let rop = rsp[5]
        let status = rsp[7]
        guard ver == 1 else { throw TCPError.refused("协议版本 \(ver)") }
        guard rop == ((op | 0x80) & 0xFF) else {
            throw TCPError.refused("opcode 不匹配 \(rop)")
        }
        if status != 0 {
            throw TCPError.refused("车机 status=\(status)：\(MthClient.errText(status))")
        }
        return rsp
    }

    static func errText(_ s: UInt8) -> String {
        switch s {
        case 1: return "请求错误"
        case 2: return "车速没归零，安全锁拦了"
        case 3: return "槽位满（8 个），先删"
        case 4: return "车机分区读写失败"
        case 5: return "CRC 校验失败"
        case 6: return "车机拒收该主题包（NTM1 格式不对）"
        case 7: return "车机正在升固件"
        default: return "未知错误"
        }
    }

    func connect(_ h: String) async throws {
        host = h
        try await tcp.connect(host: h, port: port, timeout: 4)
        _ = try await rpc(op: opHello, slot: 0, off: 0, length: 0, crc: 0)
        log("✓ 16869 握手成功（主题服务在线）")
    }

    func list() async throws -> (active: Int, slots: [SlotInfo]) {
        let r = try await rpc(op: opList, slot: 0, off: 0, length: 0, crc: 0)
        let active = r.count > 6 ? Int(r[6]) : 255
        var out: [SlotInfo] = []
        for i in 0..<8 {
            let base = 24 + i * 64
            if base + 64 > r.count { break }
            let used = r[base] != 0
            let size = Int(readLE32(r, base + 4))
            let c = readLE32(r, base + 8)
            let slug = MthClient.str(r, base + 12, 20)
            let title = MthClient.str(r, base + 32, 32)
            out.append(SlotInfo(slot: i, used: used, size: size, crc: c,
                                slug: slug, title: title))
        }
        return (active, out)
    }

    func upload(path: URL) async throws {
        let data = try Data(contentsOf: path)
        let info = try MthClient.parseNtm(data)
        log("主题 \(info.slug) / \(info.title)  \(byteStr(info.total))  画布 \(info.w)x\(info.h)")

        try await connect(host)

        let (active, slots) = try await list()
        log("当前激活槽 \(active == 255 ? "内置(原厂)" : "\(active)")")
        let free = slots.filter { !$0.used }.map { $0.slot }
        guard let slot = free.first else {
            tcp.close()
            throw TCPError.refused("8 个槽位都满了，先删一个")
        }
        log("→ 写入槽 \(slot)")

        _ = try await rpc(op: opBegin, slot: UInt8(slot), off: 0,
                          length: Int32(info.total), crc: info.crc)

        let n = (data.count + chunk - 1) / chunk
        var done = 0
        for i in 0..<n {
            let off = i * chunk
            let b = min(data.count, off + chunk)
            let piece = data.subdata(in: off..<b)
            var attempt = 0
            while true {
                do {
                    _ = try await rpc(op: opData, slot: UInt8(slot), off: Int32(off),
                                      length: Int32(piece.count),
                                      crc: CRC32.calc(piece), payload: piece)
                    break
                } catch {
                    attempt += 1
                    if attempt >= 5 {
                        tcp.close()
                        throw error
                    }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                }
            }
            done += 1
            if done % 10 == 0 || done == n {
                onProgress?(Double(done) / Double(n))
            }
        }

        log("  DATA 发完，COMMIT ...")
        _ = try await rpc(op: opCommit, slot: UInt8(slot), off: 0,
                          length: Int32(info.total), crc: info.crc)
        log("✓ COMMIT 成功")
        _ = try await rpc(op: opSelect, slot: UInt8(slot), off: 0, length: 0, crc: 0)
        log("✓ 已激活槽 \(slot)，看屏应该已经切过去")
        tcp.close()
    }

    func delete(slot: Int) async throws {
        try await connect(host)
        _ = try await rpc(op: opDelete, slot: UInt8(slot), off: 0, length: 0, crc: 0)
        log("✓ 已删除槽 \(slot)")
        tcp.close()
    }

    /// 扫端口，并判断 16869 到底是不是 MTH
    func scan(_ h: String) async -> String {
        var out = "扫 \(h):16860-16880 ...\n"
        var opens: [UInt16] = []
        for p in UInt16(16860)...UInt16(16880) {
            let t = TCPStream()
            do {
                try await t.connect(host: h, port: p, timeout: 0.35)
                opens.append(p)
                out += "  \(p): 开\n"
            } catch {
                // 忽略
            }
            t.close()
        }
        if opens.isEmpty {
            out += "  全 timeout —— 手机没连上车机热点\n"
            return out
        }
        if opens.contains(16869) {
            do {
                try await tcp.connect(host: h, port: 16869, timeout: 2)
                reqId = 100
                _ = try await rpc(op: opHello, slot: 0, off: 0, length: 0, crc: 0)
                out += "  ✓ 16869 是 MTH 主题服务，能传主题\n"
            } catch {
                out += "  · 16869 开着但不是 MTH（固件不支持主题）\n"
            }
            tcp.close()
        } else if opens.contains(16868) {
            out += "  · 只有刷机口，没有主题服务\n"
        }
        return out
    }

    func abort() { tcp.close() }
}
