// WordIndex.swift — компактный словарь «слово → место по частоте».
//
// Вместо 170 тыс. строк в хеш-таблице (≈13 МБ) храним отсортированный массив
// 64-битных отпечатков слов и параллельный массив мест: 12 байт на слово, ≈2 МБ.
// Поиск — двоичный, ≈17 сравнений. Вероятность совпадения отпечатков двух разных
// слов при 170 тыс. слов и 64 битах — порядка 10⁻⁹, ею можно пренебречь.

import Foundation

public struct WordIndex {
    private var hashes: [UInt64] = []
    private var ranks: [UInt32] = []

    public init() {}

    /// words — в порядке убывания частоты: место = порядковый номер, начиная с 1
    public init<S: Sequence>(words: S) where S.Element: StringProtocol {
        var pairs: [(UInt64, UInt32)] = []
        var i: UInt32 = 0
        for w in words where !w.isEmpty && w.utf8.count <= 128 {
            i += 1
            pairs.append((WordIndex.fnv1a(w.utf8), i))
        }
        pairs.sort { $0.0 != $1.0 ? $0.0 < $1.0 : $0.1 < $1.1 }
        hashes.reserveCapacity(pairs.count)
        ranks.reserveCapacity(pairs.count)
        for (h, r) in pairs where hashes.last != h {   // дубли: остаётся лучшее (меньшее) место
            hashes.append(h); ranks.append(r)
        }
    }

    public var count: Int { hashes.count }

    public func rank(_ word: String) -> Int? {
        let h = WordIndex.fnv1a(word.utf8)
        var lo = 0, hi = hashes.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let v = hashes[mid]
            if v == h { return Int(ranks[mid]) }
            if v < h { lo = mid + 1 } else { hi = mid - 1 }
        }
        return nil
    }

    public func contains(_ word: String) -> Bool { rank(word) != nil }

    static func fnv1a<C: Collection>(_ bytes: C) -> UInt64 where C.Element == UInt8 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in bytes { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }
}
