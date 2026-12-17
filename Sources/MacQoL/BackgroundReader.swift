import Foundation

/// Has text read in the background, and notices when Vision doesn't come back. Main thread only.
///
/// That happens now and then, and nothing gets Vision to read text again until MacQoL starts anew. It was only seen in
/// test programs with nothing else going on, about once in 10,000 times, but nobody knows why.
final class BackgroundReader {
    static let shared = BackgroundReader()

    /// More than three times what macOS takes to prepare all its models on a fast Mac (see `TextRecognitionWarmUp`).
    static let limit: TimeInterval = 180

    /// Vision didn't come back from a reading.
    private(set) var isStuck = false
    private var readings = 0

    var isReading: Bool {
        readings > 0
    }

    /// Does `work`, and calls `completion` with what it returned, or with nil after `limit` seconds. What comes back
    /// later than that is dropped.
    func read<T>(
        at priority: DispatchQoS.QoSClass,
        limit: TimeInterval = BackgroundReader.limit,
        _ work: @escaping () -> T,
        completion: @escaping (T?) -> Void
    ) {
        readings += 1
        var isGivenUp = false
        let giveUp = DispatchWorkItem {
            isGivenUp = true
            self.isStuck = true
            completion(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: giveUp)

        DispatchQueue.global(qos: priority).async {
            let result = work()
            DispatchQueue.main.async {
                giveUp.cancel()
                self.readings -= 1
                self.isStuck = false
                if !isGivenUp {
                    completion(result)
                }
            }
        }
    }
}
