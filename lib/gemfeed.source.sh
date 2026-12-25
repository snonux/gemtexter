# Filter out blog posts from other files in the gemfeed dir.
gemfeed::get_posts () {
    local -r gemfeed_dir="$CONTENT_BASE_DIR/gemtext/gemfeed"
    local -r gmi_pattern='^[0-9]{4}-[0-9]{2}-[0-9]{2}-.*\.gmi$'

    ls "$gemfeed_dir" | $GREP -F -v DRAFT- | $GREP -E "$gmi_pattern" | sort -r
}

# Add the links from gemfeed/index.gmi to the main index site.
gemfeed::updatemainindex () {
    local -r index_gmi="$CONTENT_BASE_DIR/gemtext/index.gmi"
    local -r gemfeed_dir="$CONTENT_BASE_DIR/gemtext/gemfeed"

    log VERBOSE "Updating $index_gmi with posts from $gemfeed_dir"

    # Remove old gemfeeds from main index
    $SED '/^=> .\/gemfeed\/[0-9].* - .*/d;' "$index_gmi" > "$index_gmi.tmp"
    # Add current gemfeeds to main index
    $SED -E -n '/^=> / { s| ./| ./gemfeed/|; p; }' \
        "$gemfeed_dir/index.gmi" >> "$index_gmi.tmp"

    # Only overwrite if content changed, preserving mtime for template skip logic
    generate::safe_overwrite "$index_gmi.tmp" "$index_gmi"
}

# Print the number of words in each of the given files, without the ones in bare blocks.
gemfeed::_get_word_counts () {
    # Without any files, awk reads from stdin
    awk '
        FNR == 1 { is_bare = 0 }
        /^```/ { is_bare = !is_bare; next }
        !is_bare { words[FILENAME] += NF }
        END { for (i = 1; i < ARGC; i++) print words[ARGV[i]] + 0 }
    ' "$@" </dev/null
}

# Generate a index.gmi in the ./gemfeed subdir.
gemfeed::generate () {
    local -r gemfeed_dir="$CONTENT_BASE_DIR/gemtext/gemfeed"
    if [ ! -d "$gemfeed_dir" ]; then
        log INFO "Capsule without Gemfeed"
        return
    fi

    log INFO "Generating Gemfeed index for $gemfeed_dir"

    local -a posts words
    local -i i
    mapfile -t posts < <(gemfeed::get_posts)
    mapfile -t words < <(gemfeed::_get_word_counts "${posts[@]/#/"$gemfeed_dir/"}")

cat <<GEMFEED > "$gemfeed_dir/index.gmi.tmp"
# Gemfeed of $DOMAIN

## $SUBTITLE

GEMFEED

    for i in "${!posts[@]}"; do
        # Extract first heading as post title.
        generate::extract_title "$gemfeed_dir/${posts[i]}"
        printf '%04d words long: %s\n' "${words[i]}" "$REPLY"

        # The file name begins with the date, e.g. 2023-02-26, see gemfeed::get_posts
        echo "=> ./${posts[i]} ${posts[i]:0:10} - $REPLY" >> "$gemfeed_dir/index.gmi.tmp"
    done

    # Only overwrite if content changed, preserving mtime for template skip logic
    generate::safe_overwrite "$gemfeed_dir/index.gmi.tmp" "$gemfeed_dir/index.gmi"

    gemfeed::updatemainindex
}

gemfeed::test () {
    local -r tmp_dir=$(mktemp -d)
    local -r dir="$tmp_dir/gemtext"

    generate::test::_make_site "$tmp_dir"
    mkdir "$dir/gemfeed"
    printf '%s\n' '# My site' '' '=> ./gemfeed/2020-01-01-gone.gmi 2020-01-01 - Gone' \
        '=> ./about.gmi About' > "$dir/index.gmi"
    printf '%s\n' '# Tea "one"' 'Two words' '```' 'Not these ones' '```' \
        > "$dir/gemfeed/2023-01-01-tea-1.gmi"
    # The block without an end must not have an effect on the next file
    printf '%s\n' '# Coffee' '```' > "$dir/gemfeed/2024-01-01-coffee.gmi"
    # Negative: these are no posts
    echo '# Draft' > "$dir/gemfeed/DRAFT-2025-01-01-foo.gmi"
    echo '# Other' > "$dir/gemfeed/other.gmi"

    local -r output="$(CONFIG_FILE_PATH="$tmp_dir/gemtexter.conf" "$0" --generate 2>/dev/null)"
    assert::contains "$output" "0002 words long: Coffee
0005 words long: Tea 'one'"

    assert::equals "$(cat "$dir/gemfeed/index.gmi")" "# Gemfeed of $DOMAIN

## $SUBTITLE

=> ./2024-01-01-coffee.gmi 2024-01-01 - Coffee
=> ./2023-01-01-tea-1.gmi 2023-01-01 - Tea 'one'"
    # The posts are always the current ones, everything else has to stay
    assert::equals "$(cat "$dir/index.gmi")" "# My site

=> ./about.gmi About
=> ./gemfeed/2024-01-01-coffee.gmi 2024-01-01 - Coffee
=> ./gemfeed/2023-01-01-tea-1.gmi 2023-01-01 - Tea 'one'"

    rm -rf "$tmp_dir"
}
