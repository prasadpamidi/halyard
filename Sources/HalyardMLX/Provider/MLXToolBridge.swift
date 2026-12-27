#if HALYARD_MLX
    import Foundation
    import Halyard
    import MLXLMCommon

    // MARK: - MLXToolBridge

    /// Convert Halyard's `AnyTool` (with `JSONSchema` parameters) into the
    /// OpenAI-style `ToolSpec` dictionary `MLXLMCommon` expects, and the
    /// other direction (MLX `ToolCall` back into Halyard `ToolCall` +
    /// arguments) when the model emits a structured call.
    enum MLXToolBridge {
        // MARK: Internal

        // MARK: - Halyard → MLX

        /// Build the `[ToolSpec]` array passed via
        /// `UserInput(... tools: ...)`. `nil` when the input list is
        /// empty so we skip threading tools when there's nothing to send.
        static func toolSpecs(from tools: [AnyTool]) -> [ToolSpec]? {
            guard !tools.isEmpty else {
                return nil
            }
            return tools.map { self.toolSpec(from: $0.definition) }
        }

        /// `ToolDefinition`-flavoured overload. The agent layer reaches
        /// `LLMProvider` through the protocol method `stream(messages:
        /// tools: options:)` whose `tools` parameter is `[ToolDefinition]`,
        /// not `[AnyTool]`. That's all MLX needs — only the schema is
        /// forwarded into the chat template; the agent layer keeps the
        /// invocation closures and runs the tool once we yield a
        /// `toolCallStart` / `toolCallEnd` pair.
        static func toolSpecs(fromDefinitions definitions: [ToolDefinition]) -> [ToolSpec]? {
            guard !definitions.isEmpty else {
                return nil
            }
            return definitions.map(self.toolSpec(from:))
        }

        // MARK: - MLX → Halyard

        /// Convert an mlx-swift-lm `ToolCall` (with structured
        /// arguments) into Halyard's `ToolCall`. The id is synthesized —
        /// mlx-swift-lm doesn't surface one — using a UUID; the agent
        /// loop only needs id stability within a single stream.
        static func halyardToolCall(from call: MLXLMCommon.ToolCall) -> Halyard.ToolCall {
            let arguments = JSONValue.object(call.function.arguments.mapValues(Self.halyardJSONValue(from:)))
            return Halyard.ToolCall(
                id: UUID().uuidString,
                name: call.function.name,
                arguments: arguments
            )
        }

        /// The call a model made to a tool it wasn't offered. `nil` for
        /// output that isn't a readable call. The arguments are left out:
        /// there is no tool to read them.
        static func halyardToolCall(from rejection: RejectedToolCall) -> Halyard.ToolCall? {
            guard rejection.reason == .undeclaredTool, let name = rejection.toolName else {
                return nil
            }
            return Halyard.ToolCall(id: UUID().uuidString, name: name, arguments: .object([:]))
        }

        // MARK: Private

        /// One `ToolSpec` for one Halyard tool. Shape matches the OpenAI
        /// function-calling JSON schema; mlx-swift-lm's chat-template
        /// renderer maps it onto the model-specific format.
        private static func toolSpec(from definition: ToolDefinition) -> ToolSpec {
            let parameters = Self.parametersDictionary(from: definition.inputSchema)
            let function: [String: any Sendable] = [
                "name": definition.name,
                "description": definition.description,
                "parameters": parameters,
            ]
            return [
                "type": "function",
                "function": function,
            ]
        }

        /// Render Halyard's `JSONSchema` for the tool's `Input` into the
        /// `[String: Any]` dictionary an OpenAI-style tool schema
        /// expects.
        private static func parametersDictionary(from schema: JSONSchema) -> [String: any Sendable] {
            guard case let .object(properties, required, description, _) = schema else {
                return self.schemaDictionary(from: schema)
            }
            return self.objectDictionary(properties: properties, required: required, description: description)
        }

        /// Everything the schema says reaches the model. Without the
        /// descriptions, and with a free-form object shown as one that has
        /// no fields, LFM3 1.7B stopped calling a tool it needed.
        private static func schemaDictionary(from schema: JSONSchema) -> [String: any Sendable] {
            switch schema {
            case let .string(description, enumValues):
                var dict = Self.typed("string", description)
                if let enumValues {
                    dict["enum"] = enumValues
                }
                return dict
            case let .number(description):
                return Self.typed("number", description)
            case let .integer(description):
                return Self.typed("integer", description)
            case let .boolean(description):
                return Self.typed("boolean", description)
            case let .array(items, description):
                var dict = Self.typed("array", description)
                dict["items"] = Self.schemaDictionary(from: items)
                return dict
            case let .object(properties, _, description, true) where properties.isEmpty:
                var dict = Self.typed("object", description)
                dict["additionalProperties"] = true
                return dict
            case let .object(properties, required, description, _):
                return Self.objectDictionary(properties: properties, required: required, description: description)
            case .null:
                return self.typed("null", nil)
            case let .oneOf(schemas), let .anyOf(schemas):
                // "or null" only says the field can be left out.
                let choices = schemas.filter { $0 != .null }.map(Self.schemaDictionary(from:))
                guard choices.count != 1 else {
                    return choices[0]
                }
                return Self.union(choices)
            case let .allOf(schemas):
                return Self.union(schemas.map(Self.schemaDictionary(from:)))
            }
        }

        private static func typed(_ type: String, _ description: String?) -> [String: any Sendable] {
            var dict: [String: any Sendable] = ["type": type]
            if let description {
                dict["description"] = description
            }
            return dict
        }

        private static func objectDictionary(
            properties: [String: JSONSchema],
            required: [String],
            description: String?
        ) -> [String: any Sendable] {
            var dict = Self.typed("object", description)
            dict["properties"] = properties.mapValues { Self.schemaDictionary(from: $0) as any Sendable }
            dict["required"] = required
            return dict
        }

        /// Chat templates read `type` without checking that it is there.
        private static func union(_ choices: [[String: any Sendable]]) -> [String: any Sendable] {
            let type: any Sendable = choices.first?["type"] ?? "object"
            return ["type": type, "anyOf": choices]
        }

        private static func halyardJSONValue(from value: MLXLMCommon.JSONValue) -> Halyard.JSONValue {
            switch value {
            case .null: .null
            case let .bool(bool): .bool(bool)
            case let .int(int): .integer(Int64(int))
            case let .double(double): .number(double)
            case let .string(string): .string(string)
            case let .array(values): .array(values.map(Self.halyardJSONValue(from:)))
            case let .object(values): .object(values.mapValues(Self.halyardJSONValue(from:)))
            }
        }
    }
#endif
