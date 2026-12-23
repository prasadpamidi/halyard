import Foundation

// MARK: - FollowUpCheck

/// Whether a message that matches none of the task's tools could still
/// be about the task, so the tools it used should stay offered.
///
/// "And tomorrow?" after a weather question names no tool and needs
/// one (T1). "How are you doing" after a Niora question names no tool
/// and needs none (T6): a phone offered it Niora's five tools and
/// nothing else, the model called three of them, and it answered as
/// Niora's assistant. Calling them also renewed them for three more
/// turns, so the chat never got away from the server.
///
/// The two mistakes don't cost the same. Dropping a follow-up's tool
/// makes the model guess or refuse; keeping an unneeded one is what
/// happened before. So a message counts as a follow-up unless it reads
/// as complete on its own, and one with no English function word (a
/// name, a number, another language) always counts.
enum FollowUpCheck {
    // MARK: Internal

    /// Words that open a complete question or request.
    static let openers: Set<String> = [
        "what", "what's", "who", "who's", "when", "where", "where's", "why", "which", "how", "how's", "tell", "give",
        "write", "draft", "explain", "describe", "define", "translate", "suggest", "recommend",
        "is", "are", "can", "could", "do", "does", "will", "would", "should",
    ]

    static let functionWords: Set<String> = openers.union(leadIns).union(references).union([
        "a", "an", "the", "of", "in", "on", "at", "to", "for", "from", "with", "about", "by",
        "i", "i'm", "me", "my", "we", "our", "you", "your", "was", "were", "am", "be", "did", "has", "have", "had",
    ])

    /// - Parameters:
    ///   - text: The user's latest message.
    ///   - task: What the user and the assistant said in the turns that
    ///     called the tools. Tool results are left out: a large one shares a
    ///     word with nearly anything.
    ///   - knownFacts: What was recalled about the user for this message.
    static func couldFollowUp(_ text: String, task: [Message], knownFacts: [String] = []) -> Bool {
        let words = Self.words(in: text)
        guard !words.isEmpty else {
            return true
        }
        if words.allSatisfy(Self.courtesies.contains) || Self.isSmallTalk(words) {
            return false
        }
        // "Osaka?", "Why?", "in celsius": too short to stand alone.
        if words.count <= 2 || (words.count == 3 && !Self.openers.contains(words[0])) {
            return true
        }
        guard words.contains(where: Self.functionWords.contains) else {
            return true
        }
        if Self.leadIns.contains(words[0]) || (["what", "how"].contains(words[0]) && words[1] == "about") {
            return true
        }
        if words.contains(where: Self.references.contains) {
            return true
        }
        if Self.asksAboutUser(words), !KnownFactCheck.answers(words, from: knownFacts) {
            return true
        }
        if Self.answersQuestion(words, task: task) {
            return true
        }
        let subject = Set(LexicalToolSelector.tokenize(text, removing: LexicalToolSelector.defaultStopWords))
        return task.contains { message in
            !subject.isDisjoint(with: LexicalToolSelector.tokenize(message.textContent))
        }
    }

    /// The decision, when the words leave no doubt. Narrower than
    /// `couldFollowUp`, which guesses.
    static func settled(_ text: String, task: [Message], knownFacts: [String]) -> TopicDecision? {
        let words = Self.words(in: text)
        guard !words.isEmpty else {
            return nil
        }
        let wasAsked = Self.endsAsking(task)
        if wasAsked, words.allSatisfy(Self.answers.contains) {
            return .continuesTask
        }
        // "Great" can also accept what the assistant offered.
        if Self.isSmallTalk(words) || (words.allSatisfy(Self.courtesies.contains) && !wasAsked) {
            return .newTopic
        }
        let asksForFact = !Self.leadIns.contains(words[0]) && !words.contains(where: Self.references.contains)
            && Self.asksAboutUser(words) && KnownFactCheck.answers(words, from: knownFacts)
        return asksForFact ? .newTopic : nil
    }

    /// Lowercased, with curly apostrophes straightened and other
    /// punctuation dropped.
    static func words(in text: String) -> [String] {
        let straight = text.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let spaced = String(straight.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
        return spaced.split(separator: " ").map(String.init)
    }

    // MARK: Private

    /// A whole reply to "Shall I?".
    private static let answers: Set<String> = [
        "yes", "yeah", "yep", "sure", "ok", "okay", "please", "no", "nope", "not", "now",
    ]

    private static let courtesies: Set<String> = [
        "hi", "hello", "hey", "there", "thanks", "thank", "you", "so", "very", "much", "a", "lot", "cheers",
        "good", "morning", "afternoon", "evening", "night", "bye", "goodbye", "great", "cool", "nice", "awesome", "lol",
    ]

    /// Small talk with the assistant, matched whole so "what can you do
    /// about it" isn't.
    private static let smallTalk: Set<String> = [
        "how are you", "how are you doing", "how are you feeling", "how're you", "how're you doing", "how you doing",
        "how is it going", "how's it going", "how are things", "how's your day", "how is your day",
        "how's your day going",
        "what's up", "what is up", "who are you", "what are you", "what is your name", "what's your name",
        "what can you do", "tell me about yourself", "are you there", "are you real", "are you human", "are you an ai",
        "how have you been", "how do you do", "nice to meet you",
    ]

    private static let smallTalkPadding: Set<String> = [
        "today",
        "tonight",
        "now",
        "then",
        "this",
        "morning",
        "evening",
        "buddy",
        "avyra"
    ]

    /// Openings that continue what came before.
    private static let leadIns: Set<String> = [
        "and", "but", "or", "also", "then", "so", "ok", "okay", "yes", "yeah", "yep", "sure", "no", "nope", "now",
        "actually",
    ]

    /// Words that point at something said earlier, or move a question
    /// already asked to another time.
    private static let references: Set<String> = [
        "it", "it's", "its", "that", "that's", "this", "these", "those", "them", "they", "their", "there", "one",
        "ones",
        "same", "again", "more", "another", "other", "others", "else", "instead", "only", "both", "either", "rest",
        "next", "previous", "earlier", "above", "result", "results", "data", "summary", "list", "first", "second",
        "third",
        "last", "latest", "too",
        "today", "tomorrow", "yesterday", "tonight", "weekend", "week", "month",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    private static func isSmallTalk(_ words: [String]) -> Bool {
        var rest = words[...]
        while let first = rest.first, ["hi", "hello", "hey", "so", "ok", "okay"].contains(first) {
            rest = rest.dropFirst()
        }
        while !Self.smallTalk.contains(rest.joined(separator: " ")) {
            guard let last = rest.last, Self.smallTalkPadding.contains(last) else {
                return false
            }
            rest = rest.dropLast()
        }
        return true
    }

    /// "Did I hit my goal", "How much water have I had": the user's own
    /// data usually sits behind the tools in use. "How do I say thank
    /// you in Spanish" is how people ask for anything.
    private static func asksAboutUser(_ words: [String]) -> Bool {
        for (index, word) in words.enumerated() {
            if ["my", "mine", "we", "our", "ours", "i'm", "i've"].contains(word) {
                return true
            }
            if word == "i" {
                let lead = words[..<index].suffix(2).joined(separator: " ")
                if !["how do", "how can", "how would", "how could", "how should"].contains(lead) {
                    return true
                }
            }
        }
        return false
    }

    /// The assistant asked something and this isn't a question or
    /// request of its own.
    private static func answersQuestion(_ words: [String], task: [Message]) -> Bool {
        guard !self.openers.contains(words[0]) else {
            return false
        }
        return self.endsAsking(task)
    }

    private static func endsAsking(_ task: [Message]) -> Bool {
        let reply = task.last { $0.role == .assistant }?.textContent ?? ""
        return reply.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
    }
}
