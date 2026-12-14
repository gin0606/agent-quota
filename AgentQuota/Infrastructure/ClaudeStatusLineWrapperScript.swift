import Foundation

/// Generates the standalone `/bin/sh` + `/usr/bin/jq` wrapper script for Claude Code's `statusLine`.
nonisolated enum ClaudeStatusLineWrapperScript {
    nonisolated struct Configuration: Sendable {
        let jqPath: String
        let supportDirectoryPath: String
        let stateFilePath: String
        let cacheFilePath: String
        let wrapperCommand: String
        let wrapperScriptPath: String
    }

    private static let cacheFilter = [
        #"def valid_window: type == "object" and (.used_percentage | type == "number");"#,
        #"if (type == "object") and (.rate_limits | type == "object")"#,
        #"and ((.rate_limits.five_hour | valid_window) or (.rate_limits.seven_day | valid_window))"#,
        #"then {schema_version: 1, recorded_at: (now | todateiso8601), rate_limits: .rate_limits}"#,
        #"else halt_error(1) end"#,
    ]
    .joined(separator: " ")

    private static let previousCommandFilter = [
        #"if (type == "object") and (.previous_status_line | type == "object")"#,
        #"and (.previous_status_line.command | type == "string")"#,
        #"then .previous_status_line.command else "" end"#,
    ]
    .joined(separator: " ")

    static func render(_ configuration: Configuration) -> String {
        [renderHeader(configuration), renderCaptureAndCache(), renderForwarding()].joined(separator: "\n") + "\n"
    }

    private static func renderHeader(_ configuration: Configuration) -> String {
        let quotedJQ = ClaudeStatusLineInstaller.posixSingleQuoted(configuration.jqPath)
        let quotedSupportDir = ClaudeStatusLineInstaller.posixSingleQuoted(configuration.supportDirectoryPath)
        let quotedStateFile = ClaudeStatusLineInstaller.posixSingleQuoted(configuration.stateFilePath)
        let quotedCacheFile = ClaudeStatusLineInstaller.posixSingleQuoted(configuration.cacheFilePath)
        let quotedSelfCmd = ClaudeStatusLineInstaller.posixSingleQuoted(configuration.wrapperCommand)
        let quotedSelfPath = ClaudeStatusLineInstaller.posixSingleQuoted(configuration.wrapperScriptPath)

        return """
            #!/bin/sh
            set -u

            JQ=\(quotedJQ)
            SUPPORT_DIR=\(quotedSupportDir)
            STATE_FILE=\(quotedStateFile)
            CACHE_FILE=\(quotedCacheFile)
            SELF_CMD=\(quotedSelfCmd)
            SELF_PATH=\(quotedSelfPath)
            """
    }

    private static func renderCaptureAndCache() -> String {
        """
        tmp_in=""
        tmp_cache=""
        cleanup() {
            [ -n "$tmp_in" ] && rm -f -- "$tmp_in" 2>/dev/null || true
            [ -n "$tmp_cache" ] && rm -f -- "$tmp_cache" 2>/dev/null || true
        }
        trap cleanup EXIT
        trap 'exit 129' HUP
        trap 'exit 130' INT
        trap 'exit 143' TERM

        tmp_base="${TMPDIR:-/tmp}"
        tmp_base="${tmp_base%/}"
        [ -z "$tmp_base" ] && tmp_base="/"
        tmp_in=$(mktemp "$tmp_base/agent-quota-statusline.XXXXXX" 2>/dev/null) || tmp_in=""
        if [ -z "$tmp_in" ] && [ "$tmp_base" != "/tmp" ]; then
            tmp_in=$(mktemp "/tmp/agent-quota-statusline.XXXXXX" 2>/dev/null) || tmp_in=""
        fi
        if [ -n "$tmp_in" ]; then
            cat > "$tmp_in" 2>/dev/null || true
        fi

        if [ -n "$tmp_in" ] && [ -x "$JQ" ]; then
            tmp_cache=$(mktemp "$SUPPORT_DIR/.claude-rate-limits.XXXXXX" 2>/dev/null) || tmp_cache=""
            if [ -n "$tmp_cache" ]; then
                if "$JQ" -e -c '\(cacheFilter)' "$tmp_in" > "$tmp_cache" 2>/dev/null \\
                    && [ -s "$tmp_cache" ] \\
                    && chmod 600 "$tmp_cache" 2>/dev/null \\
                    && mv -f -- "$tmp_cache" "$CACHE_FILE" 2>/dev/null; then
                    tmp_cache=""
                fi
            fi
        fi
        """
    }

    private static func renderForwarding() -> String {
        """
        prev_cmd=""
        if [ -r "$STATE_FILE" ] && [ -x "$JQ" ]; then
            prev_cmd=$("$JQ" -r '\(previousCommandFilter)' "$STATE_FILE" 2>/dev/null) || prev_cmd=""
        fi

        if [ -z "${AGENT_QUOTA_STATUSLINE_ACTIVE:-}" ] \\
            && [ -n "$prev_cmd" ] \\
            && [ "$prev_cmd" != "$SELF_CMD" ] \\
            && [ "$prev_cmd" != "$SELF_PATH" ]; then
            [ -n "$tmp_cache" ] && rm -f -- "$tmp_cache" 2>/dev/null || true
            tmp_cache=""
            if [ -n "$tmp_in" ]; then
                exec 0<"$tmp_in"
                rm -f -- "$tmp_in" 2>/dev/null || true
                tmp_in=""
            fi
            AGENT_QUOTA_STATUSLINE_ACTIVE=1 exec /bin/sh -c "$prev_cmd"
        fi

        exit 0
        """
    }
}
