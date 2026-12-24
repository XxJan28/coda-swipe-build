#if os(iOS)
import Combine
import CoreMotion
import SwiftUI
import UIKit
import os

/// Follow the phone's physical orientation automatically.
///
/// Portrait Orientation Lock stops the system from rotating the interface
/// when the device turns, but an app may still ask its scene for a new
/// geometry. The controller watches the gravity vector through Core Motion
/// and, once the phone has settled clearly into portrait or landscape,
/// requests that orientation. Nothing is pinned afterwards: turning the
/// phone back requests the other axis again, so the interface always
/// follows the device instead of staying locked to one side.
@MainActor
public final class ShakeOrientationController {
    public static let shared = ShakeOrientationController()

    /// Orientations the app delegate reports. Always the full set, so the
    /// scene is never locked to the axis it last rotated to.
    public static var supportedOrientations: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown
    }

    private let motion = CMMotionManager()
    /// Samples are analysed here, so the motion stream never touches the
    /// main thread and cannot compete with the rotation animation.
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "Coda.AutoRotate"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()
    private let detector = GravityOrientationDetector()
    private let log = Logger(subsystem: "wow.caicai.coda", category: "AutoRotate")

    private var observers: [AnyCancellable] = []

    private init() {}

    /// Called once at launch. Follows the setting and the app's foreground
    /// state directly, independent of any SwiftUI view being on screen.
    public func activate() {
        // iPhone only: iPad supports multitasking and follows the system orientation.
        guard UIDevice.current.userInterfaceIdiom == .phone, observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            SettingsManager.shared.$autoRotateOrientation
                .removeDuplicates()
                .sink { [weak self] isOn in
                    self?.updateListening(settingOn: isOn)
                },
            center.publisher(for: UIApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in self?.updateListening() },
            center.publisher(for: UIApplication.willResignActiveNotification)
                .sink { [weak self] _ in self?.setListening(false) },
        ]
        updateListening()
    }

    private func updateListening(settingOn: Bool? = nil) {
        let isOn = settingOn ?? SettingsManager.shared.autoRotateOrientation
        setListening(isOn && UIApplication.shared.applicationState == .active)
    }

    private func setListening(_ listening: Bool) {
        if listening { start() } else { stop() }
    }

    private func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        let detector = detector
        // Re-evaluate from scratch, so a phone already held sideways when
        // the app comes to the front rotates without needing another turn.
        motionQueue.addOperation { detector.reset() }
        motion.deviceMotionUpdateInterval = 1.0 / 20.0
        motion.startDeviceMotionUpdates(to: motionQueue) { data, _ in
            guard let data, let target = detector.orientationToRequest(for: data) else { return }
            DispatchQueue.main.async {
                ShakeOrientationController.shared.applyOrientation(target)
            }
        }
    }

    private func stop() {
        if motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
    }

    /// Asks the scene to turn to the axis the phone is now held on. The
    /// supported orientations stay unrestricted, so the next turn of the
    /// phone can ask for the other axis right away.
    private func applyOrientation(_ target: UIInterfaceOrientationMask) {
        guard SettingsManager.shared.autoRotateOrientation,
              UIApplication.shared.applicationState == .active,
              let scene = activeScene else { return }
        let current = UIInterfaceOrientationMask(scene.interfaceOrientation)
        guard current.isEmpty || !target.contains(current) else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { [log, motionQueue, detector] error in
            log.error("Geometry update failed: \(error.localizedDescription, privacy: .public)")
            // Let the detector ask again instead of assuming it landed.
            motionQueue.addOperation { detector.resetEmitted() }
        }
    }

    private var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    }
}

/// Turns the gravity stream into orientation requests. Used only on the
/// controller's serial motion queue, so its state needs no synchronisation.
private final class GravityOrientationDetector: @unchecked Sendable {
    /// Gravity component along one axis that counts as clearly held on
    /// that axis (about 46 degrees of tilt), so diagonal holds in between
    /// ask for nothing and the interface stays where it is.
    private static let axisThreshold = 0.72
    /// Below this much gravity in the screen plane the phone is lying
    /// roughly flat, which says nothing about the wanted orientation.
    private static let planarThreshold = 0.55
    /// How long a candidate must hold steady before it is requested, so
    /// passing through an axis mid-turn does not trigger a rotation.
    private static let settleTime: TimeInterval = 0.25

    private var candidate: UIInterfaceOrientationMask?
    private var candidateSince: TimeInterval = 0
    private var emitted: UIInterfaceOrientationMask?
    private var lastTimestamp: TimeInterval = 0
    private var retryAfter: TimeInterval = 0

    func reset() {
        candidate = nil
        emitted = nil
        retryAfter = 0
    }

    /// A failed geometry request may be asked again, but not in a tight
    /// loop: wait, then require the axis to settle once more.
    func resetEmitted() {
        emitted = nil
        candidate = nil
        retryAfter = lastTimestamp + 2
    }

    /// The orientation to request now, or nil while the phone is flat,
    /// diagonal, still settling, or already asked for this axis.
    func orientationToRequest(for data: CMDeviceMotion) -> UIInterfaceOrientationMask? {
        lastTimestamp = data.timestamp
        guard data.timestamp >= retryAfter,
              let next = Self.candidate(gravity: data.gravity) else {
            candidate = nil
            return nil
        }
        if next != candidate {
            candidate = next
            candidateSince = data.timestamp
            return nil
        }
        guard next != emitted, data.timestamp - candidateSince >= Self.settleTime else {
            return nil
        }
        emitted = next
        return next
    }

    private static func candidate(gravity: CMAcceleration) -> UIInterfaceOrientationMask? {
        let x = gravity.x, y = gravity.y
        guard (x * x + y * y).squareRoot() >= planarThreshold else { return nil }
        if y < -axisThreshold, abs(y) > abs(x) {
            return .portrait
        }
        if abs(x) > axisThreshold, abs(x) > abs(y) {
            // gravity.x < 0 means the left edge is lower, which is the
            // interface's landscapeRight; mirrored for the right edge.
            return x > 0 ? .landscapeLeft : .landscapeRight
        }
        // Diagonal, or upside down (unsupported on iPhone): no request.
        return nil
    }
}
#endif

#if os(iOS)
private extension UIInterfaceOrientationMask {
    init(_ orientation: UIInterfaceOrientation) {
        switch orientation {
        case .portrait: self = .portrait
        case .portraitUpsideDown: self = .portraitUpsideDown
        case .landscapeLeft: self = .landscapeLeft
        case .landscapeRight: self = .landscapeRight
        default: self = []
        }
    }
}
#endif
