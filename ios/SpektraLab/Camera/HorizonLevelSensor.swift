//  HorizonLevelSensor.swift — the viewfinder's electronic level.
//
//  Reads the gravity vector from CoreMotion at 30 Hz and publishes the
//  device's roll in degrees (0 = perfectly level in portrait). The camera
//  screen draws a thin line that turns warm gold when |roll| <= 0.85°,
//  the same threshold the Android camera uses.

import Combine
import CoreMotion
import Foundation

@MainActor
final class HorizonLevelSensor: ObservableObject {
    /// Roll of the device in portrait, in degrees (positive = tilted one way).
    @Published private(set) var tilt: Double = 0
    /// True when the device is close enough to level that the line glows.
    var isLevel: Bool { abs(tilt) <= 0.85 }

    private let manager = CMMotionManager()
    private var running = false

    func start() {
        guard !running else { return }
        guard manager.isDeviceMotionAvailable else { return }
        running = true
        manager.deviceMotionUpdateInterval = 1.0 / 30.0
        manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: OperationQueue.main) { [weak self] motion, _ in
            guard let motion else { return }
            let gx = Double(motion.gravity.x)
            let gy = Double(motion.gravity.y)
            let degrees = atan2(gx, -gy) * 180.0 / Double.pi
            Task { @MainActor in
                self?.tilt = degrees
            }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        manager.stopDeviceMotionUpdates()
        tilt = 0
    }
}
