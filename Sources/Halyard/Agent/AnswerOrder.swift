/// Puts a finished turn's answer after the lookups it came from.
///
/// A provider that runs tools inside its own session (FoundationModels)
/// ends its step with one assistant message holding the calls and the
/// answer, saved before the results. Read back in that order, the model
/// sees question, answer, calls, results: a chat in which answers come
/// first. In a reopened chat Apple's model followed it and made up how
/// long the user had slept instead of calling the tool.
package enum AnswerOrder {
    /// `history` with each such message split in two: its calls, and,
    /// after their results, its text.
    ///
    /// Text before a call the agent ran itself ("Let me check.") stays
    /// where it is: another assistant message follows its results.
    ///
    /// - Parameter history: What came before the prompt being answered,
    ///   so a turn at the end of it is finished.
    package static func answersLast(in history: [Message]) -> [Message] {
        var ordered: [Message] = []
        var index = 0
        while index < history.count {
            let message = history[index]
            let ids = Set(message.toolCalls.map(\.id))
            let results = history[(index + 1)...].prefix { $0.role == .tool && ids.contains($0.toolCallId ?? "") }
            index += 1 + results.count
            guard message.role == .assistant, !results.isEmpty, !message.textContent.isEmpty,
                  index == history.count || history[index].role != .assistant else {
                ordered.append(message)
                ordered += results
                continue
            }
            ordered.append(Message(
                role: .assistant,
                content: [],
                toolCalls: message.toolCalls,
                createdAt: message.createdAt
            ))
            ordered += results
            ordered.append(Message(
                role: .assistant,
                content: message.content,
                metadata: message.metadata,
                createdAt: message.createdAt
            ))
        }
        return ordered
    }
}
