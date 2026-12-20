import Foundation

@MainActor
@main struct OrientationHoldTests {
    static func main() async {
        let short = OrientationControl()
        let long = OrientationControl()
        let stopped = OrientationControl()
        for control in [short, long, stopped] {
            await control.probe()
            control.followOrientation(["degrees": NSNumber(value: 90), "device_degrees": NSNumber(value: 270)])
            control.foldAngle = 180
            control.foldPosition = "open"
            control.foldSweepSeconds = 0.5
        }

        var failed = 0
        var total = 0
        func check(_ name: String, _ passed: Bool) {
            total += 1
            if !passed {
                print("FAIL: \(name)")
                failed += 1
            }
        }
        let touch = OrientationControl()
        touch.guestCapabilities = ["touch"]
        check("disconnected guest cannot take Hypervisor touches", !touch.useGuestTouchInjection(hypervisor: true))
        touch.isConnected = true
        for version in ["18.6", "26.5", "27.2"] {
            touch.guestIOSVersion = version
            check("Hypervisor uses guest touch on \(version)", touch.useGuestTouchInjection(hypervisor: true))
            check("PV=3 keeps the version-specific route on \(version)",
                  touch.useGuestTouchInjection(hypervisor: false) == (version == "18.6"))
        }
        touch.guestCapabilities = []
        check("Hypervisor requires the guest touch capability", !touch.useGuestTouchInjection(hypervisor: true))

        var drag = OrientationControl.DragStart()
        let start = CGPoint(x: 0.5, y: 0.75)
        let end = CGPoint(x: 0.5, y: 0.25)
        func begin() { _ = drag.intermediatePoints(phase: 0, point: start, time: 1) }
        begin()
        check("tap adds no moves", drag.intermediatePoints(phase: 3, point: start, time: 1.001).isEmpty)
        begin()
        check("stationary first move", drag.intermediatePoints(phase: 1, point: start, time: 1.0001).isEmpty)
        let moves = drag.intermediatePoints(phase: 1, point: end, time: 1.001)
        check("coalesced drag preserves direction", moves.count == 4 && moves.allSatisfy { $0.x == 0.5 } &&
              zip(moves, moves.dropFirst()).allSatisfy { $0.y > $1.y })
        check("no repeated moves on lift", drag.intermediatePoints(phase: 3, point: end, time: 1.002).isEmpty)
        begin()
        check("displacement at lift includes endpoint", drag.intermediatePoints(phase: 3, point: end, time: 1.001).last == end)
        begin()
        check("sampled stroke is unchanged", drag.intermediatePoints(phase: 1, point: end, time: 1.02).isEmpty)
        begin()
        let nearby = CGPoint(x: 0.51, y: 0.75)
        check("small movement needs no interpolation", drag.intermediatePoints(phase: 1, point: nearby, time: 1.002).isEmpty)
        check("later moves are unchanged", drag.intermediatePoints(phase: 1, point: end, time: 1.003).isEmpty)

        var longUpdates: [VPhoneDisplayOrientation?] = []
        var shortUpdates: [VPhoneDisplayOrientation?] = []
        long.observeInterfaceOrientation { longUpdates.append($0) }
        short.observeInterfaceOrientation { shortUpdates.append($0) }

        let clock = ContinuousClock()
        let began = clock.now
        var disconnects = 0
        long.onDisconnect = { disconnects += 1 }
        long.setDisconnected()
        short.setDisconnected()
        stopped.setDisconnected()
        check("disconnect holds both directions without a portrait notification",
              !long.isConnected && long.interfaceOrientation == .landscapeLeft &&
                  long.deviceOrientation == .landscapeRight && longUpdates.isEmpty)
        check("fold state and guest capabilities clear immediately",
              long.foldAngle == nil && long.foldPosition == nil && long.foldSweepSeconds == 0 &&
                  long.guestCapabilities.isEmpty && disconnects == 1)
        stopped.transport = 1
        stopped.stop()
        check("stopping during the hold clears both directions immediately",
              stopped.transport == nil && stopped.interfaceOrientation == nil && stopped.deviceOrientation == nil)

        await short.probe()
        check("reconnection preserves both directions",
              short.isConnected && short.interfaceOrientation == .landscapeLeft &&
                  short.deviceOrientation == .landscapeRight && shortUpdates.isEmpty)
        short.followOrientation(["degrees": NSNumber(value: 270), "device_degrees": NSNumber(value: 90)])

        let lateHealth = OrientationControl()
        lateHealth.delayHealth = true
        let probe = Task { await lateHealth.probe() }
        lateHealth.monitor = probe
        while lateHealth.pendingHealth == nil { await Task.yield() }
        lateHealth.stop()
        lateHealth.pendingHealth?.resume()
        await probe.value
        check("a stopped monitor cannot reconnect on a late health response", !lateHealth.isConnected)

        let lateRotation = OrientationControl()
        await lateRotation.probe()
        lateRotation.interfaceOrientation = .landscapeLeft
        lateRotation.delayRotation = true
        let rotation = Task { try? await lateRotation.rotate(toFirstOf: [.landscapeRight]) }
        while lateRotation.pendingRotation == nil { await Task.yield() }
        lateRotation.stop()
        lateRotation.pendingRotation?.resume()
        _ = await rotation.value
        check("a stopped rotation cannot restore the window direction", lateRotation.interfaceOrientation == nil)

        try? await clock.sleep(until: began.advanced(by: .seconds(3)))
        long.setDisconnected()
        check("repeated failure keeps the original orientation before expiry",
              disconnects == 1 && long.interfaceOrientation == .landscapeLeft && longUpdates.isEmpty)
        let deadline = began.advanced(by: .seconds(7))
        while long.interfaceOrientation != nil, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        check("a prolonged disconnect clears both directions once, after five seconds",
              began.duration(to: clock.now) >= .seconds(5) && clock.now < deadline &&
                  long.interfaceOrientation == nil && long.deviceOrientation == nil && longUpdates == [nil])
        check("the old timer does not clear the new reading after reconnect",
              short.interfaceOrientation == .landscapeRight && short.deviceOrientation == .landscapeLeft &&
                  shortUpdates == [.landscapeRight])
        short.stop()
        check("stopping while connected also clears both directions immediately",
              short.interfaceOrientation == nil && short.deviceOrientation == nil &&
                  shortUpdates == [.landscapeRight, nil])

        print("Orientation hold: \(total - failed)/\(total) passed")
        if failed != 0 { exit(1) }
    }
}
