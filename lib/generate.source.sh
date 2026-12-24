# Generate a HTML or Markdown link from given Gemtext link.
generate::make_link () {
    local -r what="$1"; shift
    local -r line="${1/=> }"; shift
    local link=''
    local descr=''

    while read -r token; do
        if [ -z "$link" ]; then
            link="$token"
        elif [ -z "$descr" ]; then
            descr="$token"
        else
            descr="$descr $token"
        fi
    done < <(echo "$line" | tr ' ' '\n')

    if $GREP -E -q "$IMAGE_PATTERN" <<< "$link"; then
        if [[ "$what" == md ]]; then
            md::make_img "$link" "$descr"
        else
            html::make_img "$link" "$(html::encode "$descr")"
        fi
        return
    fi

    if [[ "$what" == md ]]; then
        md::make_link "$link" "$descr"
    else
        html::make_link "$link" "$(html::encode "$descr")"
    fi
}

# Set to yes as soon as any background job fails
declare GENERATE_FAILED=no

# Wait for background jobs and remember when one of them fails, as a plain wait
# ignores that. Doesn't return the failure, as calling a function in a condition
# would disable errexit inside of it.
generate::wait_for () {
    local pid
    for pid in "$@"; do
        if ! wait "$pid"; then
            GENERATE_FAILED=yes
        fi
    done
}

# To be called at the very end, so that e.g. --publish doesn't go on.
generate::exit_if_failed () {
    if [[ "$GENERATE_FAILED" == yes ]]; then
        log ERROR 'Not everything could be generated, see above'
        exit 2
    fi
}

# Markdown internal href format, we use it also for HTML
generate::internal_link_id () {
    local -r text="$1"; shift
    # Replace uppercase with lowercase
    # Replace ' and space with dashes
    # Remove all other characters but alnum
    tr '[:upper:]' '[:lower:]' <<< "$text" | tr "' " '-' | tr -cd 'A-Za-z0-9-'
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

# Extract the first heading from a .gmi file as a title, with double quotes
# replaced by single quotes for safe embedding in feeds and HTML attributes.
generate::extract_title () {
    local -r file="$1"; shift
    $SED -n '/^# / { s/# //; p; q; }' "$file" | tr '"' "'"
}

# Path of the output file for a given file of the gemtext directory. Only looks
# at the path below of the content directory, as the content directory itself may
# contain anything, e.g. 'gemtext', 'md' or '.gmi'.
generate::output_path () {
    local -r src="$1"; shift
    local -r format="$1"; shift
    local dest="$CONTENT_BASE_DIR/$format${src#"$CONTENT_BASE_DIR/gemtext"}"

    if [[ "$dest" == *.gmi ]]; then
        dest="${dest%.gmi}.$format"
    fi
    echo "$dest"
}

# Add other docs (e.g. images, videos) from Gemtext to output format.
# Skips copying if the output file already exists and is newer than the source.
generate::fromgmi_add_docs () {
    local -r src="$1"; shift
    local -r format="$1"; shift
    local -r dest="$(generate::output_path "$src" "$format")"
    local -r dest_dir=$(dirname "$dest")

    # Skip if output already exists and is newer than source
    if [[ -f "$dest" ]] && [[ "$dest" -nt "$src" ]]; then
        return
    fi

    if [[ ! -d "$dest_dir" ]]; then
        mkdir -p "$dest_dir"
    fi
    # An interrupted copy would be newer than the source, so never be repaired
    cp "$src" "$dest.tmp"
    mv "$dest.tmp" "$dest"
}

# Remove docs from output format which aren't present in Gemtext anymore. The
# source is either a .gmi file, or the very same file (e.g. an image, but also a
# .md or .html file).
generate::fromgmi_cleanup_docs () {
    local -r src="$1"; shift
    local -r format="$1"; shift
    local -r gemtext="$CONTENT_BASE_DIR/gemtext${src#"$CONTENT_BASE_DIR/$format"}"

    if [[ ! -f "$gemtext" ]] &&
        [[ "$gemtext" != *."$format" || ! -f "${gemtext%."$format"}.gmi" ]]; then
        rm "$src"
    fi
}

# Internal helper function for generate::fromgmi
generate::_to_output_format () {
    local -r src="$1"; shift
    local -r current_page="$1"; shift
    local -r format="$1"; shift

    local -r dest="$(generate::output_path "$src" "$format")"
    local -r dest_dir=$(dirname "$dest")

    local title=$(generate::extract_title "$src")
    if [[ -z "$title" ]]; then
        title="$SUBTITLE"
    fi

    if [[ ! -d "$dest_dir" ]]; then
        mkdir -p "$dest_dir"
    fi

    if [[ "$format" == html ]]; then
        # For HTML, we can override the style sheet per directory.
        local stylesheet="$(basename "$HTML_CSS_STYLE")"
        local stylesheet_override="${stylesheet/.css/-override.css}"
        local script=''
        if [ -f "${HTML_JS_SCRIPT:-}" ]; then
            script="$(basename "$HTML_JS_SCRIPT")"
        fi
        # One ../ per sub-directory
        local sub_path="${dest#"$CONTENT_BASE_DIR/html/"}"
        while [[ "$sub_path" == */* ]]; do
            sub_path="${sub_path#*/}"
            stylesheet="../$stylesheet"
            if [ -n "$script" ]; then
                script="../$script"
            fi
        done

        # Only expand the placeholders of the header and the footer, the content
        # may legitimately contain them as text.
        local -ra page=("$title" "$current_page" "$stylesheet" "$stylesheet_override" "$script")
        {
            html::expand_placeholders "${page[@]}" < "$HTML_HEADER"
            html::fromgmi < "$src"
            html::expand_placeholders "${page[@]}" < "$HTML_FOOTER"
        } > "$dest.tmp"

    elif [[ "$format" == md ]]; then
        # Don't append, there may be a left over .tmp file of an aborted run.
        md::fromgmi < "$src" > "$dest.tmp"

    else
        log ERROR "Unknown output format '$format'"
        exit 2
    fi

    mv "$dest.tmp" "$dest"
}

# Check if any global dependency (header, footer, CSS, config) has changed
# since the last generation. Sets _force_rebuild=yes if so.
generate::_check_global_deps () {
    local -r sentinel="$CONTENT_BASE_DIR/.gemtexter.lastgen"

    if [[ "$FORCE_REBUILD" == yes ]]; then
        _force_rebuild=yes
        return
    fi

    if [[ ! -f "$sentinel" ]]; then
        _force_rebuild=yes
        return
    fi

    local dep
    for dep in "$HTML_HEADER" "$HTML_FOOTER" "$HTML_CSS_STYLE" "${HTML_JS_SCRIPT:-}" \
               "$SOURCE_HIGHLIGHT_CSS" "$HTML_THEME_DIR/theme.conf" "$ACTIVE_CONFIG_FILE"; do
        if [[ -f "$dep" ]] && [[ "$dep" -nt "$sentinel" ]]; then
            log INFO "Global dependency $dep changed, forcing full rebuild"
            _force_rebuild=yes
            return
        fi
    done

    _force_rebuild=no
}

# Check if a source .gmi file is fresh (all outputs newer than source).
# Returns 0 (true) if all outputs exist and are newer, meaning we can skip.
generate::_is_fresh () {
    local -r src="$1"; shift

    if [[ "$_force_rebuild" == yes ]]; then
        return 1
    fi

    local format dest
    for format in "$@"; do
        dest="$(generate::output_path "$src" "$format")"
        if [[ ! -f "$dest" ]] || [[ "$src" -nt "$dest" ]]; then
            return 1
        fi
    done

    return 0
}

# Generate a given output format from a Gemtext file.
generate::fromgmi () {
    local -i num_gmi_files=0
    local -i num_skipped_files=0
    local -i num_doc_files=0
    local current_page
    local _force_rebuild=no
    local -a pids=()
    local -r sentinel="$CONTENT_BASE_DIR/.gemtexter.lastgen"

    # Take the time now, so that changes made while generating aren't missed
    touch "$sentinel.tmp"

    # Cap concurrent jobs to the number of CPU cores
    local -r max_jobs=$(( $(nproc 2>/dev/null || echo 4) ))

    log INFO "Generating $* from Gemtext"

    # Check if global deps changed (header, footer, CSS, config)
    generate::_check_global_deps

    # Convert Gemtext Atom feed to HTML Atom feed
    atomfeed::convert_to_html

    # Add content
    while read -r src; do
        if test -n "$CONTENT_FILTER" && ! $GREP -q "$CONTENT_FILTER" <<< "$src"; then
            continue
        fi

        # Skip files where all outputs are newer than the source
        if generate::_is_fresh "$src" "$@"; then
            log VERBOSE "Skipping unchanged $src"
            num_skipped_files=$(( num_skipped_files + 1 ))
            continue
        fi

        current_page="${src#"$CONTENT_BASE_DIR/gemtext"}"
        current_page="${current_page%.gmi}"
        num_gmi_files=$(( num_gmi_files + 1 ))
        log INFO "Generating output formats from $src"
        for format in "$@"; do
            # Throttle: wait for a job slot before spawning
            # (failures are handled by generate::wait_for below)
            while (( $(jobs -rp | wc -l) >= max_jobs )); do
                wait -n || true
            done
            generate::_to_output_format "$src" "$current_page" "$format" &
            pids+=($!)
        done
    done < <(find "$CONTENT_BASE_DIR/gemtext" -type f -name \*.gmi)

    generate::wait_for "${pids[@]}"
    log INFO "Converted $num_gmi_files Gemtext files (skipped $num_skipped_files unchanged)"

    # Add non-.gmi files to html dir. The filters below work on the path relative
    # to the content, as the latter could be in a directory named e.g. foo.github.io.
    log VERBOSE "Adding other docs to $*"

    local -a docs=()
    mapfile -t docs < <(find "$CONTENT_BASE_DIR/gemtext" -type f -printf '%P\n' |
        $GREP -E -v '(\.git.*|\.gmi|\.gmi\.tpl|atom.xml|\.tmp)$')
    num_doc_files=${#docs[@]}
    pids=()
    for format in "$@"; do
        for src in "${docs[@]}"; do
            generate::fromgmi_add_docs "$CONTENT_BASE_DIR/gemtext/$src" "$format"
        done &
        pids+=($!)
    done
    generate::wait_for "${pids[@]}"

    log INFO "Added $num_doc_files other documents to each of $*"

    # Remove obsolete files from ./html/.
    # Note: The _config.yml is the config file for GitHub pages (md format).
    # Anoter note: The CNAME file is required by GitHub pages as well for custom domains.
    pids=()
    for format in "$@"; do
        while read -r src; do
            generate::fromgmi_cleanup_docs "$CONTENT_BASE_DIR/$format/$src" "$format"
        done < <(find "$CONTENT_BASE_DIR/$format" -type f -printf '%P\n' |
            $GREP -E -v '(\.git.*|_config.yml|CNAME|.domains|robots.txt|static|\.tmp)$') &
        pids+=($!)
    done
    generate::wait_for "${pids[@]}"

    # Add extra content
    for format in "$@"; do
        if [[ "$format" == html ]]; then
            log INFO "Adding HTML theme files "
            html::theme &
            generate::wait_for $!
        fi
    done

    for format in "$@"; do
        log INFO "$format can be found in $CONTENT_BASE_DIR/$format now"
    done

    # Update sentinel file so next run can detect global dep changes. But these
    # are still pending for the pages which were filtered out or failed.
    if [[ -z "$CONTENT_FILTER" && "$GENERATE_FAILED" == no ]]; then
        mv "$sentinel.tmp" "$sentinel"
    else
        rm "$sentinel.tmp"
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
    assert::equals "$(generate::internal_link_id "$text")" 'i-can-t-believe-it'

    assert::equals "$(generate::output_path "$CONTENT_BASE_DIR/gemtext/a/gemtext.gmi" html)" \
        "$CONTENT_BASE_DIR/html/a/gemtext.html"
    assert::equals "$(generate::output_path "$CONTENT_BASE_DIR/gemtext/a.gmi.png" md)" \
        "$CONTENT_BASE_DIR/md/a.gmi.png"

    # Test generate::safe_overwrite: dest does not exist, tmp should be moved
    local tmp_dir=$(mktemp -d)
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

    # Test generate::extract_title: extracts first heading and sanitizes quotes
    echo '# My "Great" Title' > "$tmp_dir/test.gmi"
    echo '## Not this one' >> "$tmp_dir/test.gmi"
    assert::equals "$(generate::extract_title "$tmp_dir/test.gmi")" "My 'Great' Title"

    # Test generate::extract_title: file with no heading returns empty
    echo 'Just a paragraph' > "$tmp_dir/noheading.gmi"
    assert::equals "$(generate::extract_title "$tmp_dir/noheading.gmi")" ''

    rm -rf "$tmp_dir"
}
