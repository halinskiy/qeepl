import Darwin

// Loads the launchd job of the pty keeper and is gone: `<label> <program> <arguments…>`.
//
// A job belongs to the app that loaded it, and the Dock ends an app together
// with its jobs. Qeepl opens this background app through Launch Services, so
// the job is not Qeepl's, and quitting Qeepl from the Dock leaves the
// terminals running.

let args = Array(CommandLine.arguments.dropFirst())
guard args.count >= 2 else {
    fputs("usage: KeeperStarter <label> <program> [arguments]\n", stderr)
    exit(2)
}
let command = ["/bin/launchctl", "submit", "-l", args[0], "--"] + args.dropFirst()
var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
execv("/bin/launchctl", &argv)
perror("launchctl")
exit(1)
