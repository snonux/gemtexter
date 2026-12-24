# TODO: Idea, could also cache .html and .md files, so they don't need to be re-generated
# every time! So the caching can be more generic.
atomfeed::_from_cache () {
    local -r gmi_file_path="$1"; shift
    local -r cache_file_path="$1"; shift

    if [ ! -f "${cache_file_path}.info" ]; then
        # No cache there.
        return 1
    elif ! diff "${cache_file_path}.info" <(cksum "$gmi_file_path") >/dev/null; then
        # Need to refresh the cache. The checksum also notices an edit of the same
        # size within one minute, for which e.g. the output of ls -l stays the same.
        return 1
    fi

    log VERBOSE "Retrieving feed content for $gmi_file_path from $cache_file_path"
    cat "$cache_file_path"
}

atomfeed::_make_cache () {
    local -r gmi_file_path="$1"; shift
    local -r cache_file_path="$1"; shift

    log VERBOSE "Making feed content cache from $gmi_file_path"

    local -r cache_file_dir="$(dirname "$cache_file_path")"
    if [ ! -d "$cache_file_dir" ]; then
        mkdir -p "$cache_file_dir"
    fi

    # Take the checksum before reading the post, so that an edit while generating
    # the content is noticed the next time. Forget the old one, as it would match
    # the incomplete content of an aborted run once the edit gets reverted.
    local -r checksum="$(cksum "$gmi_file_path")"
    rm -f "${cache_file_path}.info"

    # sed: Remove all before the first header
    # sed: Make HTML links absolute, Atom relative URLs feature seems a mess
    # across different Atom clients.
    html::fromgmi < <($SED '/Go back to the main site/d' "$gmi_file_path") |
    $SED "s|href=\"\./|href=\"https://$DOMAIN/gemfeed/|g;
          s|src=\"\./|src=\"https://$DOMAIN/gemfeed/|g;" |
    tee "$cache_file_path"

    echo "$checksum" > "${cache_file_path}.info"
}

# Retrieve the core content as XHTML of the blog post.
atomfeed::content () {
    local -r gmi_file_path="$1"; shift
    local -r cache_file_path="${gmi_file_path/gemtext/cache}.atomcache"

    atomfeed::_from_cache "$gmi_file_path" "$cache_file_path" ||
        atomfeed::_make_cache "$gmi_file_path" "$cache_file_path"
}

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

    log INFO "Generating Atom feed to $atom_file"

    # Only warn about slow generation when the cache is actually empty
    if [ ! -d "$CONTENT_BASE_DIR/cache" ] || [ -z "$(ls "$CONTENT_BASE_DIR/cache/gemfeed/" 2>/dev/null)" ]; then
        log INFO 'This may take a while with an empty cache....'
    fi

    # The subtitle is free text, encode it as e.g. a bare & is invalid XML.
    cat <<ATOMHEADER > "$atom_file.tmp"
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
    <updated>$($DATE $DATE_FORMAT)</updated>
    <title>$DOMAIN feed</title>
    <subtitle>$(html::encode "$SUBTITLE")</subtitle>
    <link href="gemini://$DOMAIN/gemfeed/atom.xml" rel="self" />
    <link href="gemini://$DOMAIN/" />
    <id>gemini://$DOMAIN/</id>
ATOMHEADER

    while read -r gmi_file; do
        atomfeed::_entry "$gemfeed_dir" "$gmi_file" "$atom_file.tmp"
    done < <(gemfeed::get_posts | head -n "$ATOM_MAX_ENTRIES")

    cat <<ATOMFOOTER >> "$atom_file.tmp"
</feed>
ATOMFOOTER
    atomfeed::xmllint "$atom_file.tmp"

    # Delete the 3rd line of the atom feeds (global feed update timestamp)
    if ! diff -u <($SED 3d "$atom_file") <($SED 3d "$atom_file.tmp"); then
        log INFO 'Feed got something new!'
        mv "$atom_file.tmp" "$atom_file"
    else
        log INFO 'Nothing really new in the feed'
        rm "$atom_file.tmp"
    fi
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

atomfeed::_entry () {
    local -r gemfeed_dir="$1"; shift
    local -r gmi_file="$1"; shift
    local -r tmp_atom_file="$1"; shift

    log INFO "Generating Atom feed entry for $gmi_file"

    # Get HTML content for the feed
    local content="$(atomfeed::content "$gemfeed_dir/$gmi_file")"
    assert::not_empty content "$content"

    # Extract first heading as post title.
    local title=$(generate::extract_title "$gemfeed_dir/$gmi_file")
    assert::not_empty title "$title"

    # Extract first paragraph from Gemtext as the summary.
    local summary=$($SED -n '/^[A-Z]/ { p; q; }' "$gemfeed_dir/$gmi_file" | tr '"' "'")
    if [ -z "$summary" ]; then
        # No summary found, maybe there is only a quote...
        summary=$($SED -n '/^>/ { s/> *//; p; q; }' "$gemfeed_dir/$gmi_file" | tr '"' "'")
    fi
    assert::not_empty summary "$summary"

    # Extract the date from the file name.
    local date=$(head "$gemfeed_dir/$gmi_file" | $SED -n '/^> Published at / { s/.*Published at //; s/;.*//; p; }')
    if [ -z "$date" ]; then
        # Extract the date from the file.
        date=$($DATE $DATE_FORMAT --reference "$gemfeed_dir/$gmi_file")
        log WARN "No publishing date specified for $gmi_file, assuming $date"
        atomfeed::_insert_date "$date" "$gemfeed_dir/$gmi_file"

    else
        log INFO "Publishing date is $date"
    fi
    assert::not_empty publishing_date "$date"

    # Only the content is encoded already. Encode the other free text here, as e.g.
    # a bare & is invalid XML. All that html::encode generates is valid XML, too.
    local -r post_uri="gemini://$DOMAIN/gemfeed/$(html::encode "$gmi_file")"

    cat <<ATOMENTRY >> "$tmp_atom_file"
    <entry>
        <title>$(html::encode "$title")</title>
        <link href="$post_uri" />
        <id>$post_uri</id>
        <updated>$date</updated>
        <author>
            <name>$(html::encode "$AUTHOR")</name>
            <email>$(html::encode "$EMAIL")</email>
        </author>
        <summary>$(html::encode "$summary")</summary>
        <content type="xhtml">
            <div xmlns="http://www.w3.org/1999/xhtml">
                $content
            </div>
        </content>
    </entry>
ATOMENTRY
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

# Convert the Gemtext Atom feed to a HTML Atom feed by replacing .gmi
# extensions with .html and gemini:// with https:// protocol.
atomfeed::convert_to_html () {
    if [ ! -f "$CONTENT_BASE_DIR/gemtext/gemfeed/atom.xml" ]; then
        return
    fi

    log INFO 'Converting Gemtext Atom feed to HTML Atom feed'

    if [ ! -d "$CONTENT_BASE_DIR/html/gemfeed" ]; then
        mkdir -p "$CONTENT_BASE_DIR/html/gemfeed"
    fi

    $SED 's|.gmi |.html |g; s|.gmi"|.html"|g; s|.gmi</id>|.html</id>|g; s|gemini://|https://|g' \
        < "$CONTENT_BASE_DIR/gemtext/gemfeed/atom.xml" \
        > "$CONTENT_BASE_DIR/html/gemfeed/atom.xml.tmp"

    atomfeed::xmllint "$CONTENT_BASE_DIR/html/gemfeed/atom.xml.tmp" &&
    mv "$CONTENT_BASE_DIR/html/gemfeed/atom.xml.tmp" "$CONTENT_BASE_DIR/html/gemfeed/atom.xml"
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

# Generate a feed with an ampersand in all of its free text metadata, and test the
# cache of the content.
atomfeed::test () {
    local -r tmp_dir=$(mktemp -d)
    local -r gemfeed_dir="$tmp_dir/gemtext/gemfeed"

    mkdir -p "$gemfeed_dir"
    touch "$tmp_dir/gemtext/index.gmi"
    printf '%s\n' '# Tea & coffee' '' '> Published at 2024-01-01T00:00:00+00:00' '' \
        'Coffee & tea' > "$gemfeed_dir/2024-01-01-tea-&-coffee.gmi"

    # The config is readonly in this process, so use a new one to override it. An
    # empty config file makes it take all the other settings from the environment.
    env CONFIG_FILE_PATH=/dev/null CONTENT_BASE_DIR="$tmp_dir" SUBTITLE='Milk & sugar' \
        AUTHOR='Tea & Co' EMAIL='tea&co@example.org' "$0" --feed >/dev/null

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

    rm -rf "$tmp_dir"

    atomfeed::test::cache
}

# Check that the content of a post follows its edits despite the cache.
atomfeed::test::cache () {
    local -r tmp_dir=$(mktemp -d)
    local -r post="$tmp_dir/gemtext/post.gmi"
    local drink

    mkdir "$tmp_dir/gemtext"

    # Pin the time, so that ls -l shows no difference between these edits. This is
    # what happens to edits of the same size within one minute.
    for drink in Coffee Toffee; do
        echo "$drink" > "$post"
        touch -t 202401010000 "$post"
        assert::equals "$(atomfeed::content "$post")" "<span>$drink</span><br />"
    done

    # Negative: an unchanged post must still be served from the cache.
    echo 'From the cache' > "$tmp_dir/cache/post.gmi.atomcache"
    assert::equals "$(atomfeed::content "$post")" 'From the cache'

    # Reverting an edit must not bring up the incomplete content of an aborted run.
    echo Cocoa > "$post"
    ( set -e; html::fromgmi () { return 1; }; atomfeed::content "$post" )
    echo Toffee > "$post"
    assert::equals "$(atomfeed::content "$post")" '<span>Toffee</span><br />'

    # An edit while the content is being generated must be noticed the next time.
    echo Cocoa > "$post"
    ( html::fromgmi () { cat; echo Latte > "$post"; }; atomfeed::content "$post" >/dev/null )
    assert::equals "$(atomfeed::content "$post")" '<span>Latte</span><br />'

    rm -rf "$tmp_dir"
}
