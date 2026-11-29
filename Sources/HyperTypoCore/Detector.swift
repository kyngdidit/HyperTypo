// Detector.swift — распознавание «слово набрано не в той раскладке».
// Чистый Swift (только Foundation): собирается и тестируется без интерфейса.
// Алгоритм перенесён из версии для Hammerspoon (detector.lua 1.2.2).

import Foundation

public enum Lang: String, CaseIterable {
    case en, ru
    public var other: Lang { self == .en ? .ru : .en }
}

/// Одно нажатие физической клавиши. Класс (а не struct): одни и те же нажатия
/// лежат и в буфере, и в исправляемом фрагменте, и после перенабора у них меняется `ch`.
public final class KeyStroke {
    public let code: Int
    public let shift: Bool
    public var ch: String
    public init(code: Int, shift: Bool, ch: String) { self.code = code; self.shift = shift; self.ch = ch }
}

public final class Detector {
    // Физическая клавиша (keycode macOS, QWERTY) -> [en, EN(shift), ru, RU(shift)]; русская — «Русская – ПК»
    public static let keys: [Int: [String]] = [
        12: ["q","Q","й","Й"], 13: ["w","W","ц","Ц"], 14: ["e","E","у","У"],
        15: ["r","R","к","К"], 17: ["t","T","е","Е"], 16: ["y","Y","н","Н"],
        32: ["u","U","г","Г"], 34: ["i","I","ш","Ш"], 31: ["o","O","щ","Щ"],
        35: ["p","P","з","З"], 33: ["[","{","х","Х"], 30: ["]","}","ъ","Ъ"],
        0:  ["a","A","ф","Ф"], 1:  ["s","S","ы","Ы"], 2:  ["d","D","в","В"],
        3:  ["f","F","а","А"], 5:  ["g","G","п","П"], 4:  ["h","H","р","Р"],
        38: ["j","J","о","О"], 40: ["k","K","л","Л"], 37: ["l","L","д","Д"],
        41: [";",":","ж","Ж"], 39: ["'","\"","э","Э"],
        6:  ["z","Z","я","Я"], 7:  ["x","X","ч","Ч"], 8:  ["c","C","с","С"],
        9:  ["v","V","м","М"], 11: ["b","B","и","И"], 45: ["n","N","т","Т"],
        46: ["m","M","ь","Ь"], 43: [",","<","б","Б"], 47: [".",">","ю","Ю"],
        44: ["/","?",".",","], 50: ["`","~","ё","Ё"],
        18: ["1","!","1","!"], 19: ["2","@","2","\""], 20: ["3","#","3","№"],
        21: ["4","$","4",";"], 23: ["5","%","5","%"], 22: ["6","^","6",":"],
        26: ["7","&","7","?"], 28: ["8","*","8","*"], 25: ["9","(","9","("],
        29: ["0",")","0",")"], 27: ["-","_","-","_"], 24: ["=","+","=","+"],
        42: ["\\","|","\\","/"], 49: [" "," "," "," "],
    ]

    public static func char(_ code: Int, _ shift: Bool, _ lang: Lang) -> String? {
        guard let k = keys[code] else { return nil }
        return k[(lang == .en ? 0 : 2) + (shift ? 1 : 0)]
    }

    /// map[.en]: «набрано в en, имелось в виду ru» (и наоборот)
    static let map: [Lang: [String: String]] = {
        var en: [String: String] = [:], ru: [String: String] = [:]
        for code in keys.keys.sorted() {
            let k = keys[code]!
            for s in 0...1 where k[s] != k[2 + s] {
                if en[k[s]] == nil { en[k[s]] = k[2 + s] }
                if ru[k[2 + s]] == nil { ru[k[2 + s]] = k[s] }
            }
        }
        return [.en: en, .ru: ru]
    }()

    private static let lowerMap: [String: String] = {
        var m: [String: String] = [:]
        for (_, k) in keys { m[k[1]] = k[0]; m[k[3]] = k[2] }
        return m
    }()

    public static func lower(_ s: String) -> String {
        var out = ""
        for c in s { let cs = String(c); out += lowerMap[cs] ?? cs }
        return out
    }

    public static func guessLang(_ s: String) -> Lang {
        var lat = 0, cyr = 0
        for u in s.unicodeScalars {
            let v = u.value
            if (65...90).contains(v) || (97...122).contains(v) { lat += 1 }
            else if (0x410...0x44F).contains(v) || v == 0x401 || v == 0x451 { cyr += 1 }
        }
        return cyr > lat ? .ru : .en
    }

    public static func convertText(_ s: String, from: Lang? = nil) -> (String, Lang) {
        let f = from ?? guessLang(s)
        let m = map[f] ?? [:]
        var out = ""
        for c in s { let cs = String(c); out += m[cs] ?? cs }
        return (out, f.other)
    }

    static func isLetter(_ c: String, _ lang: Lang) -> Bool {
        if lang == .en {
            if c == "'" { return true }
            guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value else { return false }
            return (97...122).contains(v)
        }
        guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value else { return false }
        return (0x430...0x44F).contains(v) || v == 0x451 || (0x410...0x42F).contains(v) || v == 0x401
    }

    /// [SECURITY] слово только из букв и разумной длины — можно сохранить на диск
    public static func isPlainWord(_ s: String, _ lang: Lang) -> Bool {
        let t = s.map(String.init)
        guard !t.isEmpty, t.count <= 32 else { return false }
        return t.allSatisfy { isLetter($0, lang) && $0 != "'" }
    }

    // ------------------------------------------------------------ словари
    private var index: [Lang: WordIndex] = [.en: WordIndex(), .ru: WordIndex()]
    private var bigrams: [Lang: [String: Double]] = [.en: [:], .ru: [:]]
    public var exceptions = Set<String>()
    public private(set) var loaded = false

    let shortLimit = [2: 300, 3: 3000]
    let shortRatio = 30
    let shortMinRank = 1000
    let single: [Lang: Set<String>] = [.en: ["a", "i"], .ru: ["в", "и", "с", "я", "а", "о", "к", "у"]]
    let shortKeep: [Lang: Set<String>] = [.en: ["vs", "dj", "cv", "kb", "tot"], .ru: []]
    let strongTail: Set<String> = ["`", "[", "]", "{", "}", "~"]

    public init() {}

    public func rank(_ word: String, _ lang: Lang) -> Int? { index[lang]?.rank(word) }
    public func wordCount(_ lang: Lang) -> Int { index[lang]?.count ?? 0 }

    /// [SECURITY] словари читаются как текст и проверяются, ничего не исполняется
    public func load(from dir: URL) throws {
        for lang in Lang.allCases {
            let dictText = try String(contentsOf: dir.appendingPathComponent("dict_\(lang.rawValue).txt"), encoding: .utf8)
            let words = dictText.split(separator: "\n", omittingEmptySubsequences: true)
            let idx = WordIndex(words: words)
            let bgText = try String(contentsOf: dir.appendingPathComponent("bigrams_\(lang.rawValue).tsv"), encoding: .utf8)
            var b: [String: Double] = [:]
            for line in bgText.split(separator: "\n") {
                let parts = line.split(separator: "\t")
                guard parts.count == 2, parts[0].utf8.count <= 8, let v = Double(parts[1]), v <= 0, v > -50 else { continue }
                b[String(parts[0])] = v
            }
            index[lang] = idx
            bigrams[lang] = b
        }
        loaded = true
    }

    /// убрать знаки по краям; вернуть «ядро», его длину и признак мусора внутри
    private func core(_ s: String, _ lang: Lang) -> (String, Int, Bool) {
        let t = Detector.lower(s).map(String.init)
        guard !t.isEmpty else { return ("", 0, false) }
        var a = 0, b = t.count - 1
        while a <= b && !Detector.isLetter(t[a], lang) { a += 1 }
        while b >= a && !Detector.isLetter(t[b], lang) { b -= 1 }
        guard a <= b else { return ("", 0, false) }
        var junk = false
        for i in a...b where !Detector.isLetter(t[i], lang) { junk = true }
        if lang == .en && (t[a] == "'" || t[b] == "'") { junk = true }
        return (t[a...b].joined(), b - a + 1, junk)
    }

    private func score(_ w: String, _ lang: Lang) -> Double {
        let t = ("^" + w + "$").map(String.init)
        guard t.count > 1, let bg = bigrams[lang] else { return 0 }
        var sum = 0.0
        for i in 0..<(t.count - 1) { sum += bg[t[i] + t[i + 1]] ?? -12 }
        return sum / Double(t.count - 1)
    }

    /// Вернуть другой язык, если слово набрано не в той раскладке
    public func decide(_ entries: [KeyStroke], cur: Lang) -> Lang? {
        guard loaded, !entries.isEmpty, entries.count <= 64 else { return nil }   // [SECURITY] лимит длины
        let oth = cur.other
        var typed = "", otherFull = ""
        for e in entries {
            guard let x = Detector.char(e.code, e.shift, cur), let y = Detector.char(e.code, e.shift, oth) else { return nil }
            typed += x; otherFull += y
        }
        let typedLower = Detector.lower(typed)
        if exceptions.contains(typedLower) { return nil }

        let (wc, nc, jc) = core(typed, cur)
        let (wo, no, jo) = core(otherFull, oth)
        if no < 2 || jo { return nil }
        var r = rank(wo, oth)
        if r == nil && oth == .ru { r = rank(wo.replacingOccurrences(of: "ё", with: "е"), oth) }

        // Короткие слова: сравнение частот («ты» — 28-е русское, «ns» — 15 362-е английское)
        if no <= 3 {
            if let r = r, let limit = shortLimit[no], r <= limit,
               wo.count == otherFull.count,
               !(shortKeep[cur]?.contains(typedLower) ?? false) {
                let tl = typedLower.map(String.init)
                let strong = !Detector.isLetter(tl.first ?? "", cur) || strongTail.contains(tl.last ?? "")
                var rc: Int? = nil
                if !strong && (nc >= 2 || (single[cur]?.contains(wc) ?? false)) { rc = rank(wc, cur) }
                if rc == nil || rc! > max(shortMinRank, shortRatio * r) { return oth }
            }
            return nil
        }
        if nc >= 1 && !jc && rank(wc, cur) != nil { return nil }       // нормальное слово
        if r != nil { return oth }
        if jc { return oth }                                          // внутри знаки, а там буквы
        if no >= 5 {
            let sc = score(wc, cur), so = score(wo, oth)
            if so - sc > 1.6 && sc < -4.2 { return oth }
        }
        return nil
    }
}
