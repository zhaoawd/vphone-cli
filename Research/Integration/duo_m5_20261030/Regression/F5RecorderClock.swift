import Foundation

let output = FileHandle.standardOutput
output.write(Data("ready\n".utf8))
while readLine() != nil {
    let stamp = DispatchTime.now().uptimeNanoseconds
    output.write(Data("\(stamp)\n".utf8))
}
