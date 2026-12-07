import AVFoundation
import VideoToolbox

// The Mac's hardware video encoder takes only so many encodes at once. A writer that starts while others keep it busy
// fails within its first few frames, where the software encoder would have managed.
enum HardwareEncoder {
    // AVFoundation's -11800, from -17691: the failure a busy hardware encoder gives.
    static func wasBusy(_ error: Error?) -> Bool {
        guard let error = error as NSError?, error.domain == AVFoundationErrorDomain, error.code == AVError.unknown.rawValue,
              let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError else { return false }
        return underlying.domain == NSOSStatusErrorDomain && underlying.code == -17691
    }

    // An encoder specification, for AVVideoEncoderSpecificationKey, that has the software encoder do the work.
    static let avoided: [String: Any] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: false]
}
