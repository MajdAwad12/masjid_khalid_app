import Foundation
import Vision

struct TextRow: Codable {
    let text: String
    let x: Double
    let y: Double
}

let request = VNRecognizeTextRequest()
request.recognitionLevel = .accurate
request.recognitionLanguages = ["en-US"]
request.usesLanguageCorrection = false
let image = URL(fileURLWithPath: CommandLine.arguments[1])
try VNImageRequestHandler(url: image, options: [:]).perform([request])
let rows = (request.results ?? []).compactMap { observation -> TextRow? in
    guard let text = observation.topCandidates(1).first?.string else { return nil }
    let bounds = observation.boundingBox
    return TextRow(text: text, x: Double(bounds.midX), y: Double(1 - bounds.midY))
}
FileHandle.standardOutput.write(try JSONEncoder().encode(rows))
