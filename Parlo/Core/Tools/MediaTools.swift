import Foundation
import ParloKit
import SwiftData

/// Draws images with the provider and model chosen under Image Generation.
struct GenerateImageTool: ChatTool {
    static let name = "generate_image"
    let context: ModelContext?

    var definition: ToolDefinition {
        ToolDefinition(
            name: Self.name,
            description: "Creates an image from a description and shows it to the person below your reply. Write a detailed prompt: subject, style, composition, lighting and any text to include. Don't repeat the image in your answer; briefly say what you made.",
            parameters: ToolSchema.object([
                "prompt": ToolSchema.string("What the image shows, in detail."),
                "size": ToolSchema.string("Optional size such as 1024x1024 (square), 1536x1024 (landscape) or 1024x1536 (portrait)."),
            ], required: ["prompt"])
        )
    }

    var needsApproval: Bool { false }

    func run(_ arguments: [String: JSONValue]) async throws -> String {
        try await perform(arguments).text
    }

    func perform(_ arguments: [String: JSONValue]) async throws -> ToolOutput {
        guard let context else { throw ToolError("Image generation isn't available here.") }
        let prompt = try arguments.string("prompt")
        let (endpoint, model, _) = try MediaService.imageGeneration.endpoint(in: context)
        let size = arguments.optionalString("size") ?? MediaSettings.imageSize
        let images = try await ImageGenerationClient(endpoint: endpoint).generate(
            prompt: prompt,
            model: model,
            size: size.isEmpty ? nil : size
        )
        guard !images.isEmpty else { throw ToolError("The image service returned no image.") }
        return ToolOutput(text: "Generated \(images.count) image(s); they are shown to the person.", attachments: images)
    }
}
