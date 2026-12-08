// magic-switch — GPL-3.0-or-later. See LICENSE.
//
// TCC attributes a CLI's Bluetooth access to the app that launched it
// (Terminal, iTerm, an IDE...). If that app has no Bluetooth usage string,
// macOS kills msw. So msw re-launches itself once with responsibility
// disclaimed: it becomes its own responsible process, macOS asks *you* about
// "msw" using the usage string embedded in its __info_plist section, and the
// grant does not leak to or from the parent app. Nothing is bypassed: the
// permission prompt still appears and is still yours to answer.

import Darwin
import Foundation

enum Responsibility {
  private static let marker = "MSW_DISCLAIMED"

  /// Returns only in the disclaimed child (or if disclaiming is unavailable).
  /// In the parent, waits for the child and exits with its status.
  static func becomeResponsibleForSelf() {
    guard ProcessInfo.processInfo.environment[marker] == nil else { return }

    typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
    else { return }  // RTLD_DEFAULT; symbol missing → run as-is
    let setDisclaim = unsafeBitCast(sym, to: SetDisclaim.self)

    var attr: posix_spawnattr_t?
    guard posix_spawnattr_init(&attr) == 0 else { return }
    defer { posix_spawnattr_destroy(&attr) }
    guard setDisclaim(&attr, 1) == 0 else { return }

    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    var size = UInt32(path.count)
    guard _NSGetExecutablePath(&path, &size) == 0 else { return }

    let argv = CommandLine.arguments.map { strdup($0) } + [nil]
    defer { argv.forEach { free($0) } }
    var env = ProcessInfo.processInfo.environment
    env[marker] = "1"
    let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { envp.forEach { free($0) } }

    var pid: pid_t = 0
    guard posix_spawn(&pid, path, nil, &attr, argv, envp) == 0 else { return }

    // Ctrl-C reaches the whole foreground group; the parent just waits.
    signal(SIGINT, SIG_IGN)
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    let exited = status & 0x7f == 0
    exit(exited ? (status >> 8) & 0xff : 128 + (status & 0x7f))
  }
}
