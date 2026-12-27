func testDCPDSIPanel(_ board: VPhoneD16Board) throws {
    for mode: VPhoneDCPDSIPanel.Mode in [.dataPort, .empty, .short, .second, .zeros] {
        var panel = VPhoneDCPDSIPanel(mode, width: board.width, height: board.height)
        try check(panel.read(0x70) == nil && panel.read(0x74) == nil && panel.read(0xc0010) == nil)
        try check(!panel.write(0x6c, 0x1105) && !panel.write(0x70, 0) && !panel.write(0x74, 5))
        try check(panel.write(0x6c, 0x4905) && panel.read(0x74) == 5)
        try check(!panel.write(0x6c, 0x4905) && panel.write(0x6c, 0x1105))
        try check(panel.read(0xbc) == 0 && panel.read(0xc0) == 0)
        try check(!panel.write(0x6c, 0xffff37) && panel.write(0x6c, 0x2037))
        var wake = panel
        try check(!wake.write(0x6C, 0x14B815, modeCommand: true))
        try check(!wake.write(0x6C, 0x205315, display: .afterWake))
        try check(!wake.write(0x70, 0x14B815, display: .afterWake))
        try check(wake.write(0x6C, 0x14B815, display: .afterWake) == (mode == .zeros))
        if mode == .zeros {
            try check(!wake.write(0x6C, 0x14B815, display: .afterWake) && wake.read(0x74) == 5)
            try check(!wake.write(0x6C, 0x205315) && wake.write(0x6C, 0x205315, display: .afterWake))
            try check(wake.swapCommand == nil && !wake.displayOn && wake.reads.isEmpty)
            try check(!wake.write(0x6C, 0x205315, display: .afterWake) && wake.read(0x74) == 5)
            try check(wake.write(0x70, 0x0400002A) && wake.write(0x70, 0x37) && wake.write(0x6C, 0x529))
            try check(wake.write(0x70, 0x0900002B) && wake.write(0x70, 0x23) && wake.write(0x6C, 0x529))
            try check(wake.columns == 1080 && wake.rows == 2340 && !wake.displayOn && wake.write(0x6C, 0x2905))
            try check(wake.displayOn && !wake.write(0x6C, 0x14B815, display: .afterWake))
            try check(!wake.write(0x6C, 0x205315, display: .afterIRQ))
            try check(!wake.write(0x6C, 0x205315, display: .afterReturn))
            try check(!wake.write(0x70, 0x205315, display: .afterWakeIRQ))
            try check(!wake.write(0x6C, 0x205314, display: .afterWakeIRQ))
            try check(wake.write(0x6C, 0x205315, display: .afterWakeIRQ))
            try check(wake.swapCommand == .issued && !wake.write(0x6C, 0x205315, display: .afterWakeIRQ))
            try check(wake.read(0x74) == 5 && wake.reads.isEmpty && wake.offCommand == nil)
            try check(!wake.write(0x70, 0x1F951, display: .afterReturn))
            try check(!wake.write(0x6C, 0x329, display: .afterWakeReturn))
            try check(wake.write(0x70, 0x1F951, display: .afterWakeReturn) && wake.swapCommand == .payload)
            try check(!wake.write(0x70, 0x1F951, display: .afterWakeReturn))
            try check(wake.write(0x6C, 0x329, display: .afterWakeReturn) && wake.swapCommand == .sent)
            try check(wake.read(0x74) == 5 && wake.read(0x74) == 5)
            let sequence: [(UInt64, UInt32?)] = [(0x6C, 0x205315), (0x74, nil), (0x70, 0x1F951),
                                                  (0x6C, 0x329), (0x74, nil), (0x74, nil)]
            for (i, access) in sequence.enumerated() {
                let when: VPhoneDCPDSIPanel.Display = i < 2 ? .afterWakeIRQ : .afterWakeReturn
                try check(VPhoneDCPDSI.wakeSwapAccess(i, access.0, access.1, display: when))
                try check(!VPhoneDCPDSI.wakeSwapAccess(i, access.0 + 4, access.1, display: when))
                try check(!VPhoneDCPDSI.wakeSwapAccess(i, access.0, 0, display: when))
                try check(!VPhoneDCPDSI.wakeSwapAccess(i, access.0, access.1, display: nil))
                try check(!VPhoneDCPDSI.wakeSwapAccess(i, access.0, access.1, display: i < 2 ? .afterWakeReturn : .afterWakeIRQ))
            }
            try check(!VPhoneDCPDSI.wakeSwapAccess(6, 0x74, nil, display: .afterWakeReturn))
        }
        try check(!panel.write(0x6c, 0xcdb114) && !panel.write(0xc0, 0x1fff))
        try check(panel.read(0xc0010) == 0 && !panel.write(0xc0, 0x2000))
        try check(panel.write(0xc0, 0x1fff) && !panel.write(0xc0, 0x1fff))
        try check(!panel.write(0x6c, 0xcdb214) && panel.write(0x6c, 0xcdb114))
        try check(panel.read(0xc0) == 0)
        try check(!panel.write(0x6c, 0xcdb114) && panel.reads[0].bytes == 32)
        if mode == .dataPort {
            try check(panel.read(0x74) == 5 && panel.read(0x70) == nil)
            continue
        }
        let first = mode == .empty || mode == .second ? 0 : 8
        for _ in 0 ..< first {
            try check(!panel.write(0x6c, 0x3937))
            try check(panel.read(0x74) == 5 && panel.read(0x70) == 0)
        }
        try check(panel.read(0x74) == 0x15 && panel.read(0x70) == nil && panel.reads[0].words == first)
        try check(panel.write(0x6c, 0x3937) && panel.write(0x6c, 0xb215))
        try check(panel.read(0xc0010) == 0 && panel.write(0xc0, 0x1fff))
        try check(!panel.write(0x6c, 0x4ee514))
        try check(panel.write(0x6c, first == 0 ? 0x55e414 : 0x4ee414))
        let second = mode == .empty ? 0 : (mode == .short ? 14 : 15)
        for _ in 0 ..< second { try check(panel.read(0x74) == 5 && panel.read(0x70) == 0) }
        try check(panel.read(0x74) == 0x15 && panel.read(0x70) == nil)
        try check(panel.reads[1].bytes == 57 && panel.reads[1].words == second)
        try check(panel.write(0x6c, 0xacb215) && panel.write(0x6c, 0x2037))
        if second < 15 {
            try check(panel.write(0x6c, 0x2805) && panel.write(0x6c, 0x1005))
            try check(!panel.write(0x04, 1) && panel.write(0x04, 0) && !panel.displayOn)
            continue
        }
        try check(panel.write(0x6c, 0x205315) && !panel.write(0x6c, 0x2905))
        try check(!panel.write(0x70, 0x0900002b) && !panel.write(0x70, 0x0400012a))
        try check(panel.write(0x70, 0x0400002a) && !panel.write(0x6c, 0x529))
        try check(!panel.write(0x70, 0xff) && panel.write(0x70, 0x37))
        try check(!panel.write(0x70, 0) && !panel.write(0x6c, 0x429) && panel.write(0x6c, 0x529))
        try check(panel.columns == 1080 && panel.rows == nil && !panel.write(0x6c, 0x2905))
        try check(panel.write(0x70, 0x0900002b) && panel.write(0x70, 0x23) && panel.write(0x6c, 0x529))
        try check(panel.rows == 2340 && !panel.write(0x34, 1))
        try check(!panel.write(0x6c, 0x14B815, modeCommand: true))
        try check(panel.write(0x6c, 0x2905) && panel.displayOn && panel.write(0x34, 1))
        try check(!panel.write(0x6c, 0x2905) && !panel.write(0x34, 2))
        try check(!panel.write(0x6c, 0x14B815) && !panel.write(0x6c, 0x14B814, modeCommand: true))
        try check(panel.write(0x6c, 0x14B815, modeCommand: true) == (mode == .zeros))
        try check(!panel.write(0x6c, 0x14B815, modeCommand: true))
        guard mode == .zeros else { continue }
        try check(!panel.write(0x6C, 0x5315, display: .afterOffIRQ))
        try check(!panel.write(0x6C, 0x205315) && !panel.write(0x6C, 0x205315, display: .afterReturn))
        try check(!panel.write(0x6C, 0x205215, display: .afterIRQ))
        try check(panel.write(0x6C, 0x205315, display: .afterIRQ) && panel.swapCommand == .issued)
        try check(!panel.write(0x6C, 0x205315, display: .afterIRQ) && panel.read(0x74) == 0x15)
        try check(!panel.write(0x6C, 0x329, display: .afterReturn))
        try check(!panel.write(0x70, 0x1F951, display: .afterIRQ) && !panel.write(0x70, 0x1F950, display: .afterReturn))
        try check(panel.write(0x70, 0x1F951, display: .afterReturn) && panel.swapCommand == .payload)
        try check(!panel.write(0x70, 0x1F951, display: .afterReturn) && !panel.write(0x6C, 0x329))
        try check(panel.write(0x6C, 0x329, display: .afterReturn) && panel.swapCommand == .sent)
        try check(!panel.write(0x6C, 0x329, display: .afterReturn))
        try check(!panel.write(0x6C, 0x5315) && !panel.write(0x6C, 0x5315, display: .afterReturn))
        try check(!panel.write(0x70, 0x5315, display: .afterOffIRQ))
        try check(!panel.write(0x6C, 0x5314, display: .afterOffIRQ))
        try check(panel.offCommand == nil)
        try check(!panel.write(0x6C, 0x2805, display: .afterOffTable))
        try check(panel.write(0x6C, 0x5315, display: .afterOffIRQ))
        try check(!panel.write(0x6C, 0x2805, display: .afterOffTable))
        try check(!panel.write(0x6C, 0x5315, display: .afterOffIRQ))
        try check(panel.offCommand == .issued && panel.read(0x70) == nil && panel.read(0xBC) == nil)
        try check(panel.displayOn && panel.swapCommand == .sent && panel.read(0x74) == 0x15)
        try check(panel.offCommand == .empty && panel.read(0x74) == nil && !panel.write(0x34, 1))
        try check(!panel.write(0x6C, 0x2805, display: .afterOffIRQ))
        try check(!panel.write(0x6C, 0x2804, display: .afterOffTable))
        try check(!panel.write(0x70, 0x2805, display: .afterOffTable))
        try check(panel.write(0x6C, 0x2805, display: .afterOffTable) && panel.offCommand == .linkIssued)
        try check(!panel.write(0x6C, 0x2805, display: .afterOffTable))
        try check(panel.read(0x70) == nil && panel.read(0x74) == 0x15)
        try check(panel.offCommand == .linkEmpty && panel.read(0x74) == nil)
        try check(!panel.write(0x6C, 0x1005, display: .afterOffTable))
        try check(!panel.write(0x70, 0x1005, display: .afterOffTimer))
        try check(!panel.write(0x6C, 0x2805, display: .afterOffTimer))
        try check(panel.write(0x6C, 0x1005, display: .afterOffTimer))
        try check(panel.sleeping && panel.offCommand == .sleepIssued)
        try check(!panel.write(0x6C, 0x1005, display: .afterOffTimer))
        try check(panel.read(0x70) == nil && panel.read(0x74) == 0x15)
        try check(panel.offCommand == .sleepEmpty && panel.read(0x74) == nil)
        try check(panel.displayOn && panel.swapCommand == .sent && !panel.write(0xC4, 0))
        try check(!panel.write(4, 0, display: .afterOffTimer) && !panel.write(4, 1, display: .afterSleep))
        try check(panel.write(4, 0, display: .afterSleep) && panel.offCommand == .portZero)
        try check(!panel.write(4, 0, display: .afterSleep) && panel.read(0x74) == nil)
        try testSleepPorts()
        print("Verified DCP link and sleep headers, FIFO status and rejected out-of-order writes")
    }
}

private func testSleepPorts() throws {
    let accesses: [(UInt64, UInt32?, UInt32?)] = [
        (0xC4, 0, nil), (0xC8, 0, nil), (0x94, nil, 3), (0x94, 2, nil),
        (0xC4, 0, nil), (0xC8, 0, nil), (0xB4, 1, nil), (0xA0, nil, 15),
        (0xA0, 2, nil), (0xA0, nil, 2), (0xA0, 0, nil), (4, 0, nil),
    ]
    for (step, entry) in accesses.enumerated() {
        let (offset, write, prior) = entry
        try check(VPhoneDCPDSI.portAccess(step, offset, write, stored: prior))
        try check(!VPhoneDCPDSI.portAccess(step + 1, offset, write, stored: prior))
        try check(!VPhoneDCPDSI.portAccess(step, offset + 4, write, stored: prior))
        try check(!VPhoneDCPDSI.portAccess(step, offset, write == nil ? 0 : nil, stored: prior))
        if let prior {
            try check(!VPhoneDCPDSI.portAccess(step, offset, nil, stored: nil))
            try check(!VPhoneDCPDSI.portAccess(step, offset, nil, stored: prior ^ 1))
        } else if let write {
            try check(!VPhoneDCPDSI.portAccess(step, offset, write ^ 1, stored: nil))
        }
    }
    try check(!VPhoneDCPDSI.portAccess(12, 0xC4, 0, stored: 0))
    print("Verified 12 DSI accesses after the sleep command and three independent register readbacks")
}
