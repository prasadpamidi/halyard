#if canImport(FoundationModels)
    import Foundation
    import FoundationModels
    import Halyard

    // MARK: - registerFoundationModelsTool(schemaOf:)

    /// A `FoundationModelsToolKit` for any `AnyTool`, MCP tools included,
    /// whose arguments FoundationModels fills field by field from the
    /// tool's input schema.
    ///
    /// Pass `kit.anyTool` to `AgentConfig.tools` and `kit.factory` to
    /// `FoundationModelsProvider(typedTools:)`. Prefer it to a bridge
    /// that takes the arguments as one JSON string: on device the model
    /// left such a string `{}` in most wordings tried, city or not, and
    /// filled typed fields every time (G1g).
    @available(iOS 26.0, macOS 26.0, *)
    public func registerFoundationModelsTool(schemaOf tool: AnyTool) -> FoundationModelsToolKit {
        FoundationModelsToolKit(
            anyTool: tool,
            factory: { yield in SchemaBridgeTool(tool, yieldEvent: yield) }
        )
    }

    // MARK: - SchemaBridgeTool

    /// A `FoundationModels.Tool` for an `AnyTool`, with its arguments
    /// typed at run time: the tool's `JSONSchema` becomes a
    /// `DynamicGenerationSchema`, so the model generates each argument
    /// as a field rather than writing JSON into a string.
    ///
    /// Each call is reported through `yieldEvent` as
    /// `toolCallExecuted`, like the other typed bridges. An object whose
    /// schema names no fields is generated as a list of names and values,
    /// and the tool still gets the object. A tool that
    /// throws is reported as failed and the error thrown on. A schema that
    /// FoundationModels refuses falls back to one `argumentsJSON`
    /// string, which the call decodes against the input schema.
    @available(iOS 26.0, macOS 26.0, *)
    public struct SchemaBridgeTool: FoundationModels.Tool {
        // MARK: Lifecycle

        public init(
            _ tool: AnyTool,
            yieldEvent: @escaping @Sendable (ProviderEvent) -> Void = { _ in }
        ) {
            self.tool = tool
            self.yieldEvent = yieldEvent
            self.name = tool.definition.name
            self.description = tool.definition.description
            self.parameters = Self.generationSchema(for: tool.definition)
        }

        // MARK: Public

        public typealias Arguments = GeneratedContent
        public typealias Output = String

        /// The field the fallback schema asks for.
        public static let fallbackField = "argumentsJSON"

        public let name: String
        public let description: String
        public let parameters: GenerationSchema

        /// `definition`'s input schema as a FoundationModels schema, or
        /// the one-string fallback when it can't be built.
        public static func generationSchema(for definition: ToolDefinition) -> GenerationSchema {
            let root = Self.argumentsSchema(
                for: Self.objectRoot(definition.inputSchema),
                name: Self.typeName(definition.name)
            )
            if let schema = try? GenerationSchema(root: root, dependencies: []) {
                return schema
            }
            let fallback = DynamicGenerationSchema(
                name: Self.typeName(definition.name),
                properties: [
                    DynamicGenerationSchema.Property(
                        name: Self.fallbackField,
                        description: "The arguments as a JSON object string, matching the tool's description.",
                        schema: DynamicGenerationSchema(type: String.self)
                    ),
                ]
            )
            // A one-string object always builds.
            // swiftlint:disable:next force_try
            return try! GenerationSchema(root: fallback, dependencies: [])
        }

        public func call(arguments: GeneratedContent) async throws -> String {
            let started = ContinuousClock.now
            let values = Self.arguments(from: arguments, schema: self.tool.definition.inputSchema)
            let call = ToolCall(id: UUID().uuidString, name: self.name, arguments: values)
            let result: ToolExecutionResult
            do {
                let output = try await self.tool.invoke(values, ToolContext(runId: UUID()))
                result = ToolExecutionResult(output: output, isError: false, duration: ContinuousClock.now - started)
            } catch {
                self.yieldEvent(.toolCallExecuted(
                    call: call,
                    result: ToolExecutionResult(
                        output: .object(["error": .string(String(describing: error))]),
                        isError: true,
                        duration: ContinuousClock.now - started
                    )
                ))
                // Thrown on, so the provider's pipeline reads a failure:
                // it adds `ToolFailure.guidance` and tells the runaway
                // guard. Returned as text, an error read as a result.
                throw error
            }
            self.yieldEvent(.toolCallExecuted(call: call, result: result))
            guard let data = try? result.output.canonicalData(),
                  let text = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return text
        }

        // MARK: Internal

        /// The generated arguments as JSON, read through the fallback
        /// string when the schema fell back.
        static func arguments(from content: GeneratedContent, schema: JSONSchema) -> JSONValue {
            guard let data = content.jsonString.data(using: .utf8),
                  let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
                return .object([:])
            }
            if case let .object(fields) = value, fields.count == 1,
               case let .string(payload)? = fields[Self.fallbackField],
               !Self.declares(Self.fallbackField, in: schema) {
                return switch ToolArgumentDecoder.decode(payload, for: schema) {
                case let .success(decoded): decoded.value
                case .failure: .object([:])
                }
            }
            guard case let .object(fields) = value, case let .object(properties, _, _, _) = schema else {
                return value
            }
            return .object(Self.restored(fields, properties: properties))
        }

        /// The top-level arguments, every one optional to the model.
        ///
        /// A required field the model must fill is filled with a guess
        /// when the user gave nothing: asked the weather with no city,
        /// the device model sent "New York" 16 of 16 times (G1g). Left
        /// optional, with a line saying not to guess, the model can
        /// leave it out; `ToolInvocationPipeline` still refuses the
        /// call for the missing argument and tells the model to ask
        /// (G1e).
        static func argumentsSchema(for schema: JSONSchema, name: String) -> DynamicGenerationSchema {
            guard case let .object(properties, required, description, _) = schema else {
                return self.dynamicSchema(for: schema, name: name)
            }
            // The model fills fields in this order. What goes in a free-form
            // field depends on the others: which action these are for.
            let names = properties.keys.sorted()
            let ordered = names.filter { !Self.isFreeForm(properties[$0] ?? .null) }
                + names.filter { Self.isFreeForm(properties[$0] ?? .null) }
            let fields = ordered.map { key in
                let property = properties[key] ?? .null
                let note = Self.isFreeForm(property)
                    ? Self.freeFormNote
                    : required.contains(key) ? Self.requiredNote : Self.optionalNote
                return DynamicGenerationSchema.Property(
                    name: key,
                    description: [Self.description(of: property), note].compactMap(\.self).joined(separator: " "),
                    schema: Self.dynamicSchema(for: property, name: name + "_" + Self.typeName(key)),
                    isOptional: true
                )
            }
            return DynamicGenerationSchema(name: name, description: description, properties: fields)
        }

        /// `schema` as a `DynamicGenerationSchema`. Object and choice
        /// types are named from `name`, which must be unique within the
        /// tool, so nested names follow the property path.
        static func dynamicSchema(for schema: JSONSchema, name: String) -> DynamicGenerationSchema {
            switch schema {
            case let .string(description, enumValues?) where !enumValues.isEmpty:
                return DynamicGenerationSchema(name: name, description: description, anyOf: enumValues)
            case .string, .null:
                return DynamicGenerationSchema(type: String.self)
            case .number:
                return DynamicGenerationSchema(type: Double.self)
            case .integer:
                return DynamicGenerationSchema(type: Int.self)
            case .boolean:
                return DynamicGenerationSchema(type: Bool.self)
            case let .array(items, _):
                return DynamicGenerationSchema(arrayOf: Self.dynamicSchema(for: items, name: name + "Item"))
            case .object where self.isFreeForm(schema):
                return self.namedValues(name: name)
            case let .object(properties, required, description, _):
                let fields = properties.keys.sorted().map { key in
                    let property = properties[key] ?? .null
                    return DynamicGenerationSchema.Property(
                        name: key,
                        description: Self.description(of: property),
                        schema: Self.dynamicSchema(for: property, name: name + "_" + Self.typeName(key)),
                        isOptional: !required.contains(key) || Self.isNullable(property)
                    )
                }
                return DynamicGenerationSchema(name: name, description: description, properties: fields)
            case let .oneOf(all), let .anyOf(all):
                // "or null" means the field can be left out. Offered as a
                // choice, null could only be a string.
                let choices = all.filter { $0 != .null }
                if choices.count == 1 {
                    return Self.dynamicSchema(for: choices[0], name: name)
                }
                return DynamicGenerationSchema(
                    name: name,
                    anyOf: choices.enumerated().map { index, choice in
                        Self.dynamicSchema(for: choice, name: "\(name)_\(index)")
                    }
                )
            case let .allOf(parts):
                return Self.dynamicSchema(for: Self.merged(parts), name: name)
            }
        }

        // MARK: Private

        private static let requiredNote =
            "Required. Use only a value the user gave; if they haven't, leave it out and do not guess."
        private static let optionalNote = "Optional. Leave it out unless the user gave it."
        /// "Leave it out" here loses the dates and limits another tool's
        /// answer said to send.
        private static let freeFormNote =
            "The fields to send, each with its name and value. Fill in every field the request needs."

        private let tool: AnyTool
        private let yieldEvent: @Sendable (ProviderEvent) -> Void

        /// Whether `schema` is an object that doesn't say what goes in it,
        /// as in "arguments for the action you picked". Built as written
        /// it has no fields, so the model could only send `{}`.
        private static func isFreeForm(_ schema: JSONSchema) -> Bool {
            switch schema {
            case let .object(properties, _, _, _):
                return properties.isEmpty
            case let .oneOf(all), let .anyOf(all):
                let choices = all.filter { $0 != .null }
                return choices.count == 1 && Self.isFreeForm(choices[0])
            default:
                return false
            }
        }

        private static func isNullable(_ schema: JSONSchema) -> Bool {
            switch schema {
            case let .oneOf(choices), let .anyOf(choices):
                choices.contains(.null)
            default:
                schema == .null
            }
        }

        /// A list of names and values. The device model filled this with
        /// the right fields; asked for the object as a JSON string, it
        /// stopped at the first quote inside it.
        private static func namedValues(name: String) -> DynamicGenerationSchema {
            let value = DynamicGenerationSchema(name: name + "_Value", anyOf: [
                DynamicGenerationSchema(type: Int.self),
                DynamicGenerationSchema(type: Double.self),
                DynamicGenerationSchema(type: Bool.self),
                DynamicGenerationSchema(type: String.self),
            ])
            return DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(name: name + "_Field", properties: [
                DynamicGenerationSchema.Property(
                    name: "name", description: "The field's name.", schema: DynamicGenerationSchema(type: String.self)
                ),
                DynamicGenerationSchema.Property(name: "value", description: "The field's value.", schema: value),
            ]))
        }

        private static func restored(
            _ fields: [String: JSONValue],
            properties: [String: JSONSchema]
        ) -> [String: JSONValue] {
            fields.reduce(into: [:]) { result, field in
                result[field.key] = properties[field.key].map { Self.restored(field.value, schema: $0) } ?? field.value
            }
        }

        /// `value` with each list `namedValues` asked for turned back into
        /// the object the tool expects.
        private static func restored(_ value: JSONValue, schema: JSONSchema) -> JSONValue {
            switch (schema, value) {
            case let (.object(properties, _, _, _), .object(fields)) where !properties.isEmpty:
                .object(Self.restored(fields, properties: properties))
            case let (.object(properties, _, _, _), .array(items)) where properties.isEmpty:
                Self.object(fromNamedValues: items) ?? value
            case let (.array(itemSchema, _), .array(items)):
                .array(items.map { Self.restored($0, schema: itemSchema) })
            case let (.oneOf(choices), _), let (.anyOf(choices), _):
                // The choice the model took is the one that changes it.
                choices.lazy.map { Self.restored(value, schema: $0) }.first { $0 != value } ?? value
            case let (.allOf(parts), _):
                Self.restored(value, schema: Self.merged(parts))
            default:
                value
            }
        }

        private static func object(fromNamedValues items: [JSONValue]) -> JSONValue? {
            var object: [String: JSONValue] = [:]
            for item in items {
                guard case let .object(entry) = item, case let .string(name)? = entry["name"] else {
                    return nil
                }
                if !name.isEmpty, let value = entry["value"] {
                    object[name] = value
                }
            }
            return .object(object)
        }

        /// Tool arguments are always an object; a tool that declares
        /// something else gets an empty one.
        private static func objectRoot(_ schema: JSONSchema) -> JSONSchema {
            switch schema {
            case .object:
                schema
            case let .allOf(parts):
                Self.merged(parts)
            default:
                .object(properties: [:])
            }
        }

        /// The objects of an `allOf` as one object; anything else keeps
        /// its first part.
        private static func merged(_ parts: [JSONSchema]) -> JSONSchema {
            var properties: [String: JSONSchema] = [:]
            var required: [String] = []
            for part in parts {
                guard case let .object(partProperties, partRequired, _, _) = part else {
                    return parts.first ?? .null
                }
                properties.merge(partProperties) { first, _ in first }
                required += partRequired.filter { !required.contains($0) }
            }
            return .object(properties: properties, required: required)
        }

        private static func declares(_ field: String, in schema: JSONSchema) -> Bool {
            guard case let .object(properties, _, _, _) = schema else {
                return false
            }
            return properties[field] != nil
        }

        private static func description(of schema: JSONSchema) -> String? {
            switch schema {
            case let .string(description, _), let .number(description), let .integer(description),
                 let .boolean(description), let .array(_, description), let .object(_, _, description, _):
                description
            case .oneOf, .anyOf, .allOf, .null:
                nil
            }
        }

        /// A type name from a tool or property name: letters, digits and
        /// underscores only.
        private static func typeName(_ name: String) -> String {
            let cleaned = String(name.map { $0.isLetter || $0.isNumber ? $0 : "_" })
            return cleaned.isEmpty ? "Arguments" : cleaned + "Arguments"
        }
    }

#endif
