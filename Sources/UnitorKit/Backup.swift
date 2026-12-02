// Backups: the raw replies a box gave when read, saved as a standard .syx file.
//
// A backup is exactly what the box said (version, 32 patch replies, setup section replies, for every box on the
// connection), so it can be inspected with any SysEx tool and restored with Planner.planRestore. Backups made by
// earlier tools from the same replies load too.

import Foundation

public enum BackupFile {
    public static func encode(_ boxes: [BoxState]) -> Data {
        Data(boxes.flatMap { $0.raw.flatMap { $0 } })
    }

    /// Split a .syx file into messages and rebuild each box's state from the emagic replies in it.
    public static func decode(_ data: Data) throws -> [BoxState] {
        var messages: [[UInt8]] = []
        var current: [UInt8] = []
        for b in data {
            if b == 0xF0 { current = [b] } else if !current.isEmpty { current.append(b) }
            if b == 0xF7, !current.isEmpty { messages.append(current); current = [] }
        }
        var boxes: [Int: BoxState] = [:]
        var order: [Int] = []
        for m in messages where Codec.isEmagic(m) {
            switch m[5] {
            case Emagic.versionReply:
                let v = try VersionInfo.parse(m)
                if boxes[v.box] == nil { order.append(v.box) }
                boxes[v.box] = BoxState(version: v, raw: [m])
            case Emagic.patchReply:
                let p = try PatchData.parse(m)
                guard boxes[p.box] != nil else { continue }
                boxes[p.box]!.patches[p.patch] = p.routing
                boxes[p.box]!.raw.append(m)
            case Emagic.setupReply:
                let s = try SetupData.parse(m)
                guard boxes[s.box] != nil else { continue }
                boxes[s.box]!.sections[s.section] = s
                boxes[s.box]!.raw.append(m)
            default:
                continue
            }
        }
        guard !order.isEmpty else { throw UnitorError.protocolError("no emagic version reply in this file: not a backup") }
        return order.compactMap { boxes[$0] }
    }

    /// A file name for a backup: tag or model, and the time.
    public static func suggestedName(for boxes: [BoxState], deviceName: String, date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let who = boxes.first?.tag ?? deviceName.replacingOccurrences(of: "/", with: "-")
        return "\(who) \(f.string(from: date)).syx"
    }
}

/// Where backups live: one folder per interface under ~/Library/Application Support/Unitor Control/Backups, named
/// by the first box's ID tag, or by its Core MIDI name and unique ID if it has none (so two untagged interfaces
/// with the same name never share a folder). The app and `unitor tag` both use it, so the app lists every backup
/// taken before a write.
public enum BackupStore {
    public static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Unitor Control/Backups", isDirectory: true)
    }

    /// `deviceID` is the Core MIDI unique ID; nil for the simulated demo.
    public static func folder(tag: String?, deviceName: String, deviceID: Int32?) -> URL {
        let who = tag ?? "\(deviceName) \(deviceID.map { String(UInt32(bitPattern: $0), radix: 16) } ?? "demo")"
        let safe = who.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return root.appendingPathComponent(safe, isDirectory: true)
    }

    public static func save(_ boxes: [BoxState], in folder: URL, deviceName: String, date: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(BackupFile.suggestedName(for: boxes, deviceName: deviceName, date: date))
        try BackupFile.encode(boxes).write(to: url, options: .withoutOverwriting)
        return url
    }

    /// The .syx files in `folder`, newest first.
    public static func list(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "syx" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
