import Foundation
import MCP

enum ToolResponse {
    static func success<Payload: Codable>(_ payload: Payload) -> CallTool.Result {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let data = try encoder.encode(payload)
            let text = String(decoding: data, as: UTF8.self)
            let structuredContent: Value? = try Value(payload)

            return CallTool.Result(
                content: [
                    .text(text: text, annotations: nil, _meta: nil)
                ],
                structuredContent: structuredContent,
                isError: false
            )
        } catch {
            return failure("Failed to encode tool result: \(error.localizedDescription)")
        }
    }

    static func failure(_ message: String) -> CallTool.Result {
        .init(
            content: [
                .text(text: message, annotations: nil, _meta: nil)
            ],
            isError: true
        )
    }

    static func image<MetadataPayload: Codable>(
        pngData: Data,
        metadata: MetadataPayload
    ) -> CallTool.Result {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            let metadataData = try encoder.encode(metadata)
            let metadataText = String(decoding: metadataData, as: UTF8.self)
            let structuredContent: Value? = try Value(metadata)

            return CallTool.Result(
                content: [
                    .image(
                        data: pngData.base64EncodedString(),
                        mimeType: "image/png",
                        annotations: nil,
                        _meta: nil
                    ),
                    .text(text: metadataText, annotations: nil, _meta: nil)
                ],
                structuredContent: structuredContent,
                isError: false
            )
        } catch {
            return failure("Failed to encode screenshot result: \(error.localizedDescription)")
        }
    }
}
