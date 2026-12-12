import Foundation

/// Finds the small preview JPEG that cameras and phones embed in a photo's EXIF
/// header, given just the start of the file.
///
/// ImageIO can't be used for this on a partial file: asked for a thumbnail, it
/// decodes whatever part of the main image it has, leaving the rest gray. This
/// only ever returns the embedded preview's own, complete bytes.
nonisolated enum ExifThumbnail {
    struct Result {
        /// A standalone JPEG.
        let jpegData: Data
        /// The photo's EXIF orientation (1–8), which the preview doesn't carry itself.
        let orientation: Int
    }

    static func extract(from data: Data) -> Result? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }

        // Walk the JPEG's segments to the APP1 "Exif" one.
        var index = 2
        while index + 4 <= bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]

            if marker == 0xFF { index += 1; continue } // fill byte
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { index += 2; continue } // no length
            if marker == 0xDA || marker == 0xD9 { return nil } // image data starts: no EXIF

            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            let segmentStart = index + 4
            let segmentEnd = index + 2 + length
            guard length >= 2, segmentEnd <= bytes.count else { return nil }

            if marker == 0xE1,
               segmentEnd - segmentStart > 6,
               Array(bytes[segmentStart..<segmentStart + 6]) == [0x45, 0x78, 0x69, 0x66, 0x00, 0x00] {
                return thumbnail(inTIFF: bytes, from: segmentStart + 6, to: segmentEnd)
            }

            index = segmentEnd
        }
        return nil
    }

    /// Reads IFD0 (for orientation) and IFD1 (the thumbnail's offset and length).
    private static func thumbnail(inTIFF bytes: [UInt8], from base: Int, to end: Int) -> Result? {
        guard base + 8 <= end else { return nil }

        let littleEndian: Bool
        switch (bytes[base], bytes[base + 1]) {
        case (0x49, 0x49): littleEndian = true
        case (0x4D, 0x4D): littleEndian = false
        default: return nil
        }

        func u16(_ offset: Int) -> Int? {
            guard offset >= base, offset + 2 <= end else { return nil }
            let a = Int(bytes[offset]), b = Int(bytes[offset + 1])
            return littleEndian ? a | b << 8 : a << 8 | b
        }

        func u32(_ offset: Int) -> Int? {
            guard let low = u16(littleEndian ? offset : offset + 2),
                  let high = u16(littleEndian ? offset + 2 : offset)
            else { return nil }
            return high << 16 | low
        }

        /// A tag's value: SHORT (type 3) or LONG (type 4), stored inline.
        func value(atEntry entry: Int) -> Int? {
            switch u16(entry + 2) {
            case 3: u16(entry + 8)
            case 4: u32(entry + 8)
            default: nil
            }
        }

        guard let ifd0Offset = u32(base + 4) else { return nil }
        let ifd0 = base + ifd0Offset
        guard let ifd0Count = u16(ifd0) else { return nil }

        var orientation = 1
        for entryIndex in 0..<ifd0Count {
            let entry = ifd0 + 2 + entryIndex * 12
            if u16(entry) == 0x0112, let value = value(atEntry: entry), (1...8).contains(value) {
                orientation = value
            }
        }

        guard let ifd1Offset = u32(ifd0 + 2 + ifd0Count * 12), ifd1Offset != 0 else { return nil }
        let ifd1 = base + ifd1Offset
        guard let ifd1Count = u16(ifd1) else { return nil }

        var thumbnailOffset: Int?
        var thumbnailLength: Int?
        for entryIndex in 0..<ifd1Count {
            let entry = ifd1 + 2 + entryIndex * 12
            switch u16(entry) {
            case 0x0201: thumbnailOffset = value(atEntry: entry)
            case 0x0202: thumbnailLength = value(atEntry: entry)
            default: break
            }
        }

        guard let thumbnailOffset, let thumbnailLength, thumbnailLength > 0 else { return nil }
        let start = base + thumbnailOffset
        guard start > base, start + thumbnailLength <= end else { return nil }

        let jpeg = Data(bytes[start..<start + thumbnailLength])
        guard jpeg.starts(with: [0xFF, 0xD8]) else { return nil }
        return Result(jpegData: jpeg, orientation: orientation)
    }
}
