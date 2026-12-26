import LLCCore

/// Single producer (input IOProc), single consumer (decode thread) queue of burst payloads.
/// Built on the float ring: one value per byte, so no extra atomics are needed.
final class BurstPipe {
    static let maxPayload = 65536
    private static let capacity: UInt32 = 1 << 18

    private let ring: OpaquePointer
    private let inbound = UnsafeMutablePointer<Float>.allocate(capacity: maxPayload + 2)
    private let outbound = UnsafeMutablePointer<Float>.allocate(capacity: maxPayload)

    init?() {
        guard let ring = llc_ring_create(1, Self.capacity) else {
            inbound.deallocate()
            outbound.deallocate()
            return nil
        }
        self.ring = ring
    }

    deinit {
        llc_ring_destroy(ring)
        inbound.deallocate()
        outbound.deallocate()
    }

    /// Real-time safe. A burst that does not fit whole is dropped.
    func push(kind: UInt32, payload: UnsafePointer<UInt8>, size: Int) -> Bool {
        let total = UInt32(size + 2)
        guard size > 0, size <= Self.maxPayload, llc_ring_fill(ring) + total <= Self.capacity else { return false }
        inbound[0] = Float(kind)
        inbound[1] = Float(size)
        for i in 0..<size { inbound[i + 2] = Float(payload[i]) }
        return llc_ring_write(ring, inbound, total) == total
    }

    /// Copies the next burst into `bytes`, which holds `maxPayload`.
    func pop(into bytes: UnsafeMutablePointer<UInt8>) -> (kind: UInt32, size: Int)? {
        var header: (Float, Float) = (0, 0)
        guard llc_ring_fill(ring) >= 2 else { return nil }
        let read = withUnsafeMutableBytes(of: &header) {
            llc_ring_read(ring, $0.baseAddress!.assumingMemoryBound(to: Float.self), 2)
        }
        let size = Int(header.1)
        guard read == 2, size > 0, size <= Self.maxPayload,
              llc_ring_read(ring, outbound, UInt32(size)) == UInt32(size) else { return nil }
        for i in 0..<size { bytes[i] = UInt8(outbound[i]) }
        return (UInt32(header.0), size)
    }
}
