//
//  MinimalZipWriter.swift
//  MicroCodeAgentKit
//
//  Dependency-free, in-memory ZIP (PKZIP 2.0) writer used to package OOXML
//  documents (.docx). Entries are raw-DEFLATE compressed with Apple's
//  Compression framework and fall back to STORE when compression does not help.
//  No subprocesses, no temp directories, deterministic output for a given input.
//

import Foundation
import Compression

public struct MinimalZipWriter {
    public enum ZipError: Error, LocalizedError {
        case tooManyEntries
        case entryTooLarge(String)
        case duplicateEntry(String)

        public var errorDescription: String? {
            switch self {
            case .tooManyEntries: return "ZIP archive exceeds 65,535 entries."
            case .entryTooLarge(let name): return "ZIP entry '\(name)' exceeds the 4 GiB ZIP32 limit."
            case .duplicateEntry(let name): return "ZIP entry '\(name)' was added twice."
            }
        }
    }

    private struct Entry {
        let name: Data
        let crc: UInt32
        let method: UInt16
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
    }

    private var archive = Data()
    private var entries: [Entry] = []
    private var names: Set<String> = []
    private let dosTime: UInt16
    private let dosDate: UInt16

    public init(modificationDate: Date = Date()) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents(in: TimeZone.current, from: modificationDate)
        // Split into explicitly typed steps: a single mixed Optional/shift expression exceeds the
        // type-checker time budget on slower CI runners.
        let year: Int = max(1980, min(2107, c.year ?? 1980))
        let month: Int = c.month ?? 1
        let day: Int = c.day ?? 1
        let hour: Int = c.hour ?? 0
        let minute: Int = c.minute ?? 0
        let second: Int = c.second ?? 0
        let packedDate: Int = ((year - 1980) << 9) | (month << 5) | day
        let packedTime: Int = (hour << 11) | (minute << 5) | (second / 2)
        dosDate = UInt16(truncatingIfNeeded: packedDate)
        dosTime = UInt16(truncatingIfNeeded: packedTime)
    }

    public mutating func addFile(path: String, data: Data) throws {
        guard !names.contains(path) else { throw ZipError.duplicateEntry(path) }
        guard entries.count < 0xFFFF else { throw ZipError.tooManyEntries }
        guard data.count < Int(UInt32.max), archive.count < Int(UInt32.max) else { throw ZipError.entryTooLarge(path) }
        names.insert(path)

        let nameData = Data(path.utf8)
        let crc = MinimalZipWriter.crc32(data)
        var method: UInt16 = 0
        var payload = data
        if let deflated = MinimalZipWriter.rawDeflate(data), deflated.count < data.count {
            method = 8
            payload = deflated
        }

        let offset = UInt32(archive.count)
        // Local file header
        archive.appendLE(UInt32(0x04034B50))
        archive.appendLE(UInt16(20))          // version needed
        archive.appendLE(UInt16(0x0800))      // general purpose flag: UTF-8 file names
        archive.appendLE(method)
        archive.appendLE(dosTime)
        archive.appendLE(dosDate)
        archive.appendLE(crc)
        archive.appendLE(UInt32(payload.count))
        archive.appendLE(UInt32(data.count))
        archive.appendLE(UInt16(nameData.count))
        archive.appendLE(UInt16(0))           // extra field length
        archive.append(nameData)
        archive.append(payload)

        entries.append(Entry(
            name: nameData,
            crc: crc,
            method: method,
            compressedSize: UInt32(payload.count),
            uncompressedSize: UInt32(data.count),
            localHeaderOffset: offset
        ))
    }

    public mutating func addFile(path: String, string: String) throws {
        try addFile(path: path, data: Data(string.utf8))
    }

    /// Returns the finished archive (central directory + end-of-central-directory record appended).
    public func finalize() -> Data {
        var out = archive
        let cdOffset = UInt32(out.count)
        for e in entries {
            out.appendLE(UInt32(0x02014B50))
            out.appendLE(UInt16(20))          // version made by
            out.appendLE(UInt16(20))          // version needed
            out.appendLE(UInt16(0x0800))
            out.appendLE(e.method)
            out.appendLE(dosTime)
            out.appendLE(dosDate)
            out.appendLE(e.crc)
            out.appendLE(e.compressedSize)
            out.appendLE(e.uncompressedSize)
            out.appendLE(UInt16(e.name.count))
            out.appendLE(UInt16(0))           // extra
            out.appendLE(UInt16(0))           // comment
            out.appendLE(UInt16(0))           // disk number start
            out.appendLE(UInt16(0))           // internal attributes
            out.appendLE(UInt32(0))           // external attributes
            out.appendLE(e.localHeaderOffset)
            out.append(e.name)
        }
        let cdSize = UInt32(out.count) - cdOffset
        out.appendLE(UInt32(0x06054B50))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(0))
        out.appendLE(UInt16(entries.count))
        out.appendLE(UInt16(entries.count))
        out.appendLE(cdSize)
        out.appendLE(cdOffset)
        out.appendLE(UInt16(0))
        return out
    }

    // MARK: - Raw DEFLATE (RFC 1951) via Apple Compression

    static func rawDeflate(_ input: Data) -> Data? {
        guard !input.isEmpty else { return nil }
        let capacity = input.count + input.count / 2 + 1024
        var output = Data(count: capacity)
        let written: Int = output.withUnsafeMutableBytes { dst in
            input.withUnsafeBytes { src in
                guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                      let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                // COMPRESSION_ZLIB emits raw DEFLATE without zlib header/trailer, which is exactly what ZIP method 8 expects.
                return compression_encode_buffer(d, capacity, s, input.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        output.count = written
        return output
    }

    // MARK: - CRC-32 (IEEE 802.3)

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    public static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { raw in
            for byte in raw.bindMemory(to: UInt8.self) {
                crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }
}

private extension Data {
    mutating func appendLE(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
    mutating func appendLE(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
