// Mac only (Vision). Reads the PB1 pairing QR (packages/protocol/PAIRING.md section 1) from a screenshot of the
// gateway's pairing screen, as the iPhone's camera would, for unattended device runs (lk1-pairing-qa-run.sh).
//
//   qr-decode IMAGE.png   prints the first QR payload that starts with "SCPB:" and exits 0; exits 1 when there is none,
//                         2 on a usage or read error. Prints nothing else: the text is bootstrap material (it holds the
//                         pairing PSK) and goes only into the caller's shell variable.
//
// Build: xcrun swiftc -O scripts/mac/qr-decode.swift -o <dir>/qr-decode
import Foundation
import Vision

let args = CommandLine.arguments
guard args.count == 2 else {
    FileHandle.standardError.write(Data("usage: qr-decode IMAGE.png\n".utf8))
    exit(2)
}
// Vision's model runtime writes its own diagnostics to stdout and stderr (seen on an Intel Mac: "E5RT encountered an
// STL exception…", no newline), which would end up in the caller's variable in front of the QR text. Keep copies of
// both, point the real descriptors at /dev/null while Vision runs, and write only our own output to the copies.
let out = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
let err = FileHandle(fileDescriptor: dup(STDERR_FILENO), closeOnDealloc: true)
let devNull = open("/dev/null", O_WRONLY)
dup2(devNull, STDOUT_FILENO)
dup2(devNull, STDERR_FILENO)

let request = VNDetectBarcodesRequest()
request.symbologies = [.qr]
do {
    try VNImageRequestHandler(url: URL(fileURLWithPath: args[1]), options: [:]).perform([request])
} catch {
    err.write(Data("qr-decode: the image could not be read\n".utf8))
    exit(2)
}
for observation in request.results ?? [] {
    if let text = observation.payloadStringValue, text.hasPrefix("SCPB:") {
        out.write(Data((text + "\n").utf8))
        exit(0)
    }
}
exit(1)
