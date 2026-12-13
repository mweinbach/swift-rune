import Foundation
import Testing
@testable import Rune
#if canImport(Dispatch)
import Dispatch
#endif

@Suite("Natural names in the selected language")
struct NameCollationTests {
    private func order(_ a: String, _ b: String, tag: String?) -> ComparisonResult {
        let cmp = RuneCollation.compareNamesNatural(a, b, languageTag: tag)
        guard cmp == .orderedSame, !a.utf8.elementsEqual(b.utf8) else { return cmp }
        return a.utf8.lexicographicallyPrecedes(b.utf8) ? .orderedAscending : .orderedDescending
    }

    @Test func nativeAndFallbackTailorings() {
        func check(_ tag: String?, _ names: [String], _ expected: [String]) {
            let sorted = names.sorted { order($0, $1, tag: tag) == .orderedAscending }
            #expect(sorted == expected)
        }
        check("tr", ["Zemin", "Çizim", "Dere", "Şev", "Sokak", "ılık", "Irmak"],
              ["Çizim", "Dere", "ılık", "Irmak", "Sokak", "Şev", "Zemin"])
        check("az", ["z", "İz", "ılık", "ğ", "g", "h", "ç", "c", "d"],
              ["c", "ç", "d", "g", "ğ", "h", "ılık", "İz", "z"])
        check("de", ["Zebra", "Öl", "Ober", "Arbeit", "Äpfel", "apfel"],
              ["apfel", "Äpfel", "Arbeit", "Ober", "Öl", "Zebra"])
        check("de", ["strassen", "straße", "strasse"],
              ["strasse", "straße", "strassen"])
        check("sv", ["Örn", "Äpple", "År", "Zebra", "Ost", "apple"],
              ["apple", "Ost", "Zebra", "År", "Äpple", "Örn"])
        check("nb", ["år", "ørn", "ære", "zebra", "ape"],
              ["ape", "zebra", "ære", "ørn", "år"])
        check("es", ["zapato", "ñandú", "nube", "oso", "niño"],
              ["niño", "nube", "ñandú", "oso", "zapato"])
        check("fr", ["zèbre", "école", "ecole", "été", "arbre", "ça", "chat", "côte", "coté"],
              ["arbre", "ça", "chat", "coté", "côte", "ecole", "école", "été", "zèbre"])
        check("fr", ["ë", "ê", "è", "é", "e"],
              ["e", "é", "è", "ê", "ë"])
        check("pl", ["ż", "ź", "z", "ł", "l", "m", "ć", "c", "d", "ą", "a", "b"],
              ["a", "ą", "b", "c", "ć", "d", "l", "ł", "m", "z", "ź", "ż"])
        check("cs", ["d", "č", "c", "s", "ř", "r"],
              ["c", "č", "d", "r", "ř", "s"])
        check("hr", ["d", "ć", "č", "c", "e", "đ"],
              ["c", "č", "ć", "d", "đ", "e"])
        check("et", ["t", "ž", "z", "š", "s", "x", "ü", "ö", "ä", "õ", "w"],
              ["s", "š", "z", "ž", "t", "w", "õ", "ä", "ö", "ü", "x"])
        check("hu", ["p", "ő", "ö", "ó", "o"],
              ["o", "ó", "ö", "ő", "p"])
        check("is", ["ö", "æ", "þ", "z", "e", "ð", "d"],
              ["d", "ð", "e", "z", "þ", "æ", "ö"])
        check("en", ["readme.txt", "README.md", "file10.rs", "file2.rs", "file1.rs", "File1.rs"],
              ["File1.rs", "file1.rs", "file2.rs", "file10.rs", "README.md", "readme.txt"])
        check(nil, ["file10", "file2", "file002", "file1", "file01"],
              ["file01", "file1", "file002", "file2", "file10"])
        for (tag, names, expected) in [
            ("de", ["Zebra", "Öl", "Ober", "Arbeit", "Äpfel", "apfel"],
             ["apfel", "Äpfel", "Arbeit", "Ober", "Öl", "Zebra"]),
            ("sv", ["Örn", "Äpple", "År", "Zebra", "Ost", "apple"],
             ["apple", "Ost", "Zebra", "År", "Äpple", "Örn"]),
            ("tr", ["Zemin", "Çizim", "Dere", "Şev", "Sokak", "ılık", "Irmak"],
             ["Çizim", "Dere", "ılık", "Irmak", "Sokak", "Şev", "Zemin"]),
        ] {
            let captured = RuneCollation.nameOrder(languageTag: tag)
            #expect(names.sorted { captured($0, $1) == .orderedAscending } == expected)
        }
    }

    @Test func numbersNulAndCanonicalEquivalents() {
        let fallback = RuneCollation.compareNamesNatural(_:_:languageTag:)
        for (left, right, tag) in [
            ("café", "cafe\u{0301}", "fr"), ("Äpfel", "A\u{0308}pfel", "de"),
            ("Äpple", "A\u{0308}pple", "sv"), ("Çizim", "C\u{0327}izim", "tr"),
            ("İz", "I\u{0307}z", "tr"), ("İz", "iz", "tr"), ("ñandú", "n\u{0303}andu\u{0301}", "es"),
            ("ē", "e\u{0304}", "en"), ("ａ", "a", "en"), ("ＡＢＣ", "abc", "en"),
        ] {
            #expect(fallback(left, right, tag) == .orderedSame)
            #expect(RuneCollation.compareNames(left, right, languageTag: tag) != .orderedSame)
        }
        let huge = "v" + String(repeating: "9", count: 300)
        let larger = "v1" + String(repeating: "0", count: 300)
        #expect(fallback(huge, larger, nil) == .orderedAscending)
        #expect(fallback("", "", nil) == .orderedSame)
        #expect(fallback("", "\0", nil) == .orderedAscending)
        #expect(fallback("\0", "a", nil) == .orderedAscending)
        #expect(fallback("a\0b", "a\0c", nil) == .orderedAscending)
        #expect(compareNames("file2", "file10") == .orderedAscending)
        #expect(compareNames("a\0b", "a\0c") == .orderedAscending)
        for letter in ["ä", "é", "ç", "ğ", "ı", "İ", "ö", "ş", "ü", "ñ", "ł", "ø", "ș", "ț", "đ", "ă", "ệ"] {
            #expect(fallback(letter, "z", nil) == .orderedAscending)
        }
    }

    @Test func orderIsTotalAcrossLanguageChanges() {
        let corpus = [
            "",
            "\0",
            "a\0",
            "a\0b",
            "a\0c",
            " ",
            "-",
            ".",
            "_",
            "0",
            "00",
            "1",
            "01",
            "2",
            "10",
            "a",
            "A",
            "ａ",
            "ä",
            "a\u{0308}",
            "å",
            "æ",
            "ae",
            "ç",
            "c\u{0327}",
            "e",
            "é",
            "e\u{0301}",
            "è",
            "i",
            "I",
            "ı",
            "İ",
            "I\u{0307}",
            "n",
            "ñ",
            "ö",
            "ø",
            "s",
            "ss",
            "ß",
            "ş",
            "z",
            "Z",
            "file1",
            "File2",
            "file10",
            "\u{0301}",
            "α",
            "я",
            "中",
        ]
        let tags: [String?] = [nil, "en", "tr", "sv", "nb", "de", "es", "fr", "pl", "et", "lt", "lv", "hr", "cs", "is", "hu"]
        for tag in tags {
            let sorted = corpus.sorted { order($0, $1, tag: tag) == .orderedAscending }
            // Every pair in the sorted sequence must agree in both directions.
            // This implies transitivity, including all bytewise tiebreaks.
            for (i, a) in sorted.enumerated() {
                #expect(order(a, a, tag: tag) == .orderedSame)
                for b in sorted.dropFirst(i + 1) {
                    guard order(a, b, tag: tag) == .orderedAscending,
                          order(b, a, tag: tag) == .orderedDescending else {
                        Issue.record("Inconsistent ordering for \(a.debugDescription), \(b.debugDescription), \(tag ?? "root")")
                        return
                    }
                }
            }
        }
    }

    #if os(Linux) && canImport(Glibc)
    @Test func unixTagsNeverInjectPathsOrTruncateAtNul() {
        #expect(UnixNameOrder.icuIdentifier("en-US") == "en_US")
        #expect(UnixNameOrder.icuIdentifier("tr") == "tr")
        for tag in ["", "en\0US", "en/US"] { #expect(UnixNameOrder.icuIdentifier(tag) == nil) }
        #expect(UnixNameOrder.posixLanguage("tr_TR.UTF-8") == "tr-TR")
        #expect(UnixNameOrder.posixLanguage("de_DE.utf8@euro") == "de-DE")
        for tag in ["", "C", "C.UTF-8", "POSIX"] { #expect(UnixNameOrder.posixLanguage(tag) == nil) }
        #expect(UnixNameOrder.candidates(for: "tr").starts(with: ["tr_TR.UTF-8", "tr_TR.utf8"]))
        #expect(UnixNameOrder.candidates(for: "de-AT").first == "de_AT.UTF-8")
        #expect(UnixNameOrder.candidates(for: "de-AT").contains("de_DE.UTF-8"))
        #expect(UnixNameOrder.candidates(for: "123").isEmpty)
        var folded: [CChar] = []
        UnixNameOrder.lowercase("IİI\u{0307}A".unicodeScalars[...], into: &folded, turkish: true)
        #expect(String(decoding: folded.dropLast().map { UInt8(bitPattern: $0) }, as: UTF8.self) == "ıiia")
    }
    #endif

    #if canImport(Dispatch)
    @Test func threadLocalCachesTrackTheRequestedTag() {
        DispatchQueue.concurrentPerform(iterations: 32) { i in
            for j in 0..<8 {
                let swedish = (i + j).isMultiple(of: 2)
                let order = RuneCollation.compareNames("ä", "z", languageTag: swedish ? "sv" : "de")
                #expect(order == (swedish ? .orderedDescending : .orderedAscending))
            }
        }
    }
    #endif
}
