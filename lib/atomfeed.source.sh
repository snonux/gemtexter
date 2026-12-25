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
    elif generate::is_any_newer "${cache_file_path}.info" "$SOURCE_HIGHLIGHT_CSS" \
        ./lib/{atomfeed,generate,html}.source.sh; then
        # The post is the same, but not what is made from it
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

    # sed: Remove the link back to the main site, a feed has no such site around it
    html::fromgmi < <($SED -E '/^=> \.\.\/? .*[Bb]ack to (the )?main site/d' "$gmi_file_path") |
    atomfeed::_absolute_links |
    tee "$cache_file_path"

    echo "$checksum" > "${cache_file_path}.info"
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
    html::encode "$SUBTITLE"
    cat <<ATOMHEADER > "$atom_file.tmp"
<?xml version="1.0" encoding="utf-8"?>
<feed xmlns="http://www.w3.org/2005/Atom">
    <updated>$($DATE $DATE_FORMAT)</updated>
    <title>$DOMAIN feed</title>
    <subtitle>$REPLY</subtitle>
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
    generate::extract_title "$gemfeed_dir/$gmi_file"
    local title="$REPLY"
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
    html::encode "$gmi_file"
    local -r post_uri="gemini://$DOMAIN/gemfeed/$REPLY"
    html::encode "$title"
    title="$REPLY"
    html::encode "$summary"
    summary="$REPLY"
    html::encode "$AUTHOR"
    local -r author_name="$REPLY"
    html::encode "$EMAIL"
    local -r author_email="$REPLY"

    cat <<ATOMENTRY >> "$tmp_atom_file"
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
    if [ ! -f "$CONTENT_BASE_DIR/gemtext/gemfeed/atom.xml" ]; then
        return
    fi

    log INFO 'Converting Gemtext Atom feed to HTML Atom feed'

    if [ ! -d "$CONTENT_BASE_DIR/html/gemfeed" ]; then
        mkdir -p "$CONTENT_BASE_DIR/html/gemfeed"
    fi

    atomfeed::_links_to_html \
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

    atomfeed::test::links
    atomfeed::test::cache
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

    local -r content="$(atomfeed::content "$post")"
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

    # A new version of Gemtexter may make something else from an unchanged post.
    touch -t 197001010000 "$tmp_dir/cache/post.gmi.atomcache.info"
    assert::equals "$(atomfeed::content "$post")" '<span>Toffee</span><br />'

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
