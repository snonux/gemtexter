# Evaluate all templates of which the result may be a different one than the last time.
template::generate () {
    local -a outdated=() outdated_readers=()
    local -A _TPL_TITLES=() _TPL_NAMES=()
    local -i num_tpl_files=0

    log INFO 'Generating files from templates'
    template::_find_outdated

    if (( ${#outdated[@]} + ${#outdated_readers[@]} > 0 )); then
        template::_load_titles
    fi
    generate::in_parallel template::_generate_file "${outdated[@]}"

    # These may read the results of the other ones, so they come last. And one by one, as
    # nobody knows what else they do.
    local tpl_path
    for tpl_path in "${outdated_readers[@]}"; do
        template::_generate_file "$tpl_path"
    done

    log INFO "Converted $(( ${#outdated[@]} + ${#outdated_readers[@]} )) of $num_tpl_files template files"
}

template::draft () {
    CONTENT_FILTER=DRAFT-
    template::generate
}

# Find the templates to be evaluated for template::generate.
template::_find_outdated () {
    local -A is_dynamic=() is_reader=()
    local changed_files='' needs_rebuild=no tpl_path

    mkdir -p "${TEMPLATE_STATE%/*}"
    template::_list_inputs > "$TEMPLATE_STATE.tmp"
    if generate::needs_rebuild template; then
        needs_rebuild=yes
    elif [ -f "$TEMPLATE_STATE" ]; then
        # Lines which are not in both of them are about new, changed or deleted files. The
        # path begins after the 2nd space.
        changed_files="$(sort "$TEMPLATE_STATE" "$TEMPLATE_STATE.tmp" | uniq -u | cut -d' ' -f3-)"
    fi

    # Templates containing template::dynamic are always regenerated (e.g. they fetch
    # data from external sources whose freshness cannot be determined by file mtime alone).
    template::_find_matches is_dynamic 'template::dynamic'
    # With a path or a whole block of code, a template may read any other file of the site
    template::_find_matches is_reader '^<<(<|.*(/|\.\.))'

    while IFS='' read -r tpl_path; do
        num_tpl_files=$(( num_tpl_files + 1 ))
        if ! template::_is_outdated "$tpl_path"; then
            log VERBOSE "Skipping unchanged template $tpl_path"
        elif [[ -n "${is_reader[$tpl_path]:-}" ]]; then
            outdated_readers+=("$tpl_path")
        else
            outdated+=("$tpl_path")
        fi
    done < <(generate::list_sources .gmi.tpl)
}

# Check whether the result of a template may be a different one than the last time.
template::_is_outdated () {
    local -r tpl_path="$1"; shift
    local -r dest="${tpl_path%.tpl}"
    local input_dir="${tpl_path%/*}"

    if [[ "$needs_rebuild" == yes || -n "${is_dynamic[$tpl_path]:-}" ]]; then
        return 0
    elif [[ ! -f "$dest" || "$dest" -nt "$TEMPLATE_STATE" ]]; then
        # There is no result, or it isn't ours anymore (e.g. after a git checkout)
        return 0
    fi

    # E.g. an index contains the titles of other files in the same directory
    if [[ -n "${is_reader[$tpl_path]:-}" ]]; then
        input_dir="$CONTENT_BASE_DIR/gemtext"
    fi
    [[ $'\n'"$changed_files" == *$'\n'"$input_dir/"* ]]
}

# List all files in the Gemtext dir together with their modification times and sizes. But
# not the results of templates and the feed, as they get generated from the other ones.
template::_list_inputs () {
    local mtime size path

    while IFS=' ' read -r mtime size path; do
        if [[ "$path" != *.gmi || ! -f "$path.tpl" ]]; then
            echo "$mtime $size $path"
        fi
    done < <(
        # Only GNU find has -printf
        $FIND "$CONTENT_BASE_DIR/gemtext" -name .git -prune -o -type f \
            ! -name '*.tmp' ! -name atom.xml -printf '%T@ %s %p\n'
    )
}

# Remember the current inputs of the templates for the next run. This has to be done after
# generating the feeds, as they also modify the result of the main index's template.
template::save_state () {
    if [ -n "$CONTENT_FILTER" ]; then
        # Not all of them were evaluated, so this is up to the next run
        return
    fi

    # It's missing when a template failed, so that the next run evaluates it again
    if [ -f "$TEMPLATE_STATE.tmp" ]; then
        # From now on, whatever is newer than this was modified by somebody else
        touch "$TEMPLATE_STATE.tmp"
        mv "$TEMPLATE_STATE.tmp" "$TEMPLATE_STATE"
    fi
}

# Fill an associative array with the paths of all templates matching a regular expression.
template::_find_matches () {
    local -n matches="$1"; shift
    local -r regex="$1"; shift
    local path

    while IFS='' read -r path; do
        # ShellCheck doesn't know that this is a reference to an associative array
        # shellcheck disable=SC2034,SC2004
        matches[$path]=yes
    done < <(
        $GREP -rlE --include='*.gmi.tpl' --exclude-dir=.git -e "$regex" "$CONTENT_BASE_DIR/gemtext"
    )
}

# Look up the titles of all pages at once, as many templates want to know them. They end
# up in _TPL_TITLES by their path, and all file names of a directory in _TPL_NAMES.
template::_load_titles () {
    local path page

    while IFS='' read -r path; do
        page="${path%.tpl}"
        if [[ "$path" == "$page" && -f "$path.tpl" ]]; then
            # Prefer reading the title from the .gmi.tpl source when present, because the
            # matching .gmi may be stale: It's still from the last run at this point.
            continue
        fi
        generate::extract_title "$path"
        _TPL_TITLES[$page]="$REPLY"
        _TPL_NAMES[${page%/*}]+="${page##*/}"$'\n'
    done < <(
        find "$CONTENT_BASE_DIR/gemtext" -name .git -prune -o -type f \
            \( -name '*.gmi' -o -name '*.gmi.tpl' \) ! -name '*DRAFT*' -print
    )
}

template::_generate_file () {
    local -r tpl_path="$1"; shift
    local -r tpl_dir="${tpl_path%/*}"
    local -r tpl="${tpl_path##*/}"
    local -r dest="${tpl%.tpl}"
    local has_failed=no

    cd "$tpl_dir" || log PANIC "Unable to chdir to $tpl_dir"
    log INFO "Generating $tpl_path -> $dest"

    # Environment variables can be used from .gmi.tpl files
    export CURRENT_TPL="$tpl_path"
    export CURRENT_GMI="$dest"

    template::_generate < "$tpl" > "$dest.tmp" || has_failed=yes

    # Only overwrite if content actually changed, preserving mtime for caches
    generate::safe_overwrite "$dest.tmp" "$dest"
    cd - >/dev/null

    if [[ "$has_failed" == yes ]]; then
        # Without this file, the next run evaluates the template again
        rm -f "$TEMPLATE_STATE.tmp"
    fi
}

# Evaluate a template. It fails if a part of it did, but the output has all the others.
template::_generate () {
    # A template can't contain <<, <<<, > and >>> at the beginning of a line literally. So
    # there are square brackets to write instead of these.
    template::_evaluate | $SED -E '
        /^```/,/^```/! {
            s/^\[\[\[/<<</;
            s/^\]\]\]/>>>/;
            s/^\[\[/<</;
            s/^\]/>/;
        }
    '
}

template::_evaluate () {
    local line
    local is_block=no
    local block=''
    local has_failed=no

    # Files may lack a newline at their end, read fails for such a last line
    while IFS='' read -r line || [[ -n "$line" ]]; do
        if [[ "$is_block" == yes && "$line" == '>>>' ]]; then
            template::_block "$block" || has_failed=yes
            is_block=no
            block=''
            continue
        elif [[ "$is_block" == yes ]]; then
            block+=$'\n'"$line"
            continue
        fi

        case "$line" in
            '<< '*)
                template::_line "$line" || has_failed=yes
                ;;
            '<<<'*)
                is_block=yes
                ;;
            *)
                # Not echo, as it would take a line like -n for an option
                printf '%s\n' "$line"
                ;;
        esac
    done

    if [[ "$is_block" == yes ]]; then
        log ERROR "Template block without an end (>>>) in ${CURRENT_TPL:-unknown}: $block"
        has_failed=yes
    fi

    [[ "$has_failed" == no ]]
}

# Evaluate a multiline template block
template::_block () {
    # Eval template block with error context for debuggability
    if ! eval "$1"; then
        log ERROR "Template block eval failed in ${CURRENT_TPL:-unknown}"
        log ERROR "Block content: $1"
        return 1
    fi
}

# Evaluate a single template line (e.g. '<< echo foo')
template::_line () {
    if ! eval "${1/<< /}"; then
        log ERROR "Template line eval failed in ${CURRENT_TPL:-unknown}: $1"
        return 1
    fi
}

# Sugesting adding a ToC when there are many sections
template::suggester::toc () {
    local -A has_toc=()
    local -i num_sections
    local gmi_file

    template::_find_matches has_toc '<< template::inline::toc'

    while read -r num_sections gmi_file; do
        if [[ $num_sections -ge 7 && -z "${has_toc[$gmi_file.tpl]:-}" ]]; then
            echo "$gmi_file with $num_sections sections and no ToC - consider adding template::inline::toc!"
        fi
    done < <(
        # sed: Print the file name (F) of each section, -s ends open ranges with a file
        find "$CONTENT_BASE_DIR/gemtext" -name .git -prune -o -type f -name '*.gmi' \
            -exec "$SED" -s -E -n '/^```/,/^```/! { /^#+ /F; }' {} + | sort | uniq -c
    )
}

# Print the links to all pages in the directory of the current template with one of the
# given topics in their file name.
template::inline::_index () {
    local -r dir="${CURRENT_TPL%/*}"
    local topic gmi_file current

    for topic in "$@"; do
        while IFS='' read -r gmi_file; do
            current=''
            if [ "$gmi_file" = "$CURRENT_GMI" ]; then
                current=" (You are currently reading this)"
            fi

            # The date is what is in front of the 3rd dash
            [[ "$gmi_file" =~ ^[^-]*(-[^-]*){0,2} ]]
            echo "=> ./$gmi_file ${BASH_REMATCH[0]} ${_TPL_TITLES[$dir/$gmi_file]}$current"
        done < <($GREP -i "$topic.*\\.gmi\$" <<< "${_TPL_NAMES[$dir]:-}")
    done
}

# Can be used from a .gmi.tpl template for generating an index for a given topic.
template::inline::index () {
    template::inline::_index "$@" | sort | uniq
}

# Same as index, but reverse order
template::inline::rindex () {
    template::inline::_index "$@" | sort -r | uniq
}

# To generate a table of contents
template::inline::toc () {
    echo '## Table of Contents'
    echo ''
    < "${CURRENT_TPL##*/}" $SED -E -n '
        /^```/,/^```/! {
            /^#+ / {
                s/^###/* ⇢ ⇢ ⇢/
                s/^##/* ⇢ ⇢/
                s/^#/* ⇢/
                p
            }
        }
    '
}

template::dynamic () {
    :
}

template::test () {
    template::test::lines
    template::test::blocks
    template::test::failures
    template::test::toc
    template::test::index
    template::test::outdated
    template::test::retry
    template::test::main_index
    template::test::suggester
}

template::test::lines () {
    assert::equals "$(template::_line '<< echo -n foo')" 'foo'
    assert::equals "$(template::_line '<< echo foo')" 'foo'
    assert::equals "$(template::_line '<< $DATE --date @0 +%Y%m%d')" '19700101'
    assert::equals "$(template::_line '<< echo "$AUTHOR"')" "$AUTHOR"

    template::_line '<< foo=bar'
    assert::equals "$(template::_line '<< echo $foo')" bar

    # Everything else must stay as it is
    assert::equals "$(printf -- '-n\n  foo \\n\n<<\nbar' | template::_generate)" '-n
  foo \n
<<
bar'
}

template::test::blocks () {
    local -r template1='# Hello Mister
<<<
    echo -n "Epoch 0 starts at: "
    $DATE --date @0 +%Y%m%d
    echo Just so that you know
>>>'
    local -r expect1='# Hello Mister
Epoch 0 starts at: 19700101
Just so that you know'
    assert::equals "$(template::_generate <<< "$template1")" "$expect1"

    local -r template2='<<<
    for i in {1..10}; do
        echo -n $i
    done
>>>'
    assert::equals "$(template::_generate <<< "$template2")" 12345678910

    local -r template3='<<<
    foo=baz
>>>
<<<bash
    echo $foo
>>>'
    assert::equals "$(template::_generate <<< "$template3")" baz

    local -r template4='<<<
>>>
<<<
>>>
<< :'
    assert::equals "$(template::_generate <<< "$template4")" ''

    local -r template5='[[ echo foo
[[[
    echo bar
]]]'
    local -r expect5='<< echo foo
<<<
    echo bar
>>>'
    assert::equals "$(template::_generate <<< "$template5")" "$expect5"

    assert::equals "$(template::_generate <<< ']')" '>'
}

# A failure must be noticed, but the rest of the template still ends up in the output.
template::test::failures () {
    local template
    for template in $'foo\n<< false\nbar' $'foo\n<<<\n    false\n>>>\nbar' $'foo\nbar\n<<<\n    echo baz'; do
        assert::equals "$(template::_generate <<< "$template" 2>/dev/null || echo failed)" 'foo
bar
failed'
    done
    assert::equals "$(template::_generate <<< $'foo\n<< true' || echo failed)" foo
}

template::test::toc () {
    local -r tmp_dir=$(mktemp -d)

    cat <<'TEMPLATE' > "$tmp_dir/foo.gmi.tpl"
# Hello world

<< template::inline::toc

## Heading 1

### Heading 1b

```
# Not a heading
```

## Heading 2
TEMPLATE
    # The template is in the current directory when it gets evaluated
    assert::equals "$(cd "$tmp_dir" && CURRENT_TPL=../x/foo.gmi.tpl template::inline::toc)" \
        '## Table of Contents

* ⇢ Hello world
* ⇢ ⇢ Heading 1
* ⇢ ⇢ ⇢ Heading 1b
* ⇢ ⇢ Heading 2'

    rm -rf "$tmp_dir"
}

template::test::index () {
    local -r tmp_dir=$(mktemp -d)
    local -r dir="$tmp_dir/gemtext/gemfeed"

    generate::test::_make_site "$tmp_dir"
    mkdir "$dir"
    echo '# Tea one' > "$dir/2021-01-01-tea-1.gmi"
    echo '# Coffee & cake' > "$dir/2023-01-01-Coffee.gmi"
    echo '# About tea' > "$dir/tea.gmi"
    printf '%s\n' '# Tea "two"' '<< template::inline::index tea 2022' '' \
        '<< template::inline::rindex coffee tea-' > "$dir/2022-01-01-tea-2.gmi.tpl"
    # Negative: neither the title of the last run, nor a draft, nor other files
    echo '# Old title' > "$dir/2022-01-01-tea-2.gmi"
    echo '# Not done yet' > "$dir/DRAFT-2024-01-01-tea-3.gmi"
    echo '# Not Gemtext' > "$dir/tea.txt"

    CONFIG_FILE_PATH="$tmp_dir/gemtexter.conf" "$0" --template >/dev/null 2>&1
    assert::equals "$(cat "$dir/2022-01-01-tea-2.gmi")" "# Tea \"two\"
=> ./2021-01-01-tea-1.gmi 2021-01-01 Tea one
=> ./2022-01-01-tea-2.gmi 2022-01-01 Tea 'two' (You are currently reading this)
=> ./tea.gmi tea.gmi About tea

=> ./2023-01-01-Coffee.gmi 2023-01-01 Coffee & cake
=> ./2022-01-01-tea-2.gmi 2022-01-01 Tea 'two' (You are currently reading this)
=> ./2021-01-01-tea-1.gmi 2021-01-01 Tea one"

    rm -rf "$tmp_dir"
}

# Check that all templates with a new result get evaluated, but no other ones.
template::test::outdated () {
    local -r tmp_dir=$(mktemp -d)
    local -r dir="$tmp_dir/gemtext"

    template::test::_make_site "$tmp_dir"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index one reader two'
    # The reader depends on the result of another template
    assert::equals "$(head -n 1 "$dir/b/reader.gmi")" "$(cat "$dir/a/one.gmi")"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" dynamic

    # A new, a renamed and a deleted file
    echo Note > "$dir/a/note.txt"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index one reader'
    assert::equals "$(head -n 1 "$dir/b/reader.gmi")" "$(cat "$dir/a/one.gmi")"
    mv "$dir/a/note.txt" "$dir/b/"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index one reader two'
    rm "$dir/b/note.txt"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index reader two'

    # E.g. after a git checkout of the results only
    echo 'Another version' > "$dir/a/one.gmi"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic one'
    rm "$dir/b/two.gmi"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic two'

    # With a filter, the other ones are still to do
    echo Note > "$dir/a/note.txt"
    assert::equals "$(template::test::_evaluated "$tmp_dir" one)" one
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index one reader'

    touch "$tmp_dir/gemtexter.conf"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index one reader two'

    rm -rf "$tmp_dir"
}

# A template which has failed must be evaluated again, even when nothing has changed.
template::test::retry () {
    local -r tmp_dir=$(mktemp -d)
    local -r dir="$tmp_dir/gemtext"

    template::test::_make_site "$tmp_dir"
    template::test::_evaluated "$tmp_dir" >/dev/null

    # There is no way to know when this file will be there, as it's not on the site
    echo "<< cat < '$tmp_dir/missing'" >> "$dir/b/two.gmi.tpl"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index reader two'
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index reader two'
    echo 'Not missing' > "$tmp_dir/missing"
    assert::equals "$(template::test::_evaluated "$tmp_dir")" 'dynamic index reader two'
    assert::contains "$(cat "$dir/b/two.gmi")" 'Not missing'
    assert::equals "$(template::test::_evaluated "$tmp_dir")" dynamic

    rm -rf "$tmp_dir"
}

# The feeds modify the main index, what mustn't look like a change for its template.
template::test::main_index () {
    local -r tmp_dir=$(mktemp -d)
    local -r index="$tmp_dir/gemtext/index.gmi"
    local before

    generate::test::_make_site "$tmp_dir"
    mkdir "$tmp_dir/gemtext/gemfeed"
    echo '<< echo "$EPOCHREALTIME"' > "$index.tpl"
    printf '%s\n' '# Tea' '' '> Published at 2024-01-01T00:00:00+00:00' '' 'Text' \
        > "$tmp_dir/gemtext/gemfeed/2024-01-01-tea.gmi"

    # The first run also creates gemfeed/index.gmi, which is a new file for the second one
    generate::test::_regenerated "$tmp_dir" >/dev/null
    generate::test::_regenerated "$tmp_dir" >/dev/null
    before="$(cat "$index")"
    assert::contains "$before" '=> ./gemfeed/2024-01-01-tea.gmi 2024-01-01 - Tea'
    generate::test::_regenerated "$tmp_dir" >/dev/null
    assert::equals "$(cat "$index")" "$before"

    rm -rf "$tmp_dir"
}

template::test::suggester () {
    local -r tmp_dir=$(mktemp -d)
    local -r sections="$(printf '## Section %s\n' {1..7})"

    generate::test::_make_site "$tmp_dir"
    echo "$sections" > "$tmp_dir/gemtext/many.gmi"
    $SED 1d <<< "$sections" > "$tmp_dir/gemtext/few.gmi"
    echo $'```\n'"$sections" > "$tmp_dir/gemtext/code.gmi"
    echo $'<< template::inline::toc\n'"$sections" > "$tmp_dir/gemtext/toc.gmi.tpl"

    assert::equals \
        "$(CONFIG_FILE_PATH="$tmp_dir/gemtexter.conf" "$0" --template 2>/dev/null)" \
        "$tmp_dir/gemtext/many.gmi with 7 sections and no ToC - consider adding template::inline::toc!"

    rm -rf "$tmp_dir"
}

# Make a small site with templates of which the result is different each time.
template::test::_make_site () {
    local -r dir="$1"; shift
    local -r time='<< echo "$EPOCHREALTIME"'

    generate::test::_make_site "$dir"
    mkdir "$dir"/gemtext/{a,b}
    echo "$time" > "$dir/gemtext/index.gmi.tpl"
    echo "$time" > "$dir/gemtext/a/one.gmi.tpl"
    echo "$time" > "$dir/gemtext/b/two.gmi.tpl"
    printf '%s\n' '<< cat ../a/one.gmi' "$time" > "$dir/gemtext/b/reader.gmi.tpl"
    printf '%s\n' '<< template::dynamic' "$time" > "$dir/gemtext/b/dynamic.gmi.tpl"

    # Otherwise, all of them get evaluated each time
    touch "$dir/.gemtexter.lastgen"
}

# Evaluate the templates of a site and print the names of all with a new result.
template::test::_evaluated () {
    local -r dir="$1"; shift
    local -a changed

    find "$dir/gemtext" -name '*.gmi' -exec cksum {} + | sort > "$dir/before"
    CONFIG_FILE_PATH="$dir/gemtexter.conf" "$0" --template "$@" >/dev/null 2>&1
    find "$dir/gemtext" -name '*.gmi' -exec cksum {} + | sort > "$dir/after"

    mapfile -t changed < <(comm -13 "$dir/before" "$dir/after" | $SED 's|.*/||; s|\.gmi$||' | sort)
    echo "${changed[*]}"
}
