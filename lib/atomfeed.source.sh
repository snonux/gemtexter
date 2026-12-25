# Generate an atom.xml feed file.
atomfeed::generate () {
    local -r gemfeed_dir="$CONTENT_BASE_DIR/gemtext/gemfeed"

    if [ ! -d "$gemfeed_dir" ]; then
        return
    elif [ -n "$CONTENT_FILTER" ]; then
        log WARN "Not generating Atom feed in filter mode"
        return
    fi

    local -r atom_file="$gemfeed_dir/atom.xml"
    local -a posts

    log INFO "Generating Atom feed to $atom_file"

    mapfile -t posts < <(gemfeed::get_posts | head -n "$ATOM_MAX_ENTRIES")
    # Make paths from the file names
    posts=("${posts[@]/#/"$gemfeed_dir/"}")
    atomfeed::_update_cache "${posts[@]}"
    atomfeed::_feed "${posts[@]}" > "$atom_file.tmp"

    # Delete the 3rd line of the atom feeds (global feed update timestamp)
    if [ ! -f "$atom_file" ] || ! diff -u <($SED 3d "$atom_file") <($SED 3d "$atom_file.tmp"); then
        atomfeed::xmllint "$atom_file.tmp"
        log INFO 'Feed got something new!'
        mv "$atom_file.tmp" "$atom_file"
    else
        log INFO 'Nothing really new in the feed'
        rm "$atom_file.tmp"
    fi
}

# Print the feed with the entries of the given posts, which have to be in the cache.
atomfeed::_feed () {
    local -a entries=("${@/"/gemtext/"/"/cache/"}")
    entries=("${entries[@]/%/.atomcache}")

    # The subtitle is free text, encode it as e.g. a bare & is invalid XML.
    html::encode "$SUBTITLE"
    cat <<ATOMHEADER
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
    <updated>$($DATE $DATE_FORMAT)</updated>
    <title>$DOMAIN feed</title>
    <subtitle>$REPLY</subtitle>
    <link href="gemini://$DOMAIN/gemfeed/atom.xml" rel="self" />
    <link href="gemini://$DOMAIN/" />
    <id>gemini://$DOMAIN/</id>
ATOMHEADER

    # Without any files, cat reads from stdin
    cat "${entries[@]}" </dev/null
    echo '</feed>'
}

# Bring the entries of the given posts in the cache up to date.
atomfeed::_update_cache () {
    # All settings which end up in an entry
    local -r settings="$DOMAIN $AUTHOR $EMAIL $IMAGE_PATTERN $MASTODON_URI $SOURCE_HIGHLIGHT $SOURCE_HIGHLIGHT_CSS"
    local -A infos=()
    local -a outdated=()
    local checksum gmi_file_path

    if (( $# == 0 )); then
        # Without any files, cksum reads from stdin
        return
    fi

    # This modifies the post, so do it first
    for gmi_file_path in "$@"; do
        atomfeed::_ensure_date "$gmi_file_path"
    done

    # A checksum also notices an edit of the same size within one minute, for which e.g.
    # the output of ls -l stays the same. The path is behind the checksum and the size.
    while IFS='' read -r checksum; do
        gmi_file_path="${checksum#* * }"
        infos[$gmi_file_path]="$checksum $settings"

        if atomfeed::_is_cached "$gmi_file_path" "${infos[$gmi_file_path]}"; then
            log VERBOSE "Using the cached Atom feed entry of $gmi_file_path"
        else
            outdated+=("$gmi_file_path")
        fi
    done < <(cksum "$@")

    generate::in_parallel atomfeed::_make_cache "${outdated[@]}"
}

# Check whether the entry of a post in the cache is up to date.
atomfeed::_is_cached () {
    local -r gmi_file_path="$1"; shift
    local -r info="$1"; shift
    local -r info_file="${gmi_file_path/"/gemtext/"/"/cache/"}.atomcache.info"
    local cached_info

    if [[ "$FORCE_REBUILD" == yes || ! -f "$info_file" ]]; then
        return 1
    fi

    IFS='' read -r cached_info < "$info_file"
    if [[ "$cached_info" != "$info" ]]; then
        # The post or the settings have changed
        return 1
    fi

    # The post is the same, but maybe not what is made from it
    ! generate::is_any_newer "$info_file" "$SOURCE_HIGHLIGHT_CSS" \
        ./lib/{atomfeed,generate,html}.source.sh
}

# Put the entry of a post into the cache. The caller has to provide the associative array
# infos, with what the entry is made from.
atomfeed::_make_cache () {
    local -r gmi_file_path="$1"; shift
    local -r cache_file_path="${gmi_file_path/"/gemtext/"/"/cache/"}.atomcache"

    log INFO "Generating Atom feed entry for ${gmi_file_path##*/}"

    # Forget the old info, as it would match the incomplete entry of an aborted run once
    # an edit of the post gets reverted. The new one is from before reading the post, so
    # an edit in the meantime is noticed the next time.
    mkdir -p "${cache_file_path%/*}"
    rm -f "$cache_file_path.info"
    atomfeed::_entry "$gmi_file_path" > "$cache_file_path"
    echo "${infos[$gmi_file_path]}" > "$cache_file_path.info"
}

# Print the core content as XHTML of the blog post.
atomfeed::_content () {
    # sed: Remove the link back to the main site, a feed has no such site around it
    html::fromgmi < "$1" |
    $SED -E "/^<a class='textlink' href='\.\.\/?'>.*[Bb]ack to (the )?main site/d" |
    atomfeed::_absolute_links
}

# Make HTML links absolute, Atom relative URLs feature seems a mess across different
# Atom clients. Links within the same post (#...) stay as they are.
atomfeed::_absolute_links () {
    # Only look into tags, as the same text can also be a part of a code example
    local -r attribute="<(a|img)( [^>]*)? (href|src)='"
    local -r result="<\1\2 \3='https://$DOMAIN"

    # In this order: ./foo, ../foo and just foo. The latter has no scheme (https:).
    $SED -E "s,$attribute\./,$result/gemfeed/,g;
             s,$attribute\.\./,$result/,g;
             s,$attribute([^':/#][^':]*'),$result/gemfeed/\4,g"
}

# Print the feed entry of a post.
atomfeed::_entry () {
    local -r gmi_file_path="$1"; shift

    # Get HTML content for the feed. Not together with local, as this hides a failure.
    local content
    content="$(atomfeed::_content "$gmi_file_path")"
    assert::not_empty content "$content"

    # Only the content is encoded already. Encode all the other free text here, as e.g.
    # a bare & is invalid XML. All that html::encode generates is valid XML, too.
    generate::extract_title "$gmi_file_path"
    assert::not_empty title "$REPLY"
    html::encode "$REPLY"
    local -r title="$REPLY"

    atomfeed::_get_summary "$gmi_file_path"
    assert::not_empty summary "$REPLY"
    html::encode "$REPLY"
    local -r summary="$REPLY"

    atomfeed::_get_date "$gmi_file_path"
    assert::not_empty publishing_date "$REPLY"
    local -r date="$REPLY"
    html::encode "gemini://$DOMAIN/gemfeed/${gmi_file_path##*/}"
    local -r post_uri="$REPLY"
    html::encode "$AUTHOR"
    local -r author_name="$REPLY"
    html::encode "$EMAIL"
    local -r author_email="$REPLY"

    cat <<ATOMENTRY
    <entry>
        <title>$title</title>
        <link href="$post_uri" />
        <id>$post_uri</id>
        <updated>$date</updated>
        <author>
            <name>$author_name</name>
            <email>$author_email</email>
        </author>
        <summary>$summary</summary>
        <content type="xhtml">
            <div xmlns="http://www.w3.org/1999/xhtml">
                $content
            </div>
        </content>
    </entry>
ATOMENTRY
}

# Extract the first paragraph of a post as its summary. The result is in REPLY.
atomfeed::_get_summary () {
    REPLY=$($SED -n '/^[A-Z]/ { p; q; }' "$1")
    if [ -z "$REPLY" ]; then
        # No summary found, maybe there is only a quote...
        REPLY=$($SED -n '/^>/ { s/> *//; p; q; }' "$1")
    fi
    REPLY=${REPLY//\"/\'}
}

# Get the publishing date of a post. The result is in REPLY, and empty if there is none.
atomfeed::_get_date () {
    local -a lines
    local line
    REPLY=''

    # It's always at the beginning, see atomfeed::_insert_date
    mapfile -t -n 10 lines < "$1"
    for line in "${lines[@]}"; do
        if [[ "$line" == '> Published at '* ]]; then
            REPLY="${line#'> Published at '}"
            REPLY="${REPLY%%;*}"
            return
        fi
    done
}

# Make sure that there is a publishing date in a post.
atomfeed::_ensure_date () {
    local -r gmi_file_path="$1"; shift

    atomfeed::_get_date "$gmi_file_path"
    if [ -z "$REPLY" ]; then
        # Take the time when the file was modified the last time.
        local -r date=$($DATE $DATE_FORMAT --reference "$gmi_file_path")
        log WARN "No publishing date specified for ${gmi_file_path##*/}, assuming $date"
        atomfeed::_insert_date "$date" "$gmi_file_path"
    fi
}

atomfeed::_insert_date () {
    local -r date="$1"; shift
    local -r gmi_file_path="$1"; shift

    # Insert below first header
    {
        $SED '/^#/q' "$gmi_file_path"
        echo
        echo "> Published at $date"
        $SED -n '/^#/,$p' "$gmi_file_path" | $SED 1d
    } > "$gmi_file_path.insert.tmp"

    mv "$gmi_file_path.insert.tmp" "$gmi_file_path"

    if [ -f "$gmi_file_path.tpl" ]; then
        atomfeed::_insert_date "$date" "$gmi_file_path.tpl"
    fi
}

atomfeed::xmllint () {
    local -r atom_feed="$1"

    if [ -n "$XMLLINT" ]; then
        log INFO "XMLLinting Atom feed $atom_feed"
        if ! $XMLLINT "$atom_feed" >/dev/null; then
            log PANIC "Atom feed $atom_feed isn't valid XML, please re-try"
            return 2
        fi
        log INFO 'Atom feed is OK'
    else
        log WARN 'Skipping XMLLinting Atom feed as "xmllint" command is no installed!'
    fi
}

# Replace the .gmi extensions with .html and the gemini:// with the https:// protocol in
# the links and IDs of the feed and its entries. Not in the posts: They are HTML already
# and may well mention a .gmi file or link to a site which only exists in Gemini.
atomfeed::_links_to_html () {
    $SED -E '/^ *<(link|id)\b/ {
        s|gemini://|https://|;
        s|\.gmi("\|</id>)|.html\1|;
    }'
}

# Convert the Gemtext Atom feed to a HTML Atom feed.
atomfeed::convert_to_html () {
    local -r gemtext_feed="$CONTENT_BASE_DIR/gemtext/gemfeed/atom.xml"
    local -r html_feed="$CONTENT_BASE_DIR/html/gemfeed/atom.xml"

    if [ ! -f "$gemtext_feed" ]; then
        return
    elif [[ "$FORCE_REBUILD" != yes ]] &&
        ! generate::is_any_newer "$html_feed" "$gemtext_feed" ./lib/atomfeed.source.sh; then
        log VERBOSE 'The HTML Atom feed is up to date already'
        return
    fi

    log INFO 'Converting Gemtext Atom feed to HTML Atom feed'

    mkdir -p "${html_feed%/*}"
    atomfeed::_links_to_html < "$gemtext_feed" > "$html_feed.tmp"
    atomfeed::xmllint "$html_feed.tmp" && mv "$html_feed.tmp" "$html_feed"
}

atomfeed::verify () {
    if [ "$(find "$CONTENT_BASE_DIR" -name \*.xml.tmp | wc -l)" -ge 1 ]; then
        find "$CONTENT_BASE_DIR" -name \*.xml.tmp
        log WARN "Found incomplete Atom feed files with the suffix .xml.tmp from a previous run, removing them"
        find "$CONTENT_BASE_DIR" -name \*.xml.tmp -delete
    fi
    find "$CONTENT_BASE_DIR" -name atom.xml | while read -r atom_xml; do 
        atomfeed::xmllint "$atom_xml"
    done

    log INFO "Atom feed/s seem fine"
}

atomfeed::test () {
    atomfeed::test::feed
    atomfeed::test::links
    atomfeed::test::cache
    atomfeed::test::settings
    atomfeed::test::date
    atomfeed::test::failure
}

# Generate a feed with an ampersand in all of its free text metadata.
atomfeed::test::feed () {
    local -r tmp_dir=$(mktemp -d)
    local -r gemfeed_dir="$tmp_dir/gemtext/gemfeed"
    local year

    mkdir -p "$gemfeed_dir"
    touch "$tmp_dir/gemtext/index.gmi"
    for year in 2022 2023 2024; do
        printf '%s\n' '# Tea & coffee' '' "> Published at $year-01-01T00:00:00+00:00" '' \
            'Coffee & tea' > "$gemfeed_dir/$year-01-01-tea-&-coffee.gmi"
    done

    atomfeed::test::_generate "$tmp_dir"
    # The tags tell the metadata apart from the same text in the XHTML body.
    local -r feed="$(cat "$gemfeed_dir/atom.xml")"
    local -r post="gemini://$DOMAIN/gemfeed/2024-01-01-tea-&amp;-coffee.gmi"
    assert::contains "$feed" '<subtitle>Milk &amp; sugar</subtitle>'
    assert::contains "$feed" '<title>Tea &amp; coffee</title>'
    assert::contains "$feed" "<link href=\"$post\" />"
    assert::contains "$feed" "<id>$post</id>"
    assert::contains "$feed" '<name>Tea &amp; Co</name>'
    assert::contains "$feed" '<email>tea&amp;co@example.org</email>'
    assert::contains "$feed" '<summary>Coffee &amp; tea</summary>'
    # Negative: the XHTML body is encoded already and must not be encoded twice.
    assert::contains "$feed" '<span>Coffee &amp; tea</span>'

    # Only the newest posts, beginning with the latest one
    assert::equals "$($SED -n 's|^        <updated>\(....\).*|\1|p' <<< "$feed")" '2024
2023'

    # The feed must stay the same as long as there is nothing new
    $SED -i '3s/.*/<updated>As before<\/updated>/' "$gemfeed_dir/atom.xml"
    atomfeed::test::_generate "$tmp_dir"
    assert::contains "$(cat "$gemfeed_dir/atom.xml")" 'As before'
    echo '=> ./foo.gmi Foo' >> "$gemfeed_dir/2023-01-01-tea-&-coffee.gmi"
    atomfeed::test::_generate "$tmp_dir"
    assert::equals "$($GREP -c 'As before' "$gemfeed_dir/atom.xml")" 0

    rm -rf "$tmp_dir"
}

atomfeed::test::_generate () {
    # The config is readonly in this process, so use a new one to override it. An
    # empty config file makes it take all the other settings from the environment.
    env CONFIG_FILE_PATH=/dev/null CONTENT_BASE_DIR="$1" SUBTITLE='Milk & sugar' \
        AUTHOR='Tea & Co' EMAIL='tea&co@example.org' ATOM_MAX_ENTRIES=2 \
        "$0" --feed >/dev/null 2>&1
}

# Links in a feed must work without the site around them.
atomfeed::test::links () {
    local -r tmp_dir=$(mktemp -d)
    local -r post="$tmp_dir/gemtext/post.gmi"

    mkdir "$tmp_dir/gemtext"
    cat <<'POST' > "$post"
=> ./foo.gmi Foo
=> ../about/bar.gmi Bar
=> baz.gmi Baz
=> ./qux.png Qux
=> gemini://example.org/other.gmi Other
=> mailto:foo@example.org Mail
* ⇢ Heading
```
<a href='./foo.html'>
```
```bash
echo "<a href='./foo.html'>"
```
=> ../ Back to the main site
POST

    local -r content="$(atomfeed::_content "$post")"
    assert::contains "$content" "href='https://$DOMAIN/gemfeed/foo.html'>Foo<"
    assert::contains "$content" "href='https://$DOMAIN/about/bar.html'>Bar<"
    assert::contains "$content" "href='https://$DOMAIN/gemfeed/baz.html'>Baz<"
    assert::contains "$content" "<a href='https://$DOMAIN/gemfeed/qux.png'><img"
    assert::contains "$content" "src='https://$DOMAIN/gemfeed/qux.png' />"
    assert::equals "$($GREP -c 'main site' <<< "$content")" 0
    # Negative: these are no relative links
    assert::contains "$content" "href='gemini://example.org/other.gmi'>Other<"
    assert::contains "$content" "href='mailto:foo@example.org'>Mail<"
    assert::contains "$content" "href='#heading'>Heading<"
    assert::contains "$content" '&lt;a href=&#39;./foo.html&#39;&gt;'
    if [ -n "$SOURCE_HIGHLIGHT" ]; then
        # The highlighter doesn't encode quotes, so this looks a lot like a link
        assert::contains "$content" "&lt;a href='./foo.html'&gt;"
    fi
    rm -rf "$tmp_dir"

    local -r url="$DOMAIN/gemfeed/foo"
    assert::equals "$(atomfeed::_links_to_html <<< "    <link href=\"gemini://$url.gmi\" />")" \
        "    <link href=\"https://$url.html\" />"
    assert::equals "$(atomfeed::_links_to_html <<< "    <id>gemini://$url.gmi</id>")" \
        "    <id>https://$url.html</id>"
    # Negative: the text and the links of a post aren't the ones of the feed
    local -r text="<a href='gemini://example.org/a.gmi'>a.gmi</a> and b.gmi "
    assert::equals "$(atomfeed::_links_to_html <<< "$text")" "$text"
}

# Check that the entry of a post follows its edits despite the cache.
atomfeed::test::cache () {
    local -r tmp_dir=$(mktemp -d)
    local -r post="$tmp_dir/gemtext/post.gmi"
    local drink

    mkdir "$tmp_dir/gemtext"

    # Pin the time, so that ls -l shows no difference between these edits. This is
    # what happens to edits of the same size within one minute.
    for drink in Coffee Toffee; do
        atomfeed::test::_write_post "$post" "$drink"
        touch -t 202401010000 "$post"
        assert::contains "$(atomfeed::test::_entry "$post")" "<span>$drink</span><br />"
    done

    # Negative: an unchanged post must still be served from the cache.
    echo 'From the cache' > "$tmp_dir/cache/post.gmi.atomcache"
    assert::equals "$(atomfeed::test::_entry "$post")" 'From the cache'

    # A new version of Gemtexter may make something else from an unchanged post.
    touch -t 197001010000 "$tmp_dir/cache/post.gmi.atomcache.info"
    assert::contains "$(atomfeed::test::_entry "$post")" '<span>Toffee</span><br />'

    # Nobody must get the incomplete content of an aborted run, neither when trying it
    # again...
    atomfeed::test::_write_post "$post" Cocoa
    atomfeed::test::_abort "$post"
    assert::contains "$(atomfeed::test::_entry "$post")" '<span>Cocoa</span><br />'
    # ...nor when reverting the edit.
    atomfeed::test::_write_post "$post" Toffee
    atomfeed::test::_abort "$post"
    atomfeed::test::_write_post "$post" Cocoa
    assert::contains "$(atomfeed::test::_entry "$post")" '<span>Cocoa</span><br />'

    # An edit while the content is being generated must be noticed the next time.
    atomfeed::test::_write_post "$post" Mocha
    ( html::fromgmi () { cat; atomfeed::test::_write_post "$post" Latte; }; atomfeed::_update_cache "$post" )
    assert::contains "$(atomfeed::test::_entry "$post")" '<span>Latte</span><br />'

    rm -rf "$tmp_dir"
}

# The settings are a part of an entry, so new ones must not be ignored for cached entries.
atomfeed::test::settings () {
    local -r tmp_dir=$(mktemp -d)
    local -r post="$tmp_dir/gemtext/post.gmi"
    local -r uri=https://example.org/@me

    mkdir "$tmp_dir/gemtext"
    atomfeed::test::_write_post "$post" "=> $uri Me"
    assert::contains "$(atomfeed::test::_entry "$post")" "href='$uri'>Me<"
    assert::contains "$(MASTODON_URI="$uri" atomfeed::test::_entry "$post")" "href='$uri' rel='me'>Me<"

    # Nor with --force, even though nothing has changed
    atomfeed::test::_entry "$post" >/dev/null
    echo 'From the cache' > "$tmp_dir/cache/post.gmi.atomcache"
    assert::equals "$(atomfeed::test::_entry "$post")" 'From the cache'
    assert::contains "$(FORCE_REBUILD=yes atomfeed::test::_entry "$post")" "href='$uri'>Me<"

    rm -rf "$tmp_dir"
}

# A post without a date gets one, which has to be in the feed right away.
atomfeed::test::date () {
    local -r tmp_dir=$(mktemp -d)
    local -r post="$tmp_dir/gemtext/post.gmi"
    local -r date="$($DATE $DATE_FORMAT --date '2024-01-01 12:00')"

    mkdir "$tmp_dir/gemtext"
    printf '%s\n' '# Title' '' 'Text' > "$post"
    cp "$post" "$post.tpl"
    touch -t 202401011200 "$post"

    local -r entry="$(atomfeed::test::_entry "$post" 2>/dev/null)"
    assert::contains "$entry" "<updated>$date</updated>"
    assert::contains "$entry" "<span class='quote'>Published at $date</span>"
    assert::contains "$(cat "$post")" "> Published at $date"
    assert::contains "$(cat "$post.tpl")" "> Published at $date"

    # The date has changed the post, but there is no need for making the entry twice
    echo 'From the cache' > "$tmp_dir/cache/post.gmi.atomcache"
    assert::equals "$(atomfeed::test::_entry "$post")" 'From the cache'

    # What is behind the semicolon is for readers only
    $SED -i 's/^> Published at .*/&; last updated yesterday/' "$post"
    assert::contains "$(atomfeed::test::_entry "$post")" "<updated>$date</updated>"

    rm -rf "$tmp_dir"
}

# A post which can't be in the feed must not go unnoticed, or it gets published like this.
atomfeed::test::failure () {
    local -r tmp_dir=$(mktemp -d)
    local -r gemfeed_dir="$tmp_dir/gemtext/gemfeed"
    local -r post="$gemfeed_dir/2024-01-01-foo.gmi"

    generate::test::_make_site "$tmp_dir"
    mkdir "$gemfeed_dir"
    touch "$tmp_dir/gemtext/index.gmi"

    printf '%s\n' '# No text' '' '> Published at 2024-01-01T00:00:00+00:00' > "$post"
    echo '> Only a quote' > "$gemfeed_dir/2023-01-01-no-title.gmi"
    assert::equals "$(atomfeed::test::_generate_all "$tmp_dir" || echo failed)" failed
    atomfeed::test::_write_post "$gemfeed_dir/2023-01-01-no-title.gmi" Text
    assert::equals "$(atomfeed::test::_generate_all "$tmp_dir" || echo failed)" ''
    assert::contains "$(cat "$gemfeed_dir/atom.xml")" '<title>No text</title>'

    rm -rf "$tmp_dir"
}

atomfeed::test::_generate_all () {
    CONFIG_FILE_PATH="$1/gemtexter.conf" "$0" --generate >/dev/null 2>&1
}

atomfeed::test::_write_post () {
    printf '%s\n' '# Title' '' '> Published at 2024-01-01T00:00:00+00:00' '' 'Summary' '' "$2" > "$1"
}

# Update the cache, but fail in the middle of the content.
atomfeed::test::_abort () {
    ( set -e; html::fromgmi () { echo Incomplete; return 1; }; atomfeed::_update_cache "$1" ) 2>/dev/null
}

# Print the entry of a post like it would be in a feed.
atomfeed::test::_entry () {
    atomfeed::_update_cache "$1" && cat "${1/"/gemtext/"/"/cache/"}.atomcache"
}
