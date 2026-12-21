import Foundation

enum VPhoneShellCommand {
    static func stopMachine(_ name: String, in library: URL?) -> String {
        var arguments = ["vphone-cli", "vm", "stop"]
        if let library { arguments += ["-l", library.standardizedFileURL.path] }
        if name.hasPrefix("-") { arguments.append("--") }
        arguments.append(name)
        return render(arguments)
    }

    static func render(_ arguments: [String]) -> String {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./=,:+@%"))
        return arguments.map { argument in
            guard !argument.isEmpty, argument.unicodeScalars.allSatisfy({ plain.contains($0) }) else {
                return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
            }
            return argument
        }.joined(separator: " ")
    }
}
