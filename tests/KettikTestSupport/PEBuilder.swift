import Foundation

/// Собирает минимальную Windows-программу (PE) с заданной таблицей импорта.
public enum PEBuilder {
    public static func make(is64Bit: Bool = true, imports: [String] = [], delayImports: [String] = [],
                     oldStyleDelay: Bool = false) -> Data {
        let imageBase: UInt64 = is64Bit ? 0x1_4000_0000 : 0x40_0000
        let optionalSize = is64Bit ? 240 : 224
        let peOffset = 0x80
        let sectionTableOffset = peOffset + 24 + optionalSize
        let sectionRVA = 0x1000, sectionRaw = 0x200, sectionSize = 0x1000
        var bytes = [UInt8](repeating: 0, count: sectionRaw + sectionSize)
        func put16(_ o: Int, _ v: Int) { bytes[o] = UInt8(v & 0xFF); bytes[o + 1] = UInt8((v >> 8) & 0xFF) }
        func put32(_ o: Int, _ v: Int) { put16(o, v & 0xFFFF); put16(o + 2, (v >> 16) & 0xFFFF) }
        func put64(_ o: Int, _ v: UInt64) { put32(o, Int(v & 0xFFFF_FFFF)); put32(o + 4, Int(v >> 32)) }

        bytes[0] = 0x4D; bytes[1] = 0x5A
        put32(0x3C, peOffset)
        bytes[peOffset] = 0x50; bytes[peOffset + 1] = 0x45
        put16(peOffset + 4, is64Bit ? 0x8664 : 0x14C)
        put16(peOffset + 6, 1)
        put16(peOffset + 20, optionalSize)
        let optional = peOffset + 24
        put16(optional, is64Bit ? 0x20B : 0x10B)
        if is64Bit { put64(optional + 24, imageBase) } else { put32(optional + 28, Int(imageBase)) }
        let directories = optional + (is64Bit ? 112 : 96)
        put32(directories - 4, 16)

        // Раздел: таблица импорта с 0x1000, отложенный импорт с 0x1200, имена с 0x1400.
        put32(sectionTableOffset + 8, sectionSize)
        put32(sectionTableOffset + 12, sectionRVA)
        put32(sectionTableOffset + 16, sectionSize)
        put32(sectionTableOffset + 20, sectionRaw)
        var nameRVA = 0x1400
        func addName(_ name: String) -> Int {
            let rva = nameRVA
            for (i, c) in name.utf8.enumerated() { bytes[sectionRaw + rva - sectionRVA + i] = c }
            nameRVA += name.utf8.count + 1
            return rva
        }
        if !imports.isEmpty {
            put32(directories + 8, 0x1000)
            for (i, dll) in imports.enumerated() { put32(sectionRaw + i * 20 + 12, addName(dll)) }
        }
        if !delayImports.isEmpty {
            put32(directories + 13 * 8, 0x1200)
            for (i, dll) in delayImports.enumerated() {
                let entry = sectionRaw + 0x200 + i * 32
                let rva = addName(dll)
                if oldStyleDelay {
                    put32(entry + 4, Int(UInt64(rva) + imageBase))
                } else {
                    put32(entry, 1)
                    put32(entry + 4, rva)
                }
            }
        }
        return Data(bytes)
    }
}
