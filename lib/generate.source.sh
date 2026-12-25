# Split a Gemtext link into the variables link and descr, which the caller has to provide.
generate::_split_link () {
    local rest="${1#'=>'}"; shift

    # Without the white space in front of it, the link ends at the next one
    rest="${rest#"${rest%%[![:space:]]*}"}"
    link="${rest%%[[:space:]]*}"

    # The remainder is the description, again without the white space in front of it
    rest="${rest#"$link"}"
    descr="${rest#"${rest%%[![:space:]]*}"}"
}

# Generate a HTML or Markdown link from given Gemtext link. The namespaces of the output
# formats have the same names, e.g. md::make_link or html::make_img.
generate::make_link () {
    local -r what="$1"; shift
    local link descr
    generate::_split_link "$1"; shift

    if [[ "$link" =~ $IMAGE_PATTERN ]]; then
        "$what::make_img" "$link" "$descr"
    else
        "$what::make_link" "$link" "$descr"
    fi
}

# Markdown internal href format, we use it also for HTML. The result is in REPLY.
generate::internal_link_id () {
    # Remove all characters but alnum, dashes, and what becomes a dash below
    REPLY=${1//[^A-Za-z0-9\' -]/}
    # Replace uppercase with lowercase
    REPLY=${REPLY,,}
    # Replace ' and space with dashes
    REPLY=${REPLY//[\' ]/-}
}

# Atomically replace a file only if content actually changed, preserving mtime
# for downstream skip logic. Removes the temp file if unchanged.
generate::safe_overwrite () {
    local -r tmp_file="$1"; shift
    local -r dest_file="$1"; shift

    if [[ -f "$dest_file" ]] && diff -q "$tmp_file" "$dest_file" >/dev/null 2>&1; then
        rm "$tmp_file"
    else
        mv "$tmp_file" "$dest_file"
    fi
}

# Tell whether at least one of the given files is newer than the first one. This is also
# the case when only the first one doesn't exist.
generate::is_any_newer () {
    local -r reference="$1"; shift
    local file

    for file in "$@"; do
        if [[ "$file" -nt "$reference" ]]; then
            return 0
        fi
    done
    return 1
}

# Extract the first heading from a .gmi file as a title, with double quotes
# replaced by single quotes for safe embedding in feeds and HTML attributes. The result
# is in REPLY, and it's empty if there is no heading.
generate::extract_title () {
    local -r file="$1"; shift
    local line
    REPLY=''

    while IFS='' read -r line || [[ -n "$line" ]]; do
        if [[ "$line" == '# '* ]]; then
            REPLY=${line#'# '}
            REPLY=${REPLY//\"/\'}
            return
        fi
    done < "$file"
}

# Add another doc (e.g. an image or a video) from Gemtext to an output format. Both are in
# the same argument, so that it can be used with generate::in_parallel.
generate::_add_doc () {
    local -r format="${1%% *}"
    local -r src="${1#* }"; shift
    generate::_dest "$src" "$format"

    mkdir -p "${REPLY%/*}"
    cp "$src" "$REPLY"
}

# Remove a doc from an output format if it isn't present in Gemtext anymore.
generate::_cleanup_doc () {
    local -r doc="$1"; shift
    local -r format="$1"; shift
    local src="${doc/"/$format/"/"/gemtext/"}"
    src="${src/%".$format"/.gmi}"

    if [[ ! -f "$src" ]]; then
        rm "$doc"
    fi
}

# Print a part of a HTML page (header or footer) with its placeholders filled in.
generate::_html_part () {
    local -r file="$1"; shift
    local -r page="$1"; shift
    local -r title="$1"; shift

    # The style sheet and the script are in the top directory, other than most pages
    local top_dir=''
    local rest="${page#/}"
    while [[ "$rest" == */* ]]; do
        top_dir+=../
        rest="${rest#*/}"
    done

    local -r stylesheet="${HTML_CSS_STYLE##*/}"
    local script=''
    if [ -f "${HTML_JS_SCRIPT:-}" ]; then
        script="$top_dir${HTML_JS_SCRIPT##*/}"
    fi

    # This reads the whole file. It always fails, as there is no NUL character at its end.
    IFS='' read -r -d '' REPLY < "$file" || :

    # All in quotes, so that no character has a special meaning
    REPLY=${REPLY//"%%DOMAIN%%"/"$DOMAIN"}
    REPLY=${REPLY//"%%GEMTEXTER%%"/"$GEMTEXTER"}
    REPLY=${REPLY//"%%MARKDOWN_BASE_URI%%"/"$MARKDOWN_BASE_URI"}
    REPLY=${REPLY//"%%CURRENT_PAGE%%"/"$page"}
    REPLY=${REPLY//"%%STYLESHEET%%"/"$top_dir$stylesheet"}
    # For HTML, we can override the style sheet per directory.
    REPLY=${REPLY//"%%STYLESHEET_OVERRIDE%%"/"${stylesheet/.css/-override.css}"}
    REPLY=${REPLY//"%%SCRIPT%%"/"$script"}
    # The title is free text. It comes last, as it may contain another placeholder.
    REPLY=${REPLY//"%%TITLE%%"/"$title"}
    printf '%s' "$REPLY"
}

# Print the HTML page of a Gemtext file.
generate::_html_page () {
    local -r src="$1"; shift
    local -r page="$1"; shift

    generate::extract_title "$src"
    html::encode "${REPLY:-$SUBTITLE}"
    local -r title="$REPLY"

    generate::_html_part "$HTML_HEADER" "$page" "$title"
    html::fromgmi < "$src"
    generate::_html_part "$HTML_FOOTER" "$page" "$title"
}

# Internal helper function for generate::fromgmi
generate::_to_output_format () {
    local -r src="$1"; shift
    local -r current_page="$1"; shift
    local -r format="$1"; shift

    generate::_dest "$src" "$format"
    local -r dest="$REPLY"
    if [[ ! -d "${dest%/*}" ]]; then
        mkdir -p "${dest%/*}"
    fi

    case "$format" in
        html)
            generate::_html_page "$src" "$current_page" > "$dest.tmp"
            ;;
        md)
            md::fromgmi < "$src" > "$dest.tmp"
            ;;
        *)
            log ERROR "Unknown output format '$format'"
            exit 2
            ;;
    esac

    mv "$dest.tmp" "$dest"
}

# Run a function once for each of the given arguments, spread over all CPU cores. Each
# core gets every n-th argument. So there is only one fork per core instead of one per
# argument, and no need to keep track of idle cores. A failure ends the job of its core,
# and the other ones get finished before reporting it.
generate::in_parallel () {
    local -r function="$1"; shift
    local -ri num_cores="$(nproc 2>/dev/null || echo 4)"
    local -i core
    local -a pids=()
    local pid has_failed=no

    for (( core = 1; core <= num_cores && core <= $#; core++ )); do
        generate::_every_nth "$function" "$core" "$num_cores" "$@" &
        pids+=($!)
    done

    for pid in "${pids[@]}"; do
        # Without a PID, wait always succeeds
        wait "$pid" || has_failed=yes
    done

    if [[ "$has_failed" == yes ]]; then
        log ERROR "$function failed, see the messages above"
        return 1
    fi
}

# Run a function for every n-th of the given arguments, beginning with the given one.
generate::_every_nth () {
    local -r function="$1"; shift
    local -ri first="$1"; shift
    local -ri n="$1"; shift
    local -i i

    for (( i = first; i <= $#; i += n )); do
        "$function" "${!i}"
    done
}

# Generate one of the feeds, all of them have the same function in their namespaces. This
# is for generate::in_parallel, as a plain wait for such jobs doesn't notice a failure.
generate::_feed () {
    "$1::generate"
}

# Get the path of the output file for the given file in the Gemtext dir. The result is in
# REPLY. This one runs for every file, and a $(...) starts a process each time.
generate::_dest () {
    local -r src="$1"; shift
    local -r format="$1"; shift

    # With the slashes, as the content dir can be e.g. in a clone of gemtexter
    REPLY="${src/"/gemtext/"/"/$format/"}"
    REPLY="${REPLY/%.gmi/".$format"}"
}

# List all files in the Gemtext dir with the given suffix. If there is a content filter,
# only the ones matching it.
generate::list_sources () {
    local -r suffix="$1"; shift

    # The Git objects can easily outnumber the content. An empty filter matches everything.
    find "$CONTENT_BASE_DIR/gemtext" -name .git -prune -o -type f -name "*$suffix" -print |
        $GREP -- "$CONTENT_FILTER"
}

# Check whether all files of the given format (html, md or template) need a rebuild, as
# something which ends up in each of them has changed since the last generation.
generate::needs_rebuild () {
    local -r format="$1"; shift

    if [[ "$FORCE_REBUILD" == yes || ! -f "$LAST_GENERATION" ]]; then
        return 0
    fi

    # Gemtexter is a part of them, too: Its version is in the footer, and a newer one
    # may generate something else from the same Gemtext.
    local -a dependencies=(
        "$CONFIG_FILE"
        ./gemtexter
        ./lib/generate.source.sh
        "./lib/$format.source.sh"
    )
    if [[ "$format" == html ]]; then
        # Not the style sheet and the script, as the pages only link to them. But the
        # colours of highlighted source code get written into the pages.
        dependencies+=(
            "$HTML_HEADER"
            "$HTML_FOOTER"
            "$HTML_THEME_DIR/theme.conf"
            "$SOURCE_HIGHLIGHT_CSS"
        )
    fi

    if generate::is_any_newer "$LAST_GENERATION" "${dependencies[@]}"; then
        log INFO "The config, theme or Gemtexter changed, rebuilding all $format files"
        return 0
    fi
    return 1
}

# Check if the output of a source .gmi file is fresh, meaning that we can skip it.
generate::_is_fresh () {
    local -r src="$1"; shift
    local -r format="$1"; shift
    generate::_dest "$src" "$format"

    [[ -f "$REPLY" && ! "$src" -nt "$REPLY" ]]
}

# Generate one output format from one Gemtext file. Both are in the same argument, so
# that it can be used with generate::in_parallel.
generate::_page () {
    local -r format="${1%% *}"
    local -r src="${1#* }"; shift
    local -r page=${src#"$CONTENT_BASE_DIR/gemtext"}

    log INFO "Generating $format from $src"
    generate::_to_output_format "$src" "${page%.gmi}" "$format"
}

# Generate all pages which are older than their Gemtext files or need a rebuild.
generate::_pages () {
    local src format
    local -A rebuild=()
    local -a outdated=()
    local -i num_skipped=0

    for format in "$@"; do
        if generate::needs_rebuild "$format"; then
            rebuild[$format]=yes
        fi
    done

    while IFS='' read -r src; do
        for format in "$@"; do
            if [[ -z "${rebuild[$format]:-}" ]] && generate::_is_fresh "$src" "$format"; then
                log VERBOSE "Skipping $format from unchanged $src"
                num_skipped=$(( num_skipped + 1 ))
            else
                outdated+=("$format $src")
            fi
        done
    done < <(generate::list_sources .gmi)

    generate::in_parallel generate::_page "${outdated[@]}"
    log INFO "Generated ${#outdated[@]} files from Gemtext (skipped $num_skipped unchanged)"
}

# Add all files which are not Gemtext to the output formats.
generate::_docs () {
    local src format
    local -a outdated=()
    local -i num_docs=0

    log VERBOSE "Adding other docs to $*"
    while IFS='' read -r src; do
        num_docs=$(( num_docs + 1 ))
        for format in "$@"; do
            # Skip if the output already exists and is newer than the source
            generate::_dest "$src" "$format"
            if [[ ! "$REPLY" -nt "$src" ]]; then
                outdated+=("$format $src")
            fi
        done
    done < <(
        find "$CONTENT_BASE_DIR/gemtext" -name .git -prune -o -type f -print |
            $GREP -E -v '(\.git.*|\.gmi|\.gmi\.tpl|atom.xml|\.tmp)$'
    )

    generate::in_parallel generate::_add_doc "${outdated[@]}"
    log INFO "Added $num_docs other documents to each of $*"
}

# Remove obsolete files from an output format.
# Note: The _config.yml is the config file for GitHub pages (md format).
# Another note: The CNAME file is required by GitHub pages as well for custom domains.
generate::_cleanup () {
    local -r format="$1"; shift
    local doc

    while IFS='' read -r doc; do
        generate::_cleanup_doc "$doc" "$format"
    done < <(
        find "$CONTENT_BASE_DIR/$format" -name .git -prune -o -type f -print |
            $GREP -E -v '(\.git.*|_config.yml|CNAME|.domains|robots.txt|static|\.tmp)$'
    )
}

# Generate the given output formats from all Gemtext files.
generate::fromgmi () {
    local format

    log INFO "Generating $* from Gemtext"

    # Convert Gemtext Atom feed to HTML Atom feed
    atomfeed::convert_to_html

    generate::_pages "$@"
    generate::_docs "$@"
    generate::in_parallel generate::_cleanup "$@"

    for format in "$@"; do
        if [[ "$format" == html ]]; then
            # After the cleanup, as there are no Gemtext files for these
            log INFO "Adding HTML theme files "
            html::theme
        fi
        log INFO "$format can be found in $CONTENT_BASE_DIR/$format now"
    done

    if [ -z "$CONTENT_FILTER" ]; then
        mv "$LAST_GENERATION.tmp" "$LAST_GENERATION"
    else
        # There may be other files which still need the rebuild
        rm -f "$LAST_GENERATION.tmp"
    fi

    log INFO "You may want to commit all changes to version control!"
}

# Only generate draft posts
generate::draft () {
    if [[ -n "$CONTENT_FILTER" && "$CONTENT_FILTER" != DRAFT- ]]; then
        log ERROR "ERROR, you can't set a content filter manually in draft mode"
        exit 2
    fi
    CONTENT_FILTER=DRAFT-
    generate::fromgmi "$@"

    log INFO 'For HTML preview, open in your browser:'
    find "$CONTENT_BASE_DIR/html" -name DRAFT-\*.html
}

generate::test () {
    local text="I can't believe it!"
    generate::internal_link_id "$text"
    assert::equals "$REPLY" 'i-can-t-believe-it'

    generate::test::safe_overwrite
    generate::test::extract_title

    # Test generate::_to_output_format: a heading is free text, so characters special
    # to HTML or to the search and replace of Bash must reach the title literally.
    generate::test::html_title 'Tea & coffee' 'Tea &amp; coffee'
    generate::test::html_title 'Tea | coffee' 'Tea | coffee'
    generate::test::html_title 'C:\new <dir>' 'C:\new &lt;dir&gt;'
    generate::test::html_title 'All about %%DOMAIN%%' 'All about %%DOMAIN%%'
    # Negative: an ordinary heading must not pick up any escaping.
    generate::test::html_title 'Plain title' 'Plain title'

    generate::test::aborted_run
    generate::test::dest
    generate::test::in_parallel
    generate::test::rebuild
    generate::test::docs
}

generate::test::safe_overwrite () {
    local -r tmp_dir=$(mktemp -d)

    # Test generate::safe_overwrite: dest does not exist, tmp should be moved
    echo 'new content' > "$tmp_dir/file.tmp"
    generate::safe_overwrite "$tmp_dir/file.tmp" "$tmp_dir/file"
    assert::equals "$(cat "$tmp_dir/file")" 'new content'
    assert::equals "$(test -f "$tmp_dir/file.tmp" && echo exists || echo gone)" 'gone'

    # Test generate::safe_overwrite: dest exists and is identical, mtime preserved
    local before_mtime=$(stat -c '%Y' "$tmp_dir/file")
    sleep 1
    echo 'new content' > "$tmp_dir/file.tmp"
    generate::safe_overwrite "$tmp_dir/file.tmp" "$tmp_dir/file"
    local after_mtime=$(stat -c '%Y' "$tmp_dir/file")
    assert::equals "$before_mtime" "$after_mtime"
    assert::equals "$(test -f "$tmp_dir/file.tmp" && echo exists || echo gone)" 'gone'

    # Test generate::safe_overwrite: dest exists but differs, content replaced
    echo 'different content' > "$tmp_dir/file.tmp"
    generate::safe_overwrite "$tmp_dir/file.tmp" "$tmp_dir/file"
    assert::equals "$(cat "$tmp_dir/file")" 'different content'
    assert::equals "$(test -f "$tmp_dir/file.tmp" && echo exists || echo gone)" 'gone'

    rm -rf "$tmp_dir"
}

generate::test::extract_title () {
    local -r tmp_dir=$(mktemp -d)

    # Test generate::extract_title: extracts first heading and sanitizes quotes
    echo '# My "Great" Title' > "$tmp_dir/test.gmi"
    echo '## Not this one' >> "$tmp_dir/test.gmi"
    generate::extract_title "$tmp_dir/test.gmi"
    assert::equals "$REPLY" "My 'Great' Title"

    # Test generate::extract_title: file with no heading returns empty
    echo 'Just a paragraph' > "$tmp_dir/noheading.gmi"
    generate::extract_title "$tmp_dir/noheading.gmi"
    assert::equals "$REPLY" ''

    # Test generate::extract_title: the last line has no newline
    printf 'Foo\n# Bar' > "$tmp_dir/test.gmi"
    generate::extract_title "$tmp_dir/test.gmi"
    assert::equals "$REPLY" Bar

    rm -rf "$tmp_dir"
}

# What an aborted run left behind must not end up in the output.
generate::test::aborted_run () {
    local -r tmp_dir=$(mktemp -d)
    local format

    mkdir "$tmp_dir"/{gemtext,html,md}
    echo 'Foo' > "$tmp_dir/gemtext/page.gmi"

    for format in html md; do
        echo 'Left over' > "$tmp_dir/$format/page.$format.tmp"
        generate::_to_output_format "$tmp_dir/gemtext/page.gmi" /page "$format"
        assert::equals "$($GREP -c 'Left over' "$tmp_dir/$format/page.$format")" 0
        assert::equals "$($GREP -c Foo "$tmp_dir/$format/page.$format")" 1
    done

    rm -rf "$tmp_dir"
}

# Generate a HTML page with the given first heading and check the page's title.
generate::test::html_title () {
    local -r heading="$1"; shift
    local -r expected="$1"; shift
    local -r tmp_dir=$(mktemp -d)

    mkdir "$tmp_dir/gemtext"
    echo "# $heading" > "$tmp_dir/gemtext/page.gmi"
    generate::_to_output_format "$tmp_dir/gemtext/page.gmi" /page html
    assert::equals "$($GREP '<title>' "$tmp_dir/html/page.html")" "<title>$expected</title>"

    rm -rf "$tmp_dir"
}

generate::test::dest () {
    generate::_dest /foo/gemtext/bar/baz.gmi html
    assert::equals "$REPLY" /foo/html/bar/baz.html
    generate::_dest /foo/gemtext/bar.png md
    assert::equals "$REPLY" /foo/md/bar.png

    # Negative: neither similar directories nor similar file names must be touched
    generate::_dest /gemtexter/gemtext/gemtext.gmi-foo.txt html
    assert::equals "$REPLY" /gemtexter/html/gemtext.gmi-foo.txt
}

generate::test::in_parallel () {
    # More arguments than cores, so that each of them has several ones to do
    local -a numbers=({1..300})
    assert::equals "$(generate::in_parallel echo "${numbers[@]}" | sort -n)" \
        "$(printf '%s\n' "${numbers[@]}")"

    assert::equals "$(generate::in_parallel echo 'foo  bar')" 'foo  bar'
    assert::equals "$(generate::in_parallel echo)" ''

    # Failures must not get lost, as they would with a simple wait
    assert::equals "$(generate::in_parallel false foo 2>/dev/null || echo failed)" failed
    assert::equals "$(generate::in_parallel true foo || echo failed)" ''
}

# Check that all pages which need it get generated again, but no other ones.
generate::test::rebuild () {
    local -r tmp_dir=$(mktemp -d)
    local -r html=$'bar.html\nfoo.html'
    local -r all=$'bar.html\nbar.md\nfoo.html\nfoo.md'

    generate::test::_make_site "$tmp_dir"
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" "$all"
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" ''

    touch "$tmp_dir/gemtext/foo.gmi"
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" $'foo.html\nfoo.md'

    # The pages only link to the style sheet, so it's enough to copy that one
    echo 'New style' > "$tmp_dir/theme/style.css"
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" ''
    assert::equals "$(cat "$tmp_dir/html/style.css")" 'New style'

    # But these end up in the pages. With a filter, the other pages are still to do.
    touch "$tmp_dir/theme/highlight.css"
    assert::equals "$(generate::test::_regenerated "$tmp_dir" foo)" foo.html
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" "$html"
    touch "$tmp_dir/theme/header"
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" "$html"

    # The hook makes this a change during the run, which only the next one can consider
    printf '%s\n' '#!/bin/sh' "touch '$tmp_dir/gemtexter.conf'; rm \"\$0\"" > "$tmp_dir/hook"
    chmod +x "$tmp_dir/hook"
    generate::test::_regenerated "$tmp_dir" >/dev/null
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" "$all"
    assert::equals "$(generate::test::_regenerated "$tmp_dir")" ''

    rm -rf "$tmp_dir"
}

# Check that the other documents come and go together with the ones in the Gemtext dir.
generate::test::docs () {
    local -r tmp_dir=$(mktemp -d)
    local -r files="$tmp_dir/files"

    generate::test::_make_site "$tmp_dir"
    mkdir "$tmp_dir/gemtext/sub"
    echo Picture > "$tmp_dir/gemtext/sub/a picture.png"
    # There are no originals of these, but they are for the web server
    touch "$tmp_dir/html/robots.txt" "$tmp_dir/md/CNAME"
    touch "$tmp_dir/html/obsolete.html" "$tmp_dir/md/obsolete.png"

    generate::test::_regenerated "$tmp_dir" >/dev/null
    ( cd "$tmp_dir" && find html md -type f ! -name '*.css' ! -name '*.ttf' ) |
        LC_ALL=C sort > "$files"
    assert::equals "$(cat "$files")" 'html/bar.html
html/foo.html
html/robots.txt
html/sub/a picture.png
md/CNAME
md/bar.md
md/foo.md
md/sub/a picture.png'
    assert::equals "$(cat "$tmp_dir/html/sub/a picture.png")" Picture

    echo 'New picture' > "$tmp_dir/gemtext/sub/a picture.png"
    generate::test::_regenerated "$tmp_dir" >/dev/null
    assert::equals "$(cat "$tmp_dir/md/sub/a picture.png")" 'New picture'

    rm -rf "$tmp_dir"
}

# Make a small site with a config and a theme of its own.
generate::test::_make_site () {
    local -r dir="$1"; shift

    mkdir "$dir"/{gemtext,html,md,theme}
    echo '# Foo' > "$dir/gemtext/foo.gmi"
    echo '# Bar' > "$dir/gemtext/bar.gmi"
    touch "$dir"/theme/{header,footer,style.css,highlight.css}

    cat <<THEME > "$dir/theme/theme.conf"
declare -xr HTML_HEADER='$dir/theme/header'
declare -xr HTML_FOOTER='$dir/theme/footer'
declare -xr HTML_CSS_STYLE='$dir/theme/style.css'
declare -xr SOURCE_HIGHLIGHT_CSS='$dir/theme/highlight.css'
THEME
    # All the other settings are the ones of this process, as they are in its environment
    cat <<CONFIG > "$dir/gemtexter.conf"
declare -xr CONTENT_BASE_DIR='$dir'
declare -xr HTML_THEME_DIR='$dir/theme'
declare -xr PRE_GENERATE_HOOK='$dir/hook'
CONFIG
}

# Generate a site and print the names of all pages which got generated again.
generate::test::_regenerated () {
    local -r dir="$1"; shift
    local page

    CONFIG_FILE_PATH="$dir/gemtexter.conf" "$0" --generate "$@" >/dev/null 2>&1
    $GREP -rL --include='*.html' --include='*.md' 'As before' "$dir"/{html,md} |
        $SED 's|.*/||' | sort

    # This is still there after the next run, unless the page gets generated again
    for page in html/{foo,bar}.html md/{foo,bar}.md; do
        echo 'As before' > "$dir/$page"
    done
}
