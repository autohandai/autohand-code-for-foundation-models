import Foundation
import FoundationModels
import ImageIO
import UniformTypeIdentifiers

/// Per-model limits applied to every turn, including follow-up turns requested by tools.
public struct AutohandRequestPolicy: Sendable {
  /// The largest maximum output token count to send. A smaller per-turn request wins.
  public var maximumOutputTokens: Int?
  /// The encoding used for image attachments when constructing a remote request.
  public var imageEncoding: AutohandImageEncoding

  public init(maximumOutputTokens: Int? = nil, imageEncoding: AutohandImageEncoding = .png) {
    self.maximumOutputTokens = maximumOutputTokens
    self.imageEncoding = imageEncoding
  }
}

/// Controls the size and format of uploaded images.
public enum AutohandImageEncoding: Sendable {
  /// Preserve the input pixel dimensions and alpha channel.
  case png
  /// Fit the image within this dimension, preserving aspect ratio. Quality ranges from 0 to 1.
  /// Transparent pixels composite onto white. Smaller images retain their original dimensions.
  case jpeg(maximumDimension: Int, quality: Double)

  func dataURL(_ attachment: Transcript.ImageAttachment) throws -> String {
    var image = attachment.cgImage
    let type: UTType
    var properties: [CFString: Any] = [kCGImagePropertyOrientation: attachment.orientation.rawValue]
    switch self {
    case .png:
      type = .png
    case .jpeg(let maximumDimension, let quality):
      guard maximumDimension > 0, (0...1).contains(quality) else {
        throw AutohandRequestError.invalidImageEncoding
      }
      let scale = min(1, Double(maximumDimension) / Double(max(image.width, image.height)))
      let width = max(1, Int((Double(image.width) * scale).rounded()))
      let height = max(1, Int((Double(image.height) * scale).rounded()))
      guard
        let context = CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
      else { throw AutohandRequestError.imageEncodingFailed }
      let bounds = CGRect(x: 0, y: 0, width: width, height: height)
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(bounds)
      context.interpolationQuality = .high
      context.draw(image, in: bounds)
      guard let resized = context.makeImage() else {
        throw AutohandRequestError.imageEncodingFailed
      }
      image = resized
      type = .jpeg
      properties[kCGImageDestinationLossyCompressionQuality] = quality
    }
    let buffer = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        buffer, type.identifier as CFString, 1, nil)
    else { throw AutohandRequestError.imageEncodingFailed }
    CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    guard CGImageDestinationFinalize(destination) else {
      throw AutohandRequestError.imageEncodingFailed
    }
    let mimeType = type == .png ? "image/png" : "image/jpeg"
    return "data:\(mimeType);base64," + (buffer as Data).base64EncodedString()
  }
}

/// Errors detected locally, before the SDK sends the inference request.
public enum AutohandRequestError: Error, LocalizedError, Equatable {
  case invalidCredential
  case invalidOutputBudget
  case invalidImageEncoding
  case imageEncodingFailed
  case invalidToolHistory

  public var errorDescription: String? {
    switch self {
    case .invalidCredential:
      "Provide a nonempty bearer token without whitespace or control characters."
    case .invalidOutputBudget: "The maximum output token count must be positive."
    case .invalidImageEncoding:
      "JPEG requires a positive maximum dimension and a quality between zero and one."
    case .imageEncodingFailed: "The image could not be encoded for the inference request."
    case .invalidToolHistory:
      "Each recorded tool call needs exactly one matching tool result before the next message."
    }
  }
}

extension AutohandRequestPolicy {
  static func acceptsUTF8(_ type: UTType) -> Bool {
    type.conforms(to: .plainText) && !type.conforms(to: .utf16PlainText)
      && !type.conforms(to: .utf16ExternalPlainText)
  }
}
