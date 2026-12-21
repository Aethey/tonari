import Foundation

nonisolated enum MessageFragments {
    static let headerSize = 8
    static let maxMessageSize = 4_096
    static let maxChunkCount = 512

    struct Chunk {
        let messageID: UInt32
        let index: Int
        let count: Int
        let payload: Data

        init(_ bytes: Data) throws {
            guard bytes.count > MessageFragments.headerSize,
                bytes.count - MessageFragments.headerSize <= MessageFragments.maxMessageSize
            else {
                throw WireError.invalidFragment
            }
            let header = Array(bytes.prefix(MessageFragments.headerSize))
            messageID = header.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            index = (Int(header[4]) << 8) | Int(header[5])
            count = (Int(header[6]) << 8) | Int(header[7])
            guard count > 0, count <= MessageFragments.maxChunkCount, index < count else { throw WireError.invalidFragment }
            payload = Data(bytes.dropFirst(MessageFragments.headerSize))
        }
    }

    static func encode(_ payload: Data, messageID: UInt32, writeLimit: Int) throws -> [Data] {
        guard writeLimit > headerSize, !payload.isEmpty else { throw WireError.invalidFragment }
        guard payload.count <= maxMessageSize else { throw WireError.messageTooLarge }
        let capacity = min(writeLimit - headerSize, payload.count)
        let count = (payload.count + capacity - 1) / capacity
        guard count <= maxChunkCount else { throw WireError.messageTooLarge }

        return (0..<count).map { index in
            let offset = payload.startIndex + index * capacity
            let end = min(offset + capacity, payload.endIndex)
            var frame = Data([
                UInt8(truncatingIfNeeded: messageID >> 24), UInt8(truncatingIfNeeded: messageID >> 16),
                UInt8(truncatingIfNeeded: messageID >> 8), UInt8(truncatingIfNeeded: messageID),
                UInt8(index >> 8), UInt8(truncatingIfNeeded: index),
                UInt8(count >> 8), UInt8(truncatingIfNeeded: count),
            ])
            frame.append(contentsOf: payload[offset..<end])
            return frame
        }
    }
}

nonisolated struct MessageReassembler {
    private struct Partial {
        let count: Int
        let createdAt: ContinuousClock.Instant
        var chunks: [Int: Data] = [:]
        var size = 0
    }

    private let clock = ContinuousClock()
    private let lifetime: Duration = .seconds(15)
    private var partials: [UInt32: Partial] = [:]
    private var recent: [UInt32: ContinuousClock.Instant] = [:]

    var nextExpiry: ContinuousClock.Instant? {
        partials.values.min(by: { $0.createdAt < $1.createdAt })?.createdAt.advanced(by: lifetime)
    }

    mutating func receive(_ bytes: Data) throws -> Data? {
        let now = clock.now
        prune(at: now)
        let chunk = try MessageFragments.Chunk(bytes)
        guard recent[chunk.messageID] == nil else { return nil }
        if partials[chunk.messageID] == nil, partials.count >= 8,
            let oldest = partials.min(by: { $0.value.createdAt < $1.value.createdAt })?.key
        {
            discard(oldest, at: now)
        }
        var partial = partials[chunk.messageID] ?? Partial(count: chunk.count, createdAt: now)
        guard partial.count == chunk.count else {
            discard(chunk.messageID, at: now)
            throw WireError.conflictingFragment
        }
        if let previous = partial.chunks[chunk.index] {
            guard previous == chunk.payload else {
                discard(chunk.messageID, at: now)
                throw WireError.conflictingFragment
            }
            return nil
        }
        partial.size += chunk.payload.count
        guard partial.size <= MessageFragments.maxMessageSize else {
            discard(chunk.messageID, at: now)
            throw WireError.messageTooLarge
        }
        partial.chunks[chunk.index] = chunk.payload
        guard partial.chunks.count == partial.count else {
            partials[chunk.messageID] = partial
            return nil
        }

        discard(chunk.messageID, at: now)
        var message = Data(capacity: partial.size)
        for index in 0..<partial.count {
            guard let bytes = partial.chunks[index] else { throw WireError.invalidFragment }
            message.append(bytes)
        }
        return message
    }

    mutating func pruneExpired() {
        prune(at: clock.now)
    }

    private mutating func prune(at now: ContinuousClock.Instant) {
        let expired = partials.filter { $0.value.createdAt.duration(to: now) >= lifetime }.map(\.key)
        recent = recent.filter { $0.value.duration(to: now) < lifetime }
        for id in expired { discard(id, at: now) }
    }

    private mutating func discard(_ messageID: UInt32, at now: ContinuousClock.Instant) {
        partials.removeValue(forKey: messageID)
        if recent.count >= 256, let oldest = recent.min(by: { $0.value < $1.value })?.key {
            recent.removeValue(forKey: oldest)
        }
        recent[messageID] = now
    }
}
