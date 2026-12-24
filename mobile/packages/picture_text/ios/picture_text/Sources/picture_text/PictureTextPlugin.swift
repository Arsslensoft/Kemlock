import Flutter
import UIKit
import Vision

/// The phone's side of `lib/picture_text.dart`: the lines of text in a picture file, read on the
/// phone by Apple's Vision. A line is a list of words, a word its text and the left, top, right and
/// bottom of its box in pixels.
public class PictureTextPlugin: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "com.kemlock.app.picture_text", qos: .userInitiated)

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "com.kemlock.app/picture_text", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(PictureTextPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "read" else { return result(FlutterMethodNotImplemented) }
    guard let arguments = call.arguments as? [String: Any], let path = arguments["path"] as? String else {
      return result(FlutterError(code: "badPicture", message: "read needs a path", details: nil))
    }
    queue.async {
      do {
        let lines = try Self.read(path)
        DispatchQueue.main.async { result(lines) }
      } catch {
        DispatchQueue.main.async { result(FlutterError(code: "unreadable", message: error.localizedDescription, details: nil)) }
      }
    }
  }

  private static func read(_ path: String) throws -> [[[Any]]] {
    guard let image = UIImage(contentsOfFile: path), let pixels = image.cgImage else {
      throw NSError(domain: "picture_text", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a picture"])
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    // Codes are random letters: a dictionary would "correct" them
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: pixels, orientation: orientation(image.imageOrientation)).perform([request])
    // The size the picture has the right way up, which Vision's boxes are fractions of
    let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    return (request.results ?? []).compactMap { words($0, in: size) }
  }

  private static func words(_ line: VNRecognizedTextObservation, in size: CGSize) -> [[Any]]? {
    guard let candidate = line.topCandidates(1).first else { return nil }
    let text = candidate.string
    return text.split(whereSeparator: { $0.isWhitespace }).map { word -> [Any] in
      // Fractions of the picture, from the bottom left; the word's own box, else the line's
      let box = (try? candidate.boundingBox(for: word.startIndex..<word.endIndex))?.boundingBox ?? line.boundingBox
      return [
        String(word),
        Double(box.minX * size.width),
        Double((1 - box.maxY) * size.height),
        Double(box.maxX * size.width),
        Double((1 - box.minY) * size.height),
      ]
    }
  }

  private static func orientation(_ orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
    switch orientation {
    case .up: return .up
    case .down: return .down
    case .left: return .left
    case .right: return .right
    case .upMirrored: return .upMirrored
    case .downMirrored: return .downMirrored
    case .leftMirrored: return .leftMirrored
    case .rightMirrored: return .rightMirrored
    @unknown default: return .up
    }
  }
}
