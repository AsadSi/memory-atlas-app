import Foundation

/// Which collection a personal note belongs in: atlas.py `sort_title`, rule for rule.
/// Both are tested against tests/sorter_cases.json, so the phone and the Mac sort alike.
enum Sorter {
    static let filler: Set<String> = ["i", "to", "need", "want", "must", "should", "remember", "maybe", "also", "and", "the", "a", "an", "please", "todo"]
    static let starters = ["watch": "Watch list", "read": "Reading list", "buy": "Shopping", "listen": "Listen list", "call": "To contact",
                           "email": "To contact", "visit": "Places", "cook": "Recipes", "recipe": "Recipes", "learn": "To learn", "idea": "Ideas"]

    /// Words too common to say what a note is about, so two notes sharing one are not a group.
    static let common: Set<String> = ["this", "that", "with", "have", "from", "about", "when", "what", "will", "just", "like", "some", "them", "they", "then",
                                      "there", "your", "into", "over", "more", "really", "today", "tomorrow", "week", "next", "after", "before", "thing", "things", "stuff"]

    /// The words that say what a note is about, in order, once each.
    static func keywords(_ title: String) -> [String] {
        var out: [String] = []
        for w in words(title) where w.count >= 4 && !filler.contains(w) && !common.contains(w) && !out.contains(w) { out.append(w) }
        return out
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// The first word that says what the note is about: "I want to watch Naruto" → "watch".
    static func lead(_ title: String) -> String? { words(title).first { !filler.contains($0) } }

    /// `sorted` is (title, collection) of the notes already in a collection. nil: Unsorted.
    static func collection(for title: String, among sorted: [(title: String, collection: String)]) -> String? {
        let names = Dictionary(sorted.map { ($0.collection.lowercased(), $0.collection) }, uniquingKeysWith: { _, b in b })
        if let colon = title.firstIndex(of: ":"), let name = names[title[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] { return name }
        // A title that is a collection's name, spaces aside: "watchlist" joins Watch list.
        if let name = names.values.first(where: { words($0).joined() == words(title).joined() }) { return name }
        let lead = lead(title)
        if let lead {
            // Learned: where your notes starting with the same word went. Moving a note teaches this right away.
            var counts: [String: Int] = [:]
            for n in sorted where Sorter.lead(n.title) == lead { counts[n.collection, default: 0] += 1 }
            if let best = counts.sorted(by: { $0.value != $1.value ? $0.value > $1.value : $0.key.lowercased() < $1.key.lowercased() }).first { return best.key }
            if let start = starters[lead] { return start }
        }
        // Shared words: "Naruto episode 5" joins the collection that already has "Watch Naruto".
        let mine = Set(keywords(title))
        var shared: [String: Set<String>] = [:]
        for n in sorted { shared[n.collection, default: []].formUnion(mine.intersection(words(n.title))) }
        let ranked = shared.filter { !$0.value.isEmpty }.map { ($0.value.count, $0.key) }
            .sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1.lowercased() < $1.1.lowercased() }
        if let top = ranked.first, ranked.count == 1 || top.0 > ranked[1].0 { return top.1 }
        return nil
    }

    /// When nothing fits, a new collection for this note and the Unsorted notes it shares words with:
    /// "haya is cool" and "I love haya" → Haya. Returns the name and the ids of those notes.
    static func group(_ title: String, unsorted: [(id: String, title: String)]) -> (name: String, ids: [String])? {
        let mine = keywords(title), theirs = unsorted.map { keywords($0.title) }
        guard mine.contains(where: { w in theirs.contains { $0.contains(w) } }) else { return nil }
        // The words most shared with one other note name the collection; the notes holding all of them join it.
        var best: [String] = []
        for t in theirs { let shared = mine.filter(t.contains); if shared.count > best.count { best = shared } }
        let ids = zip(unsorted, theirs).filter { Set(best).isSubset(of: $0.1) }.map(\.0.id)
        return (best.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " "), ids)
    }
}
