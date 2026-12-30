import Darwin

guard CommandLine.arguments.count == 3 else {
    fputs("Usage: swift scripts/development/install-app.swift <staged app> <destination app>\n", stderr)
    exit(EXIT_FAILURE)
}

let stagedApp = CommandLine.arguments[1]
let destination = CommandLine.arguments[2]

// Publish the staged bundle in one rename. On reinstall, move the old bundle
// back to the staging directory for the caller to clean up.
if renamex_np(stagedApp, destination, UInt32(RENAME_EXCL)) != 0 {
    guard errno == EEXIST, renamex_np(stagedApp, destination, UInt32(RENAME_SWAP)) == 0 else {
        perror(destination)
        exit(EXIT_FAILURE)
    }
}
