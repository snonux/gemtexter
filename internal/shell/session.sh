# Bash side of gotexter: loads the configuration and evaluates templates.
#
# The configuration files and the templates contain arbitrary Bash code, so only
# Bash itself can evaluate them. gotexter starts this script once per run. It
# mirrors the initialisation of ./gemtexter, so that templates find the very same
# variables and functions (the library gets appended to this file) in both.
#
# File descriptor 3 receives requests, 4 is for the replies. All fields are
# terminated by NUL bytes.

if [ "${BASH_VERSINFO[0]}" -lt 5 ]; then
    echo 'ERROR, "bash" must be at least at major version 5!' >&2
    exit 2
fi

declare -r ARG="$1"; shift
declare CONTENT_FILTER="$1"; shift
declare -r VERSION="$1"; shift
declare -r VERSION_DESCR="$1"; shift
declare -r GEMTEXTER="Gemtexter $VERSION-$VERSION_DESCR"
declare -r DATE_FORMAT='--iso-8601=seconds'
declare DATE=date
declare SED=sed
declare GREP=grep
declare XMLLINT=''
declare SOURCE_HIGHLIGHT=''
command -v gdate &>/dev/null && DATE=gdate
command -v gsed &>/dev/null && SED=gsed
command -v ggrep &>/dev/null && GREP=ggrep
readonly DATE
readonly SED
readonly GREP

# Optional variables, set them to make 'set -u' work
for name in CONFIG_FILE_PATH GIT_COMMIT_MESSAGE LOG_VERBOSE PRE_GENERATE_HOOK \
            POST_PUBLISH_HOOK MASTODON_URI MARKDOWN_BASE_URI \
            SOURCE_HIGHLIGHT_CSS FORCE_REBUILD; do
    [ -z "${!name:-}" ] && declare "$name="
done

set -euf -o pipefail

if [[ -n "$CONFIG_FILE_PATH" ]]; then
    ACTIVE_CONFIG_FILE="$CONFIG_FILE_PATH"
elif [[ -f ~/.config/gemtexter.conf ]]; then
    ACTIVE_CONFIG_FILE=~/.config/gemtexter.conf
else
    ACTIVE_CONFIG_FILE=./gemtexter.conf
fi
readonly ACTIVE_CONFIG_FILE
source "$ACTIVE_CONFIG_FILE"

if [ -f "$HTML_THEME_DIR/theme.conf" ]; then
    source "$HTML_THEME_DIR/theme.conf"
fi

command -v xmllint &>/dev/null && export XMLLINT=xmllint
command -v source-highlight &>/dev/null && export SOURCE_HIGHLIGHT=source-highlight

# Tell gotexter about the variables it knows (only the ones which are set), and
# about the environment, which is for the commands and hooks started by it. An
# empty field terminates each of both lists.
gotexter::send_config () {
    local name
    for name in "$@"; do
        if [[ -v "$name" ]]; then
            printf '%s=%s\0' "$name" "${!name}"
        fi
    done
    printf '\0'
    env -0
    printf '\0'
}

# Templates rely on the GNU versions of these commands
gotexter::check_tools () {
    local tool
    for tool in "$DATE" "$SED" "$GREP"; do
        if ! "$tool" --version | grep -q GNU; then
            log ERROR "ERROR, \"$tool\" command is not the GNU version, please install!"
            return 2
        fi
    done
}

# Evaluate one template into a .tmp file next to it. Done in a sub-shell, so that
# templates can't affect each other.
gotexter::template () (
    set -e
    export CURRENT_TPL="$1"
    export CURRENT_GMI="$2"
    cd "$(dirname "$CURRENT_TPL")"
    template::_generate < "$(basename "$CURRENT_TPL")" > "$CURRENT_GMI.tmp"
)

# Serve template requests until gotexter closes the pipe. The exit status is the
# reply. Errexit is off here, but gotexter::template switches it on again.
gotexter::serve () {
    local tpl
    local dest
    local checked=no

    set +e
    while IFS= read -r -d '' -u 3 tpl && IFS= read -r -d '' -u 3 dest; do
        if [[ "$checked" == no ]]; then
            gotexter::check_tools || exit 2
            checked=yes
        fi
        gotexter::template "$tpl" "$dest" 3<&- 4>&-
        printf '%s\0' "$?" >&4
    done
    exit 0
}

