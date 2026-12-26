import Foundation

// Compiled G14P entry functions from our own Triangle.metal using metal-tt.
// Each expected color is for a non-opaque RGBA input of (1/4, 1/2, 3/4, 1/2).
let fragmentCases: [(Data, Data, SIMD4<Float>)] = [
    (uvVertex, Data(base64Encoded: "SADCACEBQIAxgUAAAGIPACAAAAA4ABqBwAICABqFwgICABqJxAICABqNxgICAEgMAAAJAQAE8PyAA4gA")!,
     [0.125, 0.25, 0.375, 0.25]),
    (uvVertex, Data(base64Encoded: "SADCACEBQIAxgUAAAGIPACAAAAA4ABqBwAIBABqFwgICABqJxIICAEgMAAAJAQAE8PyAA4gA")!,
     [0.0625, 0.25, 0.5625, 0.5]),
    (uvVertex, Data(base64Encoded: "SADCACEBQIAxgUAAAGIPACAAAAA4ABqJxAICADoBwAICCDoFwgICEDoNxgICIEgMAAAJAQAE8PyAA4gA")!,
     [0.25, 0.5, 0.375, 0.75]),
    (colorVertex, Data(base64Encoded: "IYEAAABAEAAagcCCAQAahcKCAQAaicSCAQAajcaCAQBIAMIASAwAAAkBAATw/IADiAA=")!,
     [0.09375, 0.1875, 0.28125, 0.1875]),
    (colorVertex, Data(base64Encoded: "IYEAAABAEAAagYYCLAAahYYiLAAaiUZCLABIAMIASAwAAAkBAATw/AADiAA=")!,
     [0.125, 0.25, 0.375, 0.5]),
    (uvVertex, Data(base64Encoded: "SADCACEBQIAxiUAAAGIPACAAAAA4AH4ByAqAAH4FxgqAAH4NygqAAEgMAAAJAQAE8PyAA4gA")!,
     [0.75, 0.5, 0.25, 0.5]),
    (colorVertex, Data(base64Encoded: "IYEAAABAEADajcYCAAHagcACAAHahcICAAHaicQCAAEagcACAgAahcICAgAaicQCAgAajcYCAgBIAMIASAwAAAkBAATw/IADiAA=")!,
     [0.25, 0.5, 0.5, 0.5]),
]

func testFragmentMath() throws {
    for (vertex, fragment, expected) in fragmentCases {
        let shader = try VPhoneAGXRenderProgram(vertex: vertex, fragment: fragment)
        guard let color = shader.color else { throw TestFailure("Missing color expression") }
        var values = Array(repeating: Float.zero, count: color.expressions.count)
        try check(color.evaluate([0.25, 0.5, 0.75, 0.5], scratch: &values) == expected)
        var next = 0
        let fetched = try VPhoneAGXRenderProgram(vertex: vertex) { offset, length in
            try check(offset == next && length > 0 && length <= fragment.count - offset)
            next += length
            return fragment[offset ..< next]
        }
        try check(fetched == shader && next == fragment.count)
        for end in 0 ..< fragment.count {
            try rejects { _ = try VPhoneAGXRenderProgram(vertex: vertex, fragment: fragment.prefix(end)) }
        }
        try rejects { _ = try VPhoneAGXRenderProgram(vertex: vertex, fragment: fragment + Data([0x88, 0])) }
    }
    let fade = fragmentCases[0].1
    // Reject undefined sources, unsupported modifiers, unknown opcodes,
    // and texture results unrelated to the registers read by the ALU.
    for (index, value): (Int, UInt8) in [(24, 0xD0), (25, 0x06), (22, 0x9A), (9, 0x89), (20, 0x88)] {
        var broken = fade
        broken[index] = value
        try rejects { _ = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: broken) }
    }
    let repeated = Data((0 ..< 17).flatMap { _ in fade[22 ..< 28] })
    let long = Data(fade.prefix(22)) + repeated + Data(fade.suffix(14))
    try rejects { _ = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: long) }
    let large = Data(fade.prefix(22)) + Data([0x62, 0x01, 0, 0, 0x80, 0x7F]) + Data(fade.suffix(14))
    try rejects { _ = try VPhoneAGXRenderProgram(vertex: uvVertex, fragment: large) }
}
