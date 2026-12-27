import AppKit
import CoreServices

/// Minimal raw Apple Event toolkit. Building events by hand (instead of running AppleScript source)
/// avoids the script interpreter entirely and is safe to use from a background queue.
enum AE {
    static func code(_ s: String) -> FourCharCode {
        s.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    // Generic codes
    static let directObject = code("----")
    static let want = code("want"), form = code("form"), seld = code("seld"), from = code("from")
    static let formProperty = code("prop"), formIndex = code("indx"), formID = code("ID  ")
    static let objectSpecifier = code("obj "), absoluteOrdinal = code("abso"), insertionLoc = code("insl")
    static let all = code("all "), last = code("last")

    // Classes & properties (Safari + standard suite)
    static let window = code("cwin"), tab = code("bTab"), document = code("docu")
    static let currentTab = code("cTab"), url = code("pURL"), name = code("pnam"), index = code("pidx")
    static let id = code("ID  "), bounds = code("pbnd"), miniaturized = code("pmnd")

    static let app = NSAppleEventDescriptor.null()

    static func spec(want cls: FourCharCode, form f: FourCharCode, seld s: NSAppleEventDescriptor, from container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let rec = NSAppleEventDescriptor.record()
        rec.setDescriptor(NSAppleEventDescriptor(typeCode: cls), forKeyword: want)
        rec.setDescriptor(NSAppleEventDescriptor(enumCode: f), forKeyword: form)
        rec.setDescriptor(s, forKeyword: seld)
        rec.setDescriptor(container, forKeyword: from)
        return rec.coerce(toDescriptorType: objectSpecifier) ?? rec
    }

    static func property(_ p: FourCharCode, of c: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        spec(want: formProperty, form: formProperty, seld: NSAppleEventDescriptor(typeCode: p), from: c)
    }

    static func every(_ cls: FourCharCode, of c: NSAppleEventDescriptor = app) -> NSAppleEventDescriptor {
        spec(want: cls, form: formIndex, seld: ordinal(all), from: c)
    }

    static func lastElement(_ cls: FourCharCode, of c: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        spec(want: cls, form: formIndex, seld: ordinal(last), from: c)
    }

    static func element(_ cls: FourCharCode, index i: Int, of c: NSAppleEventDescriptor = app) -> NSAppleEventDescriptor {
        spec(want: cls, form: formIndex, seld: NSAppleEventDescriptor(int32: Int32(i)), from: c)
    }

    static func element(_ cls: FourCharCode, id i: Int, of c: NSAppleEventDescriptor = app) -> NSAppleEventDescriptor {
        spec(want: cls, form: formID, seld: NSAppleEventDescriptor(int32: Int32(i)), from: c)
    }

    static func ordinal(_ o: FourCharCode) -> NSAppleEventDescriptor {
        var v = o
        return NSAppleEventDescriptor(descriptorType: absoluteOrdinal, bytes: &v, length: MemoryLayout<FourCharCode>.size)!
    }

    static func endOf(_ container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let rec = NSAppleEventDescriptor.record()
        rec.setDescriptor(container, forKeyword: code("kobj"))
        rec.setDescriptor(NSAppleEventDescriptor(enumCode: code("end ")), forKeyword: code("kpos"))
        return rec.coerce(toDescriptorType: insertionLoc) ?? rec
    }

    static func properties(_ pairs: [(FourCharCode, NSAppleEventDescriptor)]) -> NSAppleEventDescriptor {
        let rec = NSAppleEventDescriptor.record()
        for (k, v) in pairs { rec.setDescriptor(v, forKeyword: k) }
        return rec
    }

    static func list(_ ints: [Int]) -> NSAppleEventDescriptor {
        let l = NSAppleEventDescriptor.list()
        for (i, v) in ints.enumerated() { l.insert(NSAppleEventDescriptor(int32: Int32(v)), at: i + 1) }
        return l
    }
}

struct AEError: Error, CustomStringConvertible {
    let code: Int
    var description: String { "Apple Event error \(code)" }
    static let notPermitted = -1743
    static let wouldRequireConsent = -1744
    static let notRunning = -600
}

/// Sends Apple Events to one running process.
struct AEClient {
    let target: NSAppleEventDescriptor

    init(pid: pid_t) {
        target = NSAppleEventDescriptor(processIdentifier: pid)
    }

    @discardableResult
    func send(_ eventClass: String, _ eventID: String, direct: NSAppleEventDescriptor? = nil,
              params: [(FourCharCode, NSAppleEventDescriptor)] = [], timeout: TimeInterval = 3) throws -> NSAppleEventDescriptor? {
        let event = NSAppleEventDescriptor(eventClass: AE.code(eventClass), eventID: AE.code(eventID),
                                           targetDescriptor: target,
                                           returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        if let direct { event.setParam(direct, forKeyword: AE.directObject) }
        for (k, v) in params { event.setParam(v, forKeyword: k) }
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply, .neverInteract], timeout: timeout)
        } catch let error as NSError {
            throw AEError(code: error.code)
        }
        if let err = reply.paramDescriptor(forKeyword: AE.code("errn")), err.int32Value != 0 {
            throw AEError(code: Int(err.int32Value))
        }
        return reply.paramDescriptor(forKeyword: AE.directObject)
    }

    func get(_ spec: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor? {
        try send("core", "getd", direct: spec)
    }

    func set(_ spec: NSAppleEventDescriptor, to value: NSAppleEventDescriptor) throws {
        try send("core", "setd", direct: spec, params: [(AE.code("data"), value)])
    }

    /// Asks macOS whether we may automate the target, optionally showing the consent prompt.
    func permission(ask: Bool) -> OSStatus {
        guard let desc = target.aeDesc else { return OSStatus(AEError.notRunning) }
        return AEDeterminePermissionToAutomateTarget(desc, AE.code("****"), AE.code("****"), ask)
    }
}

extension NSAppleEventDescriptor {
    var items: [NSAppleEventDescriptor] {
        guard descriptorType == AE.code("list") else { return [self] }
        let n = numberOfItems
        guard n > 0 else { return [] }
        return (1...n).compactMap { atIndex($0) }
    }

    var string: String {
        if descriptorType == AE.code("msng") { return "" }
        return stringValue ?? ""
    }

    var int: Int? {
        let t = descriptorType
        if t == AE.code("msng") || t == AE.code("null") { return nil }
        return Int(int32Value)
    }

    /// Reads an AE rectangle as Cocoa-style {left, top, right, bottom} in top-left-origin coordinates.
    var rect: (l: Int, t: Int, r: Int, b: Int)? {
        switch descriptorType {
        case AE.code("list"):
            let v = items.compactMap(\.int)
            return v.count == 4 ? (v[0], v[1], v[2], v[3]) : nil
        case AE.code("qdrt"):
            var r = (Int16(0), Int16(0), Int16(0), Int16(0))
            let data = self.data
            guard data.count >= 8 else { return nil }
            _ = withUnsafeMutableBytes(of: &r) { data.copyBytes(to: $0, count: 8) }
            return (Int(r.1), Int(r.0), Int(r.3), Int(r.2))
        case AE.code("lrct"):
            var r = (Int32(0), Int32(0), Int32(0), Int32(0))
            let data = self.data
            guard data.count >= 16 else { return nil }
            _ = withUnsafeMutableBytes(of: &r) { data.copyBytes(to: $0, count: 16) }
            return (Int(r.1), Int(r.0), Int(r.3), Int(r.2))
        default:
            if let l = coerce(toDescriptorType: AE.code("list")), l.descriptorType == AE.code("list") { return l.rect }
            return nil
        }
    }
}
