import Foundation

// MARK: - DEFLATE and CRC-32
//
// Reading a ZIP archive (`BundleArchive.swift`) needs two things Foundation does not have on
// every platform this package builds for: a DEFLATE decoder and CRC-32. Both are small and
// fixed — RFC 1951 has not changed since 1996 — so they live here rather than behind a new
// dependency. The decoder follows the reference decoding procedure of RFC 1951 §3.2, one
// symbol at a time; it favours being obviously right over being fast, and it never reads or
// writes outside its buffers: every index is checked, and the output stops at a caller's limit.
//
// A stream can be wrong in two ways at once — longer than the limit *and* invalid further on.
// Which one is reported is defined, and it is what zlib does when asked for one byte more than
// the limit: the stream is too large if it yields that byte and nothing invalid stands between
// it and the next thing that would need room (or the end of the input); otherwise it is
// corrupt. The Python SDK decodes with zlib, so both SDKs give the same reason.

enum Inflate {
    enum Failure: Error {
        /// The bytes are not a DEFLATE stream, or the stream ends early.
        case corrupt
        /// The stream decodes to more than the caller's limit.
        case tooLarge
    }

    /// Decode the DEFLATE stream at the start of `input` into at most `limit` bytes. Bytes after
    /// the end of the stream are ignored.
    static func decode(_ input: [UInt8], limit: Int) throws -> [UInt8] {
        let limit = max(0, limit)
        let room = limit < Int.max ? limit + 1 : limit      // one byte more: enough to know
        var reader = BitReader(input: input)
        var output: [UInt8] = []
        output.reserveCapacity(min(room, 1 << 26))          // the limit is a claim; grow past 64 MiB
        do {
            var isLast = false
            repeat {
                isLast = try reader.bits(1) == 1
                switch try reader.bits(2) {
                case 0:
                    try reader.copyStored(into: &output, room: room)
                case 1:
                    try inflateBlock(&reader, literal: fixedLiteral, distance: fixedDistance, into: &output, room: room)
                case 2:
                    let (literal, distance) = try readCodes(&reader)
                    try inflateBlock(&reader, literal: literal, distance: distance, into: &output, room: room)
                default:
                    throw Failure.corrupt
                }
            } while !isLast
        } catch is EndOfInput {
            throw output.count > limit ? Failure.tooLarge : Failure.corrupt
        }
        guard output.count <= limit else { throw Failure.tooLarge }
        return output
    }

    // MARK: Blocks

    /// Base length and extra bits of length symbols 257…285, base distance and extra bits of
    /// distance symbols 0…29 (RFC 1951 §3.2.5).
    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                       257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                       8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                        7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    /// The order in which a dynamic block lists the lengths of its code-length code (§3.2.7).
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// The codes of a fixed block (§3.2.6).
    private static let fixedLiteral: HuffmanCode = {
        var lengths = [Int](repeating: 8, count: 288)
        for symbol in 144..<256 { lengths[symbol] = 9 }
        for symbol in 256..<280 { lengths[symbol] = 7 }
        return HuffmanCode(lengths: lengths[...])
    }()
    private static let fixedDistance = HuffmanCode(lengths: [Int](repeating: 5, count: 30)[...])

    /// Decode the literals and matches of one block, up to its end-of-block symbol. `room` is
    /// how many bytes the output may hold.
    private static func inflateBlock(_ reader: inout BitReader, literal: HuffmanCode, distance: HuffmanCode,
                                     into output: inout [UInt8], room: Int) throws {
        while true {
            let symbol = try reader.symbol(literal)
            if symbol < 256 {
                guard output.count < room else { throw Failure.tooLarge }
                output.append(UInt8(symbol))
            } else if symbol == 256 {
                return
            } else {
                let lengthSymbol = symbol - 257
                guard lengthSymbol < lengthBase.count else { throw Failure.corrupt }
                let length = lengthBase[lengthSymbol] + (try reader.bits(lengthExtra[lengthSymbol]))
                let distanceSymbol = try reader.symbol(distance)
                guard distanceSymbol < distanceBase.count else { throw Failure.corrupt }
                let back = distanceBase[distanceSymbol] + (try reader.bits(distanceExtra[distanceSymbol]))
                // With no room left the match is not looked at; with some, it has to be valid
                // before it is too long.
                guard output.count < room else { throw Failure.tooLarge }
                guard back <= output.count else { throw Failure.corrupt }
                guard length <= room - output.count else { throw Failure.tooLarge }
                // Byte by byte: a match may overlap what it writes (distance < length).
                var from = output.count - back
                for _ in 0..<length {
                    output.append(output[from])
                    from += 1
                }
            }
        }
    }

    /// Read the two codes a dynamic block starts with (§3.2.7).
    private static func readCodes(_ reader: inout BitReader) throws -> (literal: HuffmanCode, distance: HuffmanCode) {
        let literalCount = try reader.bits(5) + 257
        let distanceCount = try reader.bits(5) + 1
        let codeLengthCount = try reader.bits(4) + 4
        guard literalCount <= 286, distanceCount <= 30 else { throw Failure.corrupt }

        var codeLengths = [Int](repeating: 0, count: 19)
        for index in 0..<codeLengthCount { codeLengths[codeLengthOrder[index]] = try reader.bits(3) }
        let codeLengthCode = HuffmanCode(lengths: codeLengths[...])
        guard codeLengthCode.unused == 0 else {
            // A code-length code with no codes at all: zlib reads on, a bit a symbol, and
            // objects when the list is complete and the block has no way to end. The error
            // is reported from the same place, so a stream that ends before it is cut short.
            if codeLengthCode.longest == 0 { _ = try (0..<literalCount + distanceCount).map { _ in try reader.bits(1) } }
            throw Failure.corrupt
        }

        // The lengths of both codes come as one run-length-coded list.
        var lengths = [Int](repeating: 0, count: literalCount + distanceCount)
        var index = 0
        while index < lengths.count {
            let symbol = try reader.symbol(codeLengthCode)
            if symbol < 16 {
                lengths[index] = symbol
                index += 1
                continue
            }
            var value = 0
            let times: Int
            switch symbol {
            case 16:
                times = 3 + (try reader.bits(2))
                guard index > 0 else { throw Failure.corrupt }
                value = lengths[index - 1]
            case 17:
                times = 3 + (try reader.bits(3))
            default:
                times = 11 + (try reader.bits(7))
            }
            guard times <= lengths.count - index else { throw Failure.corrupt }
            for _ in 0..<times {
                lengths[index] = value
                index += 1
            }
        }
        guard lengths[256] != 0 else { throw Failure.corrupt }      // a block has to be able to end

        let literal = HuffmanCode(lengths: lengths[..<literalCount])
        let distance = HuffmanCode(lengths: lengths[literalCount...])
        guard literal.isUsable, distance.isUsable else { throw Failure.corrupt }
        return (literal, distance)
    }
}

/// The input ran out in the middle of the stream.
private struct EndOfInput: Error {}

/// A canonical Huffman code, built from the bit length of each symbol's code (RFC 1951 §3.2.2).
private struct HuffmanCode {
    /// How many codes there are of each bit length, 0…15.
    let count: [Int]
    /// The symbols that have a code, in the order of their codes.
    let symbols: [Int]
    /// Codes of the full binary tree that no symbol uses: 0 for a complete code, negative when
    /// the lengths ask for more codes than there are.
    let unused: Int
    /// The bit length of the longest code; 0 when no symbol has one.
    let longest: Int
    private let symbolCount: Int

    init(lengths: ArraySlice<Int>) {
        var count = [Int](repeating: 0, count: 16)
        for length in lengths { count[length] += 1 }
        var unused = 1
        for length in 1...15 where unused >= 0 { unused = unused * 2 - count[length] }

        var next = [Int](repeating: 0, count: 16)
        for length in 1..<15 { next[length + 1] = next[length] + count[length] }
        var symbols = [Int](repeating: 0, count: lengths.count)
        for (symbol, length) in lengths.enumerated() where length != 0 {
            symbols[next[length]] = symbol
            next[length] += 1
        }
        self.count = count
        self.symbols = symbols
        self.unused = unused
        self.longest = count.indices.last { $0 > 0 && count[$0] > 0 } ?? 0
        self.symbolCount = lengths.count
    }

    /// A literal/length or distance code may be incomplete only when it is a single one-bit
    /// code (a block with one distance, say); anything else incomplete or over-full is an error.
    var isUsable: Bool {
        unused == 0 || (unused > 0 && symbolCount == count[0] + count[1])
    }
}

/// The input as a stream of bits, least significant bit of each byte first (RFC 1951 §3.1.1).
private struct BitReader {
    let input: [UInt8]
    private var position = 0
    private var buffer: UInt32 = 0      // bits read from the input and not used yet
    private var available = 0           // how many; always fewer than 8 between calls

    init(input: [UInt8]) { self.input = input }

    /// The next `count` bits (0…16) as a number.
    mutating func bits(_ count: Int) throws -> Int {
        while available < count {
            guard position < input.count else { throw EndOfInput() }
            buffer |= UInt32(input[position]) << UInt32(available)
            position += 1
            available += 8
        }
        let value = buffer & ((1 << UInt32(count)) - 1)
        buffer >>= UInt32(count)
        available -= count
        return Int(value)
    }

    /// The next symbol of `code`: bits are taken one at a time until they spell a code — or
    /// are as many as its longest code has, and spell none.
    mutating func symbol(_ code: HuffmanCode) throws -> Int {
        var value = 0   // the bits so far, as a code of the current length
        var first = 0   // the first code of that length
        var index = 0   // where that length's symbols start
        for length in 1...max(1, code.longest) {
            value |= try bits(1)
            let count = code.count[length]
            if value - count < first { return code.symbols[index + (value - first)] }
            index += count
            first = (first + count) << 1
            value <<= 1
        }
        throw Inflate.Failure.corrupt
    }

    /// A stored block (§3.2.4): the rest of the current byte is skipped, then come the length,
    /// its complement, and that many bytes as they are. `room` is how many bytes the output
    /// may hold.
    mutating func copyStored(into output: inout [UInt8], room: Int) throws {
        buffer = 0
        available = 0
        guard input.count - position >= 4 else { throw EndOfInput() }
        let length = Int(input[position]) | Int(input[position + 1]) << 8
        let check = Int(input[position + 2]) | Int(input[position + 3]) << 8
        position += 4
        guard length == ~check & 0xFFFF else { throw Inflate.Failure.corrupt }
        // As much as the block promises, the input holds, and the output has room for.
        let free = room - output.count
        let copied = min(length, input.count - position, free)
        output.append(contentsOf: input[position..<position + copied])
        position += copied
        guard copied == length else {
            if copied == free { throw Inflate.Failure.tooLarge }
            throw EndOfInput()
        }
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var value = UInt32(index)
        for _ in 0..<8 { value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1 }
        return value
    }

    /// The CRC-32 of `bytes` as ZIP, gzip and PNG compute it.
    static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes { crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
        return crc ^ 0xFFFF_FFFF
    }
}
