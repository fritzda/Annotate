import Foundation

enum CanvasInput: String, Codable {
    case finger, pencil
}

struct ProbeObservation: Encodable, Equatable {
    let schemaVersion = 1
    let startedAt = Date()
    let pickerBranch: String
    private(set) var pickerVisible = false
    private(set) var pickerEverVisible = false
    private(set) var movieReadyForDisplay = false
    private(set) var movieEverReadyForDisplay = false
    private(set) var inputKindsObserved: [CanvasInput] = []
    private(set) var maximumStrokeCount = 0

    mutating func observe(pickerVisible: Bool, movieReady: Bool, input: CanvasInput?, strokeCount: Int) {
        self.pickerVisible = pickerVisible
        pickerEverVisible = pickerEverVisible || pickerVisible
        movieReadyForDisplay = movieReady
        movieEverReadyForDisplay = movieEverReadyForDisplay || movieReady
        if let input, !inputKindsObserved.contains(input) {
            inputKindsObserved.append(input)
        }
        maximumStrokeCount = max(maximumStrokeCount, strokeCount)
    }
}

final class ObservationFile {
    private let destination: URL
    private var lastWritten: ProbeObservation?
    private var observation: ProbeObservation
    private let encoder = JSONEncoder()

    init?(pickerBranch: String) {
        guard ProcessInfo.processInfo.arguments.contains("-M0ObserveMovie"),
              let documents = try? FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true) else { return nil }
        destination = documents.appendingPathComponent("m0-observation.json")
        observation = ProbeObservation(pickerBranch: pickerBranch)
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    @discardableResult
    func record(pickerVisible: Bool, movieReady: Bool, input: CanvasInput?, strokeCount: Int) -> Bool {
        observation.observe(pickerVisible: pickerVisible, movieReady: movieReady, input: input,
                            strokeCount: strokeCount)
        guard observation != lastWritten else { return true }
        do {
            try encoder.encode(observation).write(to: destination, options: .atomic)
            lastWritten = observation
            return true
        } catch {
            return false
        }
    }
}
