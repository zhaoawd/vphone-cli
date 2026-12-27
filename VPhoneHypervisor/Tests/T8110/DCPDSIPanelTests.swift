func testDCPDSIPanel(_ board: VPhoneD16Board) throws {
    for mode: VPhoneDCPDSIPanel.Mode in [.dataPort, .empty, .short, .second, .zeros] {
        var panel = VPhoneDCPDSIPanel(mode, width: board.width, height: board.height)
        try check(panel.read(0x70) == nil && panel.read(0x74) == nil && panel.read(0xc0010) == nil)
        try check(!panel.write(0x6c, 0x1105) && !panel.write(0x70, 0) && !panel.write(0x74, 5))
        try check(panel.write(0x6c, 0x4905) && panel.read(0x74) == 5)
        try check(!panel.write(0x6c, 0x4905) && panel.write(0x6c, 0x1105))
        try check(panel.read(0xbc) == 0 && panel.read(0xc0) == 0)
        try check(!panel.write(0x6c, 0xffff37) && panel.write(0x6c, 0x2037))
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
        try check(panel.write(0x6C, 0x5315, display: .afterOffIRQ))
        try check(!panel.write(0x6C, 0x5315, display: .afterOffIRQ))
        try check(panel.offCommand == .issued && panel.read(0x70) == nil && panel.read(0xBC) == nil)
        try check(panel.displayOn && panel.swapCommand == .sent && panel.read(0x74) == 0x15)
        try check(panel.offCommand == .empty && panel.read(0x74) == nil && !panel.write(0x34, 1))
    }
}
