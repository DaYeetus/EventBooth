import Foundation

/// Leest en schrijft setlists als .stl, het formaat van unrealBook: een lijst met nummers op volgorde.
/// De precieze opmaak is niet gedocumenteerd, daarom leest dit ruim: platte tekst of een plist,
/// met of zonder pad, ".pdf" en extra velden achter de naam.
enum SetlistFile {
    static func lines(from data: Data) -> [String] {
        if data.starts(with: Array("bplist".utf8)) || data.starts(with: Array("<?xml".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) {
            var out: [String] = []
            flatten(plist, into: &out)
            return out
        }
        let bom16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
        let text = (bom16 ? String(data: data, encoding: .utf16) : nil)
            ?? String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}\0"))) }
            .filter { !$0.isEmpty }
    }

    private static func flatten(_ value: Any, into out: inout [String]) {
        switch value {
        case let s as String: out.append(s)
        case let a as [Any]: a.forEach { flatten($0, into: &out) }
        case let d as [String: Any]: d.keys.sorted().forEach { flatten(d[$0]!, into: &out) }
        default: break
        }
    }

    /// Mogelijke namen in één regel, meest waarschijnlijke eerst
    static func candidates(_ line: String) -> [String] {
        var out: [String] = []
        func add(_ s: String) {
            let k = Names.key(s)
            if !k.isEmpty && !out.contains(k) { out.append(k) }
        }
        let decoded = line.removingPercentEncoding ?? line
        for l in [line, decoded] {
            if let r = l.range(of: ".pdf", options: .caseInsensitive) {
                let path = String(l[..<r.lowerBound])
                let name = path.components(separatedBy: "/").last ?? path
                add(name)
                for sep in [",", "\t", "|", ";", "="] { if let p = name.components(separatedBy: sep).last { add(p) } }
            }
            add(l)
            for sep in ["\t", "|", ";", ","] { l.components(separatedBy: sep).forEach(add) }
        }
        return out
    }

    /// Zoekt bij elke regel het nummer. Geeft ook terug welke PDF-regels niet gevonden zijn.
    static func match(_ lines: [String], lookup: [String: UUID]) -> (ids: [UUID], missing: [String]) {
        var ids: [UUID] = [], missing: [String] = []
        for line in lines {
            if let id = candidates(line).lazy.compactMap({ lookup[$0] }).first { ids.append(id) }
            else { missing.append(line) }
        }
        // Regels zonder .pdf kunnen kopregels of instellingen zijn; alleen melden als er echt een bestand ontbreekt
        if lines.contains(where: { $0.range(of: ".pdf", options: .caseInsensitive) != nil }) {
            missing = missing.filter { $0.range(of: ".pdf", options: .caseInsensitive) != nil }
        }
        return (ids, missing)
    }

    static func data(titles: [String]) -> Data {
        Data((titles.map { Names.fileName($0) + ".pdf" }.joined(separator: "\n") + "\n").utf8)
    }
}
