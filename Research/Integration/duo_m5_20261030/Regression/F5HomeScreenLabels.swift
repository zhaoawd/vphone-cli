// Recognize English Home Screen labels in archived Duo images.
import Foundation
import Vision

struct LabelReading: Encodable {
    let file: String
    let labels: [String]
}

let labels: Set<String> = ["FaceTime", "Calendar", "Photos", "Camera", "Mail", "Clock", "Maps", "Health", "Wallet"]
let readings = try CommandLine.arguments.dropFirst().map { path in
    try autoreleasepool {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])
        let hits = labels.intersection((request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first, text.confidence >= 0.8 else { return nil }
            return text.string
        })
        return LabelReading(file: path, labels: hits.sorted())
    }
}
print(String(decoding: try JSONEncoder().encode(readings), as: UTF8.self))
