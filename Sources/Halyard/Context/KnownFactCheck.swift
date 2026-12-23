import Foundation

// MARK: - KnownFactCheck

/// Whether what was recalled about the user already answers a question
/// about them.
///
/// "Where do I live?" and "Did I hit my goal?" both ask for the user's
/// own data, and `FollowUpCheck` can't tell from the words which of them
/// needs the server used a turn ago. The recalled facts can. On a phone,
/// a mistyped "Where do I live" with the user's city recalled still got
/// the server's tools, because it said "I": the model asked the server
/// for a location lookup that doesn't exist and opened with its error.
///
/// Every word that carries the question must be in one fact, so "Did I
/// hit my water goal?" still reaches the server with "the user wants to
/// drink more water" recalled. A fact with a number in it (a weight, a
/// target) doesn't count: a server may hold a newer one.
enum KnownFactCheck {
    // MARK: Internal

    /// - Parameter words: The message, from `FollowUpCheck.words(in:)`.
    static func answers(_ words: [String], from facts: [String]) -> Bool {
        // What the user did is a record, not something known about them.
        guard !facts.isEmpty, let first = words.first, FollowUpCheck.openers.contains(first),
              !words.contains(where: ["did", "had"].contains) else {
            return false
        }
        let asked = words.filter { !FollowUpCheck.functionWords.contains($0) && !Self.fillers.contains($0) }
        guard !asked.isEmpty else {
            return words == ["who", "am", "i"] && facts.contains { Self.slot(of: $0)?.attribute == "name" }
        }
        return facts.contains { fact in
            let terms = Self.terms(of: fact, asked: asked)
            return asked.allSatisfy { word in terms.contains { Self.matches(word, $0) } }
        }
    }

    // MARK: Private

    /// "Do you know where I live", "Can you remember my name".
    private static let fillers: Set<String> = ["know", "remember", "remind", "please", "currently"]

    /// How a question names what `FactSupersession.standard` files a
    /// fact under: "What city am I in?" for "The user lives in Dublin".
    private static let questionWords: [String: Set<String>] = [
        "home": ["live", "home", "city", "town", "country", "based", "located"],
        "employer": ["work", "job", "employer", "company"],
        "job": ["work", "job", "occupation", "profession"],
        "name": ["name", "called"],
        "partner": ["partner", "wife", "husband", "spouse", "married"],
        "birthday": ["birthday", "born"],
        "timezone": ["time", "zone", "timezone"],
    ]

    /// The slot a fact fills for the user, if it is about them.
    private static func slot(of fact: String) -> FactSupersession.Slot? {
        FactSupersession.standard.slot(of: fact).flatMap { $0.subject == "user" ? $0 : nil }
    }

    /// The words a question may use to ask for `fact`.
    private static func terms(of fact: String, asked: [String]) -> Set<String> {
        if let slot = self.slot(of: fact) {
            return self.questionWords[slot.attribute] ?? []
        }
        // "The user's sister lives in Denver" answers "Where does my
        // sister live?", not "Where do I live?".
        if let other = FactSupersession.standard.slot(of: fact) {
            let subject = FollowUpCheck.words(in: other.subject)
            guard asked.contains(where: subject.contains) else {
                return []
            }
        }
        guard !fact.contains(where: \.isNumber) else {
            return []
        }
        return Set(FollowUpCheck.words(in: fact)).subtracting(FollowUpCheck.functionWords)
    }

    /// Equal, or the same word with another ending: "lives" and the
    /// typo "liven" for "live", but not "workout" for "work".
    private static func matches(_ word: String, _ term: String) -> Bool {
        if word == term {
            return true
        }
        let shared = zip(word, term).prefix { $0 == $1 }.count
        return shared >= 4 && max(word.count, term.count) - shared <= 2
    }
}
