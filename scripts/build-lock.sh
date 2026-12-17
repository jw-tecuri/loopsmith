# Sourced by build-app.sh and package-release.sh after changing to the repository root.
acquire_build_lock() {
  mkdir -p dist
  # Keep the inode in place so every caller locks the same file. flock locks the inherited open
  # descriptor; the kernel releases it when the last descriptor closes, even after a signal.
  exec 9>>"$PWD/dist/.artifact.lock"
  /usr/bin/swift -e '
    import Darwin
    for _ in 0..<600 {
        if flock(9, LOCK_EX | LOCK_NB) == 0 { exit(0) }
        if errno != EWOULDBLOCK && errno != EINTR { perror("Build/package lock"); exit(1) }
        usleep(100_000)
    }
    fputs("Timed out waiting for the build/package lock.\n", stderr)
    exit(1)
  '
}
