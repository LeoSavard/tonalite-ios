// SPDX-License-Identifier: Apache-2.0
// Part of Tonalité for iPhone: https://github.com/LeoSavard/tonalite-ios
// evidence-check <directory>: checks a Mac's evidence outputs against the references, on any platform.
// Exit status 0 when every case in the catalog passes. dev/check-mac-evidence verifies the signature first.

import Evidence
import Foundation

let arguments = CommandLine.arguments.dropFirst()
guard arguments.count == 1, let path = arguments.first else {
    FileHandle.standardError.write(Data("usage: evidence-check <evidence directory>\n".utf8))
    exit(2)
}
let results = EvidenceCheck.check(directory: URL(fileURLWithPath: path, isDirectory: true))
for result in results {
    print(result)
}
let failed = results.filter { !$0.passed }.count
print(failed == 0 ? "evidence: all \(results.count) cases pass" : "evidence: \(failed) of \(results.count) cases FAIL")
exit(failed == 0 ? 0 : 1)
