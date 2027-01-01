import Foundation

struct DeviceError: LocalizedError {
    let message: String
    let code: Int32

    var errorDescription: String? { message }
}

/// Swift side of the blocking calls in RSBridge.h.
enum DeviceLink {
    static func call(_ body: (UnsafeMutablePointer<CChar>, Int) -> Int32) throws {
        var buf = [CChar](repeating: 0, count: 512)
        let rc = buf.withUnsafeMutableBufferPointer { body($0.baseAddress!, $0.count) }
        if rc != 0 {
            let msg = String(cString: buf)
            throw DeviceError(message: msg.isEmpty ? "Fehler \(rc)" : msg, code: rc)
        }
    }

    /// Runs a connecting call with the remotepairing port (blocking lookup). After a
    /// failure the cached port is dropped, so the next attempt looks it up again.
    static func connecting<T>(ip: String, manual: UInt16, _ body: (UInt16) throws -> T) throws -> T {
        let port = RemotePairingPort.resolve(ip: ip, manual: manual)
        do {
            let result = try body(port)
            RemotePairingPort.confirm(port)
            return result
        } catch {
            RemotePairingPort.invalidate(failed: port)
            throw error
        }
    }

    static func withPairing<T>(_ data: Data, _ body: (UnsafePointer<UInt8>, Int) throws -> T) rethrows -> T {
        try data.withUnsafeBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            return try body(p.baseAddress!, p.count)
        }
    }
}
