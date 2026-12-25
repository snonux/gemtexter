# Log one or more messages.
log () {
    local -r level="$1"; shift

    # Decide this before starting any process. Most messages are VERBOSE ones, about each
    # single file, and usually nobody wants to see them.
    if log::_is_quiet "$level"; then
        return
    fi

    printf '%s\n' "$@" | log::_pipe "$level" $$
}

# Log a stream through a pipe.
log::pipe () {
    log::_pipe "$1" $$
}

# Tell whether messages of the given level are not wanted.
log::_is_quiet () {
    [[ "$1" == VERBOSE && -z "$LOG_VERBOSE" ]]
}

# Internal log implementation.
log::_pipe () {
    local -r level="$1"; shift
    local -r pid="$1"; shift

    if log::_is_quiet "$level"; then
        # Drain stdin instead of returning right away. If we exit without
        # reading, the writer side of the pipe (see log::pipe) can get SIGPIPE, and
        # under 'set -e -o pipefail' that aborts the whole run with exit 141.
        cat >/dev/null
        return
    fi

    local -r callee=${FUNCNAME[2]}
    local stamp line
    # The same as from $DATE +%Y%m%d-%H%M%S, but built into Bash
    printf -v stamp '%(%Y%m%d-%H%M%S)T' -1

    while read -r line; do
        echo "$level|$stamp|$pid|$callee|$line" >&2
    done

    if [ "$level" = PANIC ]; then
        exit 2
    fi
}

log::test () {
    local -r stamp='[0-9]{8}-[0-9]{6}'

    assert::matches 'A message' "$(log INFO Hello 2>&1)" \
        "^INFO\|$stamp\|$$\|log::test\|Hello$"
    assert::matches 'A stream' "$(echo Hello | log::pipe WARN 2>&1)" \
        "^WARN\|$stamp\|$$\|log::test\|Hello$"
    # Each line has to begin with the level, no matter where it comes from
    assert::equals "$(log ERROR $'foo\nbar' baz 2>&1 | $GREP -c '^ERROR|')" 3
    # The time must be the local one
    assert::contains "$($DATE +%Y%m%d; $DATE --date '1 minute ago' +%Y%m%d)" \
        "$(log INFO Hello 2>&1 | cut -d'|' -f2 | cut -d- -f1)"

    # Verbose messages are only for those who want them
    assert::equals "$(LOG_VERBOSE=''; log VERBOSE Hello 2>&1)" ''
    assert::matches 'A verbose message' "$(LOG_VERBOSE=yes; log VERBOSE Hello 2>&1)" Hello
    # Too much for the buffer of a pipe, so whoever writes it notices if nobody reads it
    assert::equals "$(LOG_VERBOSE=''; seq 100000 | log::pipe VERBOSE 2>&1; echo $?)" 0

    assert::equals "$(log PANIC Hello 2>/dev/null || echo failed)" failed
}
