import Foundation

// What the empty stitch offers from the list: today's recordings that no video from the stitch has used.
extension StitchModel {
    // Oldest first, each as its MP4, or as the recording itself while that's compressed. The button asks each time it's
    // drawn, so nothing here reads the disk.
    var todaysRecordings: [URL] {
        let stitching = Set(exports.filter { $0.isActive && !$0.isSingle }.flatMap { $0.clips.map(\.url) })
        let saved: [(file: URL, stamp: FileStamp)] = library.compactMap { file in
            guard let stamp = file.stamp, let original = originals.first(where: { $0.video.isSameFile(as: stamp) }),
                  original.isStitched != true, !stitching.contains(original.file) else { return nil }
            return (file.url, original.stamp)
        }
        return (saved + recordingsBeingCompressed)
            .filter { !stitching.contains($0.file) && Calendar.current.isDate($0.stamp.modifiedDate, inSameDayAs: today) }
            .sorted { $0.stamp.modified < $1.stamp.modified }
            .map(\.file)
    }

    // One whose text Redact Text no longer covers waits for its MP4, since the recording would show that text.
    private var recordingsBeingCompressed: [(file: URL, stamp: FileStamp)] {
        let covered = Set(activeHiddenText)
        return exports.compactMap { export in
            guard export.isActive, export.isSingle, export.replaces == nil, covered.isSuperset(of: export.texts),
                  let file = export.clips.first?.url, let stamp = export.original else { return nil }
            return (file, stamp)
        }
    }

    static func todaysRecordingsTitle(_ count: Int) -> String {
        count == 1 ? "Add 1 Recording from Today" : "Add \(count) Recordings from Today"
    }

    func addTodaysRecordings() {
        let recordings = todaysRecordings
        // Screen Stitch recorded these, so the Trash needn't ask.
        sessionRecordings.formUnion(recordingsBeingCompressed.map(\.file).filter(recordings.contains))
        stitchFromList(recordings)
    }
}
