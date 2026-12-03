import Compression
import Foundation

enum PetMedicalZipError: LocalizedError {
    case cannotOpenArchive
    case invalidArchiveFormat
    case unsupportedFeatures
    case corruptedArchive
    case unsafeEntryPath
    case archiveTooLarge
    case entryTooLarge

    var errorDescription: String? {
        switch self {
        case .cannotOpenArchive:
            return "无法打开或创建备份压缩包。"
        case .invalidArchiveFormat:
            return "文件不是有效的 .zip 备份包。"
        case .unsupportedFeatures:
            return "不支持加密、分卷或 ZIP64 超大压缩包。"
        case .corruptedArchive:
            return "压缩包内容损坏或校验失败，请重新选择备份文件。"
        case .unsafeEntryPath:
            return "压缩包内包含非法文件路径，已中止导入。"
        case .archiveTooLarge:
            return "附件总体积超出单卷 ZIP 上限（4 GB）。"
        case .entryTooLarge:
            return "压缩包内单个文件体积异常过大，无法解压。"
        }
    }
}

/// 轻量零依赖标准 ZIP 流式读写器（Method 0 Store / Method 8 Raw Deflate + IEEE CRC32 校验）
enum PetMedicalZipArchive {
    private static let localHeaderSig: UInt32 = 0x04034B50
    private static let centralHeaderSig: UInt32 = 0x02014B50
    private static let eocdSig: UInt32 = 0x06054B50
    private static let utf8Flag: UInt16 = 0x0800
    private static let maxEntryUncompressedBytes = 256 * 1024 * 1024

    private static let crc32Table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func crc32(_ data: Data) -> UInt32 {
        guard !data.isEmpty else { return 0 }
        var crc: UInt32 = 0xFFFFFFFF
        data.withUnsafeBytes { rawBuffer in
            for byte in rawBuffer {
                let idx = Int((crc ^ UInt32(byte)) & 0xFF)
                crc = crc32Table[idx] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFFFFFF
    }

    final class Writer {
        private struct CentralEntry {
            let nameData: Data
            let method: UInt16
            let dosTime: UInt16
            let dosDate: UInt16
            let crc32: UInt32
            let compressedSize: UInt32
            let uncompressedSize: UInt32
            let localHeaderOffset: UInt32
        }

        private let handle: FileHandle
        private var currentOffset: UInt64 = 0
        private var entries: [CentralEntry] = []
        private var finalized = false

        init(outputURL: URL) throws {
            let fm = FileManager.default
            try fm.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: outputURL.path) {
                try fm.removeItem(at: outputURL)
            }
            guard fm.createFile(atPath: outputURL.path, contents: nil),
                  let handle = try? FileHandle(forWritingTo: outputURL) else {
                throw PetMedicalZipError.cannotOpenArchive
            }
            self.handle = handle
        }

        deinit {
            if !finalized {
                try? handle.close()
            }
        }

        func addData(
            _ data: Data,
            archivePath: String,
            modifiedAt: Date = Date(),
            compress: Bool
        ) throws {
            guard !finalized else { throw PetMedicalZipError.cannotOpenArchive }
            guard entries.count < Int(UInt16.max) else {
                throw PetMedicalZipError.archiveTooLarge
            }
            guard let cleanPath = PetMedicalZipArchive.sanitizedRelativePath(archivePath),
                  let nameData = cleanPath.data(using: .utf8),
                  nameData.count <= Int(UInt16.max) else {
                throw PetMedicalZipError.unsafeEntryPath
            }
            guard data.count <= Int(UInt32.max), currentOffset <= UInt64(UInt32.max) else {
                throw PetMedicalZipError.archiveTooLarge
            }

            let crc = PetMedicalZipArchive.crc32(data)
            let method: UInt16
            let payload: Data
            if compress, let deflated = PetMedicalZipArchive.deflateRaw(data) {
                method = 8
                payload = deflated
            } else {
                method = 0
                payload = data
            }

            let projectedEnd = currentOffset + 30 + UInt64(nameData.count) + UInt64(payload.count)
            guard projectedEnd <= UInt64(UInt32.max) else {
                throw PetMedicalZipError.archiveTooLarge
            }

            let (dosTime, dosDate) = PetMedicalZipArchive.dosDateTime(for: modifiedAt)
            let localOffset = UInt32(currentOffset)
            let compSize = UInt32(payload.count)
            let uncompSize = UInt32(data.count)

            var localHeader = Data(capacity: 30 + nameData.count)
            localHeader.appendLE(PetMedicalZipArchive.localHeaderSig)
            localHeader.appendLE(UInt16(20))
            localHeader.appendLE(PetMedicalZipArchive.utf8Flag)
            localHeader.appendLE(method)
            localHeader.appendLE(dosTime)
            localHeader.appendLE(dosDate)
            localHeader.appendLE(crc)
            localHeader.appendLE(compSize)
            localHeader.appendLE(uncompSize)
            localHeader.appendLE(UInt16(nameData.count))
            localHeader.appendLE(UInt16(0))
            localHeader.append(nameData)

            try handle.write(contentsOf: localHeader)
            if !payload.isEmpty {
                try handle.write(contentsOf: payload)
            }

            entries.append(CentralEntry(
                nameData: nameData,
                method: method,
                dosTime: dosTime,
                dosDate: dosDate,
                crc32: crc,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                localHeaderOffset: localOffset
            ))
            currentOffset = projectedEnd
        }

        func addFile(
            at fileURL: URL,
            archivePath: String,
            compress: Bool
        ) throws {
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            let modDate = (try? fileURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            try addData(data, archivePath: archivePath, modifiedAt: modDate, compress: compress)
        }

        func finalize() throws {
            guard !finalized else { return }
            let cdStartOffset = currentOffset
            guard cdStartOffset <= UInt64(UInt32.max) else {
                throw PetMedicalZipError.archiveTooLarge
            }

            var centralDir = Data()
            for entry in entries {
                var header = Data(capacity: 46 + entry.nameData.count)
                header.appendLE(PetMedicalZipArchive.centralHeaderSig)
                header.appendLE(UInt16(0x031E))
                header.appendLE(UInt16(20))
                header.appendLE(PetMedicalZipArchive.utf8Flag)
                header.appendLE(entry.method)
                header.appendLE(entry.dosTime)
                header.appendLE(entry.dosDate)
                header.appendLE(entry.crc32)
                header.appendLE(entry.compressedSize)
                header.appendLE(entry.uncompressedSize)
                header.appendLE(UInt16(entry.nameData.count))
                header.appendLE(UInt16(0))
                header.appendLE(UInt16(0))
                header.appendLE(UInt16(0))
                header.appendLE(UInt16(0))
                header.appendLE(UInt32(0))
                header.appendLE(entry.localHeaderOffset)
                header.append(entry.nameData)
                centralDir.append(header)
            }

            let cdSize = UInt64(centralDir.count)
            guard cdStartOffset + cdSize + 22 <= UInt64(UInt32.max) else {
                throw PetMedicalZipError.archiveTooLarge
            }

            var eocd = Data(capacity: 22)
            eocd.appendLE(PetMedicalZipArchive.eocdSig)
            eocd.appendLE(UInt16(0))
            eocd.appendLE(UInt16(0))
            eocd.appendLE(UInt16(entries.count))
            eocd.appendLE(UInt16(entries.count))
            eocd.appendLE(UInt32(cdSize))
            eocd.appendLE(UInt32(cdStartOffset))
            eocd.appendLE(UInt16(0))

            try handle.write(contentsOf: centralDir)
            try handle.write(contentsOf: eocd)
            try handle.close()
            finalized = true
        }
    }

    static func readEntries(
        from archiveURL: URL,
        handler: (_ archivePath: String, _ data: Data) throws -> Void
    ) throws {
        guard let handle = try? FileHandle(forReadingFrom: archiveURL) else {
            throw PetMedicalZipError.cannotOpenArchive
        }
        defer { try? handle.close() }

        let fileSize = try handle.seekToEnd()
        guard fileSize >= 22 else {
            throw PetMedicalZipError.invalidArchiveFormat
        }

        let tailLength = Int(Swift.min(fileSize, UInt64(22 + 65535)))
        let tailStart = fileSize - UInt64(tailLength)
        try handle.seek(toOffset: tailStart)
        guard let tailData = try handle.read(upToCount: tailLength), tailData.count == tailLength else {
            throw PetMedicalZipError.invalidArchiveFormat
        }

        guard let eocdRelativeOffset = findEOCDOffset(in: tailData) else {
            throw PetMedicalZipError.invalidArchiveFormat
        }

        let diskNumber = tailData.readUInt16LE(at: eocdRelativeOffset + 4) ?? 0
        let cdDisk = tailData.readUInt16LE(at: eocdRelativeOffset + 6) ?? 0
        let entriesOnDisk = tailData.readUInt16LE(at: eocdRelativeOffset + 8) ?? 0
        let totalEntries = tailData.readUInt16LE(at: eocdRelativeOffset + 10) ?? 0
        let cdSize = tailData.readUInt32LE(at: eocdRelativeOffset + 12) ?? 0
        let cdOffset = tailData.readUInt32LE(at: eocdRelativeOffset + 16) ?? 0

        if diskNumber != 0 || cdDisk != 0 || entriesOnDisk != totalEntries {
            throw PetMedicalZipError.unsupportedFeatures
        }
        if totalEntries == UInt16.max || cdSize == UInt32.max || cdOffset == UInt32.max {
            throw PetMedicalZipError.unsupportedFeatures
        }

        let eocdAbsoluteOffset = tailStart + UInt64(eocdRelativeOffset)
        guard UInt64(cdOffset) + UInt64(cdSize) <= eocdAbsoluteOffset else {
            throw PetMedicalZipError.corruptedArchive
        }

        let cdData: Data
        if cdSize == 0 {
            cdData = Data()
        } else {
            try handle.seek(toOffset: UInt64(cdOffset))
            guard let readCD = try handle.read(upToCount: Int(cdSize)), readCD.count == Int(cdSize) else {
                throw PetMedicalZipError.corruptedArchive
            }
            cdData = readCD
        }

        var cursor = 0
        for _ in 0..<Int(totalEntries) {
            guard cursor + 46 <= cdData.count,
                  cdData.readUInt32LE(at: cursor) == centralHeaderSig else {
                throw PetMedicalZipError.corruptedArchive
            }

            let flags = cdData.readUInt16LE(at: cursor + 8) ?? 0
            let method = cdData.readUInt16LE(at: cursor + 10) ?? 0
            let expectedCRC = cdData.readUInt32LE(at: cursor + 16) ?? 0
            let compressedSize = cdData.readUInt32LE(at: cursor + 20) ?? 0
            let uncompressedSize = cdData.readUInt32LE(at: cursor + 24) ?? 0
            let nameLen = Int(cdData.readUInt16LE(at: cursor + 28) ?? 0)
            let extraLen = Int(cdData.readUInt16LE(at: cursor + 30) ?? 0)
            let commentLen = Int(cdData.readUInt16LE(at: cursor + 32) ?? 0)
            let localHeaderOffset = cdData.readUInt32LE(at: cursor + 42) ?? 0

            guard cursor + 46 + nameLen + extraLen + commentLen <= cdData.count else {
                throw PetMedicalZipError.corruptedArchive
            }

            let nameSlice = cdData.subdata(in: (cursor + 46)..<(cursor + 46 + nameLen))
            cursor += 46 + nameLen + extraLen + commentLen

            if (flags & 0x0001) != 0 {
                throw PetMedicalZipError.unsupportedFeatures
            }
            guard method == 0 || method == 8 else {
                throw PetMedicalZipError.unsupportedFeatures
            }

            let rawName = String(data: nameSlice, encoding: .utf8)
                ?? String(data: nameSlice, encoding: .isoLatin1)
                ?? ""
            if rawName.hasSuffix("/") {
                continue
            }
            guard let cleanPath = sanitizedRelativePath(rawName) else {
                throw PetMedicalZipError.unsafeEntryPath
            }

            guard UInt64(localHeaderOffset) + 30 <= UInt64(cdOffset) else {
                throw PetMedicalZipError.corruptedArchive
            }
            try handle.seek(toOffset: UInt64(localHeaderOffset))
            guard let localHeader = try handle.read(upToCount: 30),
                  localHeader.count == 30,
                  localHeader.readUInt32LE(at: 0) == localHeaderSig else {
                throw PetMedicalZipError.corruptedArchive
            }
            let localNameLen = Int(localHeader.readUInt16LE(at: 26) ?? 0)
            let localExtraLen = Int(localHeader.readUInt16LE(at: 28) ?? 0)
            let dataStart = UInt64(localHeaderOffset) + 30 + UInt64(localNameLen) + UInt64(localExtraLen)
            guard dataStart + UInt64(compressedSize) <= UInt64(cdOffset) else {
                throw PetMedicalZipError.corruptedArchive
            }
            guard Int(uncompressedSize) <= maxEntryUncompressedBytes else {
                throw PetMedicalZipError.entryTooLarge
            }

            let compressedPayload: Data
            if compressedSize == 0 {
                compressedPayload = Data()
            } else {
                try handle.seek(toOffset: dataStart)
                guard let readPayload = try handle.read(upToCount: Int(compressedSize)),
                      readPayload.count == Int(compressedSize) else {
                    throw PetMedicalZipError.corruptedArchive
                }
                compressedPayload = readPayload
            }

            let decodedData: Data
            if method == 0 {
                guard compressedPayload.count == Int(uncompressedSize) else {
                    throw PetMedicalZipError.corruptedArchive
                }
                decodedData = compressedPayload
            } else {
                decodedData = try inflateRaw(compressedPayload, expectedSize: Int(uncompressedSize))
            }

            guard crc32(decodedData) == expectedCRC else {
                throw PetMedicalZipError.corruptedArchive
            }

            try handler(cleanPath, decodedData)
        }
    }

    private static func findEOCDOffset(in tailData: Data) -> Int? {
        guard tailData.count >= 22 else { return nil }
        var idx = tailData.count - 22
        while idx >= 0 {
            if tailData.readUInt32LE(at: idx) == eocdSig {
                let commentLen = Int(tailData.readUInt16LE(at: idx + 20) ?? 0)
                if idx + 22 + commentLen == tailData.count {
                    return idx
                }
            }
            if idx == 0 { break }
            idx -= 1
        }
        return nil
    }

    private static func sanitizedRelativePath(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.contains("\\"), !raw.contains("\0") else {
            return nil
        }
        var path = raw
        while path.hasPrefix("/") {
            path.removeFirst()
        }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !segments.isEmpty else { return nil }
        for seg in segments {
            if seg.isEmpty || seg == "." || seg == ".." {
                return nil
            }
        }
        return segments.joined(separator: "/")
    }

    private static func deflateRaw(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let capacity = data.count + 64
        var output = Data(count: capacity)
        let encodedCount: Int = output.withUnsafeMutableBytes { dstRaw in
            data.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcPtr = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_encode_buffer(
                    dstPtr,
                    capacity,
                    srcPtr,
                    data.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard encodedCount > 0, encodedCount < data.count else {
            return nil
        }
        output.count = encodedCount
        return output
    }

    private static func inflateRaw(_ compressed: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0, expectedSize <= maxEntryUncompressedBytes else {
            throw PetMedicalZipError.entryTooLarge
        }
        if expectedSize == 0 {
            return Data()
        }
        guard !compressed.isEmpty else {
            throw PetMedicalZipError.corruptedArchive
        }
        var output = Data(count: expectedSize + 1)
        let decodedCount: Int = output.withUnsafeMutableBytes { dstRaw in
            compressed.withUnsafeBytes { srcRaw in
                guard let dstPtr = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let srcPtr = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return 0
                }
                return compression_decode_buffer(
                    dstPtr,
                    expectedSize + 1,
                    srcPtr,
                    compressed.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == expectedSize else {
            throw PetMedicalZipError.corruptedArchive
        }
        output.count = expectedSize
        return output
    }

    private static func dosDateTime(for date: Date) -> (time: UInt16, date: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = Swift.min(2107, Swift.max(1980, comps.year ?? 2026))
        let month = Swift.min(12, Swift.max(1, comps.month ?? 1))
        let day = Swift.min(31, Swift.max(1, comps.day ?? 1))
        let hour = Swift.min(23, Swift.max(0, comps.hour ?? 0))
        let minute = Swift.min(59, Swift.max(0, comps.minute ?? 0))
        let second = Swift.min(59, Swift.max(0, comps.second ?? 0))

        let dosTime = UInt16((hour << 11) | (minute << 5) | (second >> 1))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendLE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    func readUInt16LE(at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= count else { return nil }
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1]) << 8
        return b0 | b1
    }

    func readUInt32LE(at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= count else { return nil }
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1]) << 8
        let b2 = UInt32(self[startIndex + offset + 2]) << 16
        let b3 = UInt32(self[startIndex + offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
