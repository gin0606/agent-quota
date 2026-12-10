import Darwin

/// Stops a child process together with anything it spawned.
///
/// `Process` starts each child as the leader of its own process group, so signalling the group also
/// reaches grandchildren that would otherwise keep running. Processes that moved to another group or
/// session (for example daemons that call `setsid`) are out of reach.
nonisolated enum ProcessTermination {
    static let defaultGracePeriod: Duration = .milliseconds(500)
    private static let pollInterval: Duration = .milliseconds(20)

    /// Sends `SIGTERM` to the process group, waits up to `gracePeriod` for the group to disappear,
    /// and sends `SIGKILL` to whatever is left of it.
    ///
    /// The group is checked directly rather than through the child's exit or closed output, because a
    /// member that redirected its output and ignores `SIGTERM` outlives both.
    static func terminate(processGroup leader: pid_t, gracePeriod: Duration = defaultGracePeriod) async {
        guard groupExists(leader) else { return }
        kill(-leader, SIGTERM)

        let deadline = ContinuousClock.now + gracePeriod
        while ContinuousClock.now < deadline {
            guard groupExists(leader) else { return }
            // Keep waiting even if the caller was cancelled; leaving the group running is worse.
            try? await Task.sleep(for: pollInterval)
        }
        if groupExists(leader) {
            kill(-leader, SIGKILL)
        }
    }

    /// A process group ID is not reused while any member is alive, so a group found here is still the
    /// child's.
    private static func groupExists(_ leader: pid_t) -> Bool {
        kill(-leader, 0) == 0 || errno == EPERM
    }
}
