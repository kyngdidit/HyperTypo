import XCTest
@testable import HyperTypoCore

final class DetectorTests: XCTestCase {
    static let detector: Detector = {
        let d = Detector()
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        try! d.load(from: resources)
        return d
    }()
    var d: Detector { DetectorTests.detector }

    /// обратная таблица: символ раскладки -> физическая клавиша
    static let reverse: [Lang: [String: (Int, Bool)]] = {
        var r: [Lang: [String: (Int, Bool)]] = [.en: [:], .ru: [:]]
        for code in Detector.keys.keys.sorted() {
            let k = Detector.keys[code]!
            for (lang, col) in [(Lang.en, 0), (Lang.ru, 2)] {
                for s in 0...1 where r[lang]![k[col + s]] == nil { r[lang]![k[col + s]] = (code, s == 1) }
            }
        }
        return r
    }()

    /// Нажать клавиши слова `word` из раскладки `lang` (как будто пользователь целился в эти буквы)
    func strokes(_ word: String, _ lang: Lang) -> [KeyStroke] {
        word.map { c -> KeyStroke in
            let (code, shift) = DetectorTests.reverse[lang]![String(c)]!
            return KeyStroke(code: code, shift: shift, ch: String(c))
        }
    }

    /// слово `word` из языка `meant`, набранное в раскладке `typedIn`
    func decide(_ word: String, meant: Lang, typedIn: Lang) -> Lang? {
        d.decide(strokes(word, meant), cur: typedIn)
    }

    func testDictionariesLoaded() {
        XCTAssertGreaterThan(d.wordCount(.en), 40_000)
        XCTAssertGreaterThan(d.wordCount(.ru), 100_000)
        XCTAssertEqual(d.rank("ты", .ru), 28)
    }

    func testWrongLayoutIsCaught() {
        XCTAssertEqual(decide("привет", meant: .ru, typedIn: .en), .ru)     // ghbdtn
        XCTAssertEqual(decide("hello", meant: .en, typedIn: .ru), .en)      // руддщ
        XCTAssertEqual(decide("любовь", meant: .ru, typedIn: .en), .ru)     // k.,jdm — знаки внутри
        XCTAssertEqual(decide("kubernetes", meant: .en, typedIn: .ru), .en) // нет в словаре — по биграммам
        XCTAssertEqual(decide("Привет,", meant: .ru, typedIn: .en), .ru)
        XCTAssertEqual(decide("don't", meant: .en, typedIn: .ru), .en)
    }

    func testCorrectWordsAreKept() {
        XCTAssertNil(decide("hello", meant: .en, typedIn: .en))
        XCTAssertNil(decide("привет", meant: .ru, typedIn: .ru))
        XCTAssertNil(decide("ok", meant: .en, typedIn: .en))
        XCTAssertNil(decide("я", meant: .ru, typedIn: .en))                 // одна буква — не трогаем
    }

    func testShortWords() {
        XCTAssertEqual(decide("ты", meant: .ru, typedIn: .en), .ru)         // ns
        XCTAssertEqual(decide("не", meant: .ru, typedIn: .en), .ru)         // yt
        XCTAssertEqual(decide("да", meant: .ru, typedIn: .en), .ru)         // lf
        XCTAssertEqual(decide("бы", meant: .ru, typedIn: .en), .ru)         // ,s
        XCTAssertEqual(decide("всё", meant: .ru, typedIn: .en), .ru)        // dc`
        XCTAssertNil(decide("мы", meant: .ru, typedIn: .en))                // vs — защищённое сокращение
        XCTAssertNil(decide("рук", meant: .ru, typedIn: .ru))
    }

    func testExceptions() {
        let word = strokes("ifhe", .en)
        XCTAssertEqual(d.decide(word, cur: .en), .ru)                       // «шару»
        d.exceptions.insert("ifhe")
        XCTAssertNil(d.decide(word, cur: .en))
        d.exceptions.remove("ifhe")
    }

    func testLengthLimit() {
        let long = Array(repeating: strokes("a", .en)[0], count: 65)
        XCTAssertNil(d.decide(long, cur: .en))                               // [SECURITY] не длиннее 64
    }

    func testConvertText() {
        XCTAssertEqual(Detector.convertText("ghbdtn vbh").0, "привет мир")
        XCTAssertEqual(Detector.convertText("руддщ цщкдв").0, "hello world")
        XCTAssertEqual(Detector.convertText("ghbdtn").1, .ru)
    }

    func testPlainWordFilter() {
        XCTAssertTrue(Detector.isPlainWord("ifhe", .en))
        XCTAssertFalse(Detector.isPlainWord("pa55word", .en))                // [SECURITY] не сохраняем
        XCTAssertFalse(Detector.isPlainWord(String(repeating: "a", count: 33), .en))
    }

    /// Точность на частых словах: правильные слова не трогаем, слова в чужой раскладке ловим.
    func testAccuracyOnFrequentWords() throws {
        let resources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources")
        for (lang, other) in [(Lang.en, Lang.ru), (.ru, .en)] {
            let text = try String(contentsOf: resources.appendingPathComponent("dict_\(lang.rawValue).txt"), encoding: .utf8)
            let words = text.split(separator: "\n").prefix(5000).map(String.init)
                .filter { $0.allSatisfy { DetectorTests.reverse[lang]![String($0)] != nil } }
            var falseSwitch = 0, caught = 0
            for w in words {
                if decide(w, meant: lang, typedIn: lang) != nil { falseSwitch += 1 }
                if decide(w, meant: lang, typedIn: other) == lang { caught += 1 }
            }
            let fp = Double(falseSwitch) / Double(words.count), recall = Double(caught) / Double(words.count)
            print("[\(lang.rawValue)] ложные: \(falseSwitch)/\(words.count), поймано: \(Int(recall * 100))%")
            XCTAssertLessThan(fp, 0.005, "слишком много ложных исправлений в \(lang)")
            XCTAssertGreaterThan(recall, 0.85, "слишком мало пойманных слов в \(lang)")
        }
    }
}

final class WordIndexTests: XCTestCase {
    func testLookupAndRanks() {
        let idx = WordIndex(words: ["the", "of", "and", "the", "привет"])
        XCTAssertEqual(idx.rank("the"), 1)          // дубль: остаётся лучшее место
        XCTAssertEqual(idx.rank("and"), 3)
        XCTAssertEqual(idx.rank("привет"), 5)
        XCTAssertNil(idx.rank("missing"))
        XCTAssertEqual(idx.count, 4)
    }

    func testEmpty() {
        XCTAssertNil(WordIndex().rank("a"))
    }
}
