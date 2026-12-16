import AppKit
import UniformTypeIdentifiers

let workspace = NSWorkspace.shared
let csv = UTType.commaSeparatedText
let target = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
guard Bundle(url: target)?.bundleIdentifier == "com.melaroo.csvpeek" else { fatalError("Expected CSV Peek.app") }
print("Before", workspace.urlForApplication(toOpen: csv)?.path ?? "none")
workspace.setDefaultApplication(at: target, toOpen: csv) { error in
    DispatchQueue.main.async {
        if let error { print(error.localizedDescription); exit(1) }
        let selected = NSWorkspace.shared.urlForApplication(toOpen: UTType.commaSeparatedText)
        print("After", selected?.path ?? "none")
        exit(selected?.standardizedFileURL == target.standardizedFileURL ? 0 : 1)
    }
}
RunLoop.main.run()
