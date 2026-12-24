# Convert specia characters to their HTML codes
html::encode () {
    $SED '
        s|\&|\&amp;|g;
        s|<|\&lt;|g;
        s|>|\&gt;|g;
        s|'\''|\&#39;|g;
    ' <<< "$@"
}

# Like html::encode but keep the quotes, for text outside of attributes.
html::encode_text () {
    $SED 's|\&|\&amp;|g; s|<|\&lt;|g; s|>|\&gt;|g;' <<< "$@"
}

# Escape characters which are special in the replacement part of a sed s|||
html::_sed_escape () {
    $SED 's/[|&\\]/\\&/g' <<< "$1"
}

# Expand the placeholders of a header or footer read from stdin. The title comes
# last, so that anything looking like a placeholder in there isn't expanded.
html::expand_placeholders () {
    local -r title="$(html::encode_text "$1")"; shift
    local -r current_page="$1"; shift
    local -r stylesheet="$1"; shift
    local -r stylesheet_override="$1"; shift
    local -r script="$1"; shift

    $SED "s|%%DOMAIN%%|$(html::_sed_escape "$DOMAIN")|g;
          s|%%GEMTEXTER%%|$(html::_sed_escape "$GEMTEXTER")|g;
          s|%%MARKDOWN_BASE_URI%%|$(html::_sed_escape "$MARKDOWN_BASE_URI")|g;
          s|%%CURRENT_PAGE%%|$(html::_sed_escape "$current_page")|g;
          s|%%STYLESHEET%%|$(html::_sed_escape "$stylesheet")|g;
          s|%%STYLESHEET_OVERRIDE%%|$(html::_sed_escape "$stylesheet_override")|g;
          s|%%SCRIPT%%|$(html::_sed_escape "$script")|g;
          s|%%TITLE%%|$(html::_sed_escape "$title")|g;"
}

# Make a HTML paragraph.
html::make_paragraph () {
    local -r text="$1"; shift

    if [ -n "$text" ]; then
        echo "<span>$(html::encode "$text")</span><br />"
    else
        echo '<br />'
    fi
}

# XHTML IDs must begin with a letter. Keep ordinary heading anchors unchanged.
html::internal_link_id () {
    local id="$(generate::internal_link_id "$1")"
    case "$id" in
        [a-zA-Z]*) ;;
        '') id=heading ;;
        *) id="heading-$id" ;;
    esac
    echo "$id"
}

# Make a HTML header.
html::make_heading () {
    local -r text=$($SED -E 's/^#+ //' <<< "$1"); shift
    local -r level="$1"; shift
    local -r id="${1:-$(html::internal_link_id "$text")}"

    echo "<h${level} style='display: inline' id='${id}'>$(html::encode "$text")</h${level}><br />"
}

# Make a HTML quotation
html::make_quote () {
    local -r quote="${1/> }"
    echo "<span class='quote'>$(html::encode "$quote")</span><br />"
}

# Make a HTML image
html::make_img () {
    local link="$(html::encode "$1")"; shift
    local descr="$1"; shift

    if [ -z "$descr" ]; then
        echo "<a href='$link'><img alt='' src='$link' /></a><br />"
    else
        echo "<a href='$link'><img alt='$descr' title='$descr' src='$link' /></a><br />"
    fi
}

# Make a HTML hyperlink
html::make_link () {
    local link="$1"; shift
    local descr="$1"; shift

    if ! $GREP -F -q '://' <<< "$link"; then
        link=${link/.gmi/.html}
    fi

    if [[ -z "$descr" ]]; then
        descr="$(html::encode_text "$link")"
    fi

    local mastodon_verify=''
    if [[ "$link" = "$MASTODON_URI" ]]; then
        mastodon_verify=" rel='me'"
    fi

    echo "<a class='textlink' href='$(html::encode "$link")'$mastodon_verify>$descr</a><br />"
}

html::process_inline () {
    $SED -E "s|\`([^\`]+)\`|<span class='inlinecode'>\\1</span>|g"
}

html::theme () {
    local -r html_base_dir="$CONTENT_BASE_DIR/html"
    mkdir -p "$html_base_dir"
    log INFO "Installing theme $HTML_THEME_DIR"

    html::theme::styles "$html_base_dir"
    html::theme::webfonts "$html_base_dir"
    html::theme::scripts "$html_base_dir"
}

html::theme::styles () {
    local -r html_base_dir="$1"; shift
    log INFO 'Installing theme CSS files'

    cp "$HTML_CSS_STYLE" "$html_base_dir/"
    while read -r section_dir; do
        local override_source="$HTML_THEME_DIR/style-$(basename "$section_dir")-override.css"
        local override_dest="$section_dir/style-override.css"
        if [ ! -f "$override_source" ]; then
            # Truncate it, as there may still be the override of another theme
            : > "$override_dest"
        else
            cp "$override_source" "$override_dest"
        fi
    done < <(find "$html_base_dir" -mindepth 1 -maxdepth 1 -type d ! -name '*.git*')
}

# Install theme webfonts, copying each configured font to the HTML output dir.
# Uses ${VAR:-} to safely handle potentially unset webfont variables under set -u.
html::theme::webfonts () {
    local -r html_base_dir="$1"; shift
    log INFO 'Installing theme webfonts'

    if [ -f "${HTML_WEBFONT_TEXT:-}" ]; then
        cp "$HTML_WEBFONT_TEXT" "$html_base_dir/text.ttf"
    fi

    if [ -f "${HTML_WEBFONT_HEADING:-}" ]; then
        cp "$HTML_WEBFONT_HEADING" "$html_base_dir/heading.ttf"
    elif [ -f "${HTML_WEBFONT_TEXT:-}" ]; then
        cp "$HTML_WEBFONT_TEXT" "$html_base_dir/heading.ttf"
    fi

    if [ -f "${HTML_WEBFONT_CODE:-}" ]; then
        cp "$HTML_WEBFONT_CODE" "$html_base_dir/code.ttf"
    fi

    if [ -f "${HTML_WEBFONT_HANDNOTES:-}" ]; then
        cp "$HTML_WEBFONT_HANDNOTES" "$html_base_dir/handnotes.ttf"
    fi

    if [ -f "${HTML_WEBFONT_TYPEWRITER:-}" ]; then
        cp "$HTML_WEBFONT_TYPEWRITER" "$html_base_dir/typewriter.ttf"
    fi
}

html::theme::scripts () {
    local -r html_base_dir="$1"; shift
    log INFO 'Installing theme JavaScript files'

    if [ -f "${HTML_JS_SCRIPT:-}" ]; then
        cp "$HTML_JS_SCRIPT" "$html_base_dir/$(basename "$HTML_JS_SCRIPT")"
    fi
}

# Tell whether a preformatted block is an ASCII/box table, i.e. its first
# non-blank line is a border such as "+-----+-----+". Such blocks are
# column-aligned, so they must never be soft-wrapped by the browser (that
# garbles the alignment, see the uptime stats page); themes style
# pre.ascii-table to scroll horizontally instead.
html::is_ascii_table () {
    local -r bare_text="$1"; shift
    local first_line

    first_line="$($SED -n '/[^[:space:]]/ { p; q; }' <<< "$bare_text")"
    [[ "$first_line" =~ ^[[:space:]]*\+[-=+]+\+[[:space:]]*$ ]]
}

# Emit a bare (non-highlighted) <pre> block, tagging ASCII tables with a class
html::bare_pre () {
    local -r bare_text="$1"; shift

    if html::is_ascii_table "$bare_text"; then
        echo "<pre class='ascii-table'>"
    else
        echo '<pre>'
    fi
    html::encode "$bare_text"
    echo '</pre>'
}

html::source_highlight () {
    local -r bare_text="$1"; shift
    local -r language="$1"; shift

    # Trim whitespace from language (handles cases like "``` ")
    local -r lang_trimmed="$($SED -E 's/^ +| +$//g' <<< "$language")"

    if [[ -z "$lang_trimmed" || -z "$SOURCE_HIGHLIGHT" ]]; then
        html::bare_pre "$bare_text"
    else
        if [[ "$lang_trimmed" == "AUTO" ]]; then
            log WARN "GNU Source Highlight auto detection not yet supported!"
            html::bare_pre "$bare_text"
        else
            # Build command safely to avoid empty args and word splitting
            local -a cmd=("$SOURCE_HIGHLIGHT" "--src-lang=$lang_trimmed" --out-format=xhtml)
            if [ -n "$SOURCE_HIGHLIGHT_CSS" ]; then
                cmd+=("--style-css-file=$SOURCE_HIGHLIGHT_CSS")
            fi
            if ! "${cmd[@]}" <<< "$bare_text" 2>/dev/null | $SED 's|<tt>||; s|</tt>||;'; then
                # Fallback if source-highlight doesn't support the language
                html::bare_pre "$bare_text"
            fi
        fi
    fi
}

# Add a suffix to an ID when it's in the given associative array already. Returns
# it via the variable unique_id, as a sub-shell couldn't update the array.
html::_make_unique () {
    local -n _ids="$1"; shift
    local -r base_id="$1"; shift
    local -i number=1

    unique_id="$base_id"
    while [[ -n "${_ids[$unique_id]:-}" ]]; do
        number=$(( number + 1 ))
        unique_id="$base_id-$number"
    done
    _ids["$unique_id"]=yes
}

# Set unique_id to the ID of the heading an element of a ToC links to.
html::list::_toc_id () {
    local text="$1"; shift
    while [[ "$text" == '⇢ '* ]]; do
        text="${text#⇢ }"
    done
    html::_make_unique toc_ids "$(html::internal_link_id "$text")"
}

# Encode a list element. The ID is only required for elements of a ToC with
# repeated headings.
html::list::encode () {
    local text="$1"; shift
    local -r toc_id="${1:-}"

    if [[ "$text" != '⇢ '* ]]; then
        # No ToC
        html::encode "$text"
        return
    fi

    local -i toc_indent=0

    # If there's a . (dot) in the liste element, it then indicates a ToC element
    while [[ "$text" == '⇢ '* ]]; do
        text="$($SED 's/⇢ //' <<< "$text")"
        : $(( toc_indent++ ))
    done

    while [ $toc_indent -ge 2 ]; do
        echo -n '⇢ '
        : $(( toc_indent-- ))
    done

    local -r id="${toc_id:-$(html::internal_link_id "$text")}"
    echo "<a href='#$id'>$(html::encode "$text")</a>"
}

# Convert Gemtext to HTML
#
# Nothing of the input may get lost: a line directly following a list is still
# rendered, leading blank lines of a bare block are kept, a missing newline at
# the end of the file is fine, and a list or bare block still open at the end of
# the file gets closed.
html::fromgmi () {
    local is_list=no
    local is_bare=no
    local bare_text=''
    local is_bare_empty=yes
    local language=''
    # shellcheck disable=SC2034 # Used by html::_make_unique
    local -A heading_ids=()
    # Same, but of the headings linked by the current list. A ToC has all headings
    # in the same order, so that results into the same IDs.
    local -A toc_ids=()
    local unique_id=''
    local heading_marks=''

    while IFS='' read -r line || [[ -n "$line" ]]; do
        if [[ "$is_list" == yes ]]; then
            if [[ "$line" == '* '* ]]; then
                unique_id=''
                [[ "$line" != '* ⇢ '* ]] || html::list::_toc_id "${line/\* /}"
                echo "<li>$(html::list::encode "${line/\* /}" "$unique_id")</li>" | html::process_inline
                continue
            fi
            is_list=no
            echo "</ul><br />"
            # The blank line ending a list is already covered by the line break
            # above. Any other line is content and still has to be rendered.
            if [[ -z "$line" ]]; then
                continue
            fi

        elif [[ "$is_bare" == yes ]]; then
            if [[ "$line" == '```'* ]]; then
                html::source_highlight "$bare_text" "$language"
                is_bare=no
                bare_text=''
                is_bare_empty=yes
                language=''
            elif [[ "$is_bare_empty" == yes ]]; then
                # Don't test for an empty bare_text here, it is also empty after
                # a leading blank line, which would then get lost.
                bare_text="$line"
                is_bare_empty=no
            else
                bare_text="$bare_text
$line"
            fi
            continue
        fi

        case "$line" in
            '* '*)
                is_list=yes
                # shellcheck disable=SC2034 # Used by html::_make_unique
                toc_ids=()
                unique_id=''
                [[ "$line" != '* ⇢ '* ]] || html::list::_toc_id "${line/\* /}"
                echo "<ul>"
                echo "<li>$(html::list::encode "${line/\* /}" "$unique_id")</li>" | html::process_inline
                ;;
            '```'*)
                # Extract language after the opening backticks and trim spaces
                language=$($SED -E 's/^```\s*//; s/\s+$//' <<< "$line")
                is_bare=yes
                ;;
            '# '*|'## '*|'### '*)
                heading_marks="${line%% *}"
                html::_make_unique heading_ids "$(html::internal_link_id "${line#* }")"
                html::make_heading "$line" "${#heading_marks}" "$unique_id" | html::process_inline
                ;;
            '> '*)
                html::make_quote "$line" | html::process_inline
                ;;
            '=> '*)
                generate::make_link html "$line" | html::process_inline
                ;;
            *)
                html::make_paragraph "$line" | html::process_inline
                ;;
        esac
    done

    if [[ "$is_list" == yes ]]; then
        echo "</ul><br />"
    elif [[ "$is_bare" == yes ]]; then
        html::source_highlight "$bare_text" "$language"
    fi
}

html::test () {
    local line='Hello world! This is a paragraph.'
    assert::equals "$(html::make_paragraph "$line")" "<span>Hello world! This is a paragraph.</span><br />"

    line=''
    assert::equals "$(html::make_paragraph "$line")" '<br />'

    line='Foo &<>& Bar!'
    assert::equals "$(html::make_paragraph "$line")" "<span>Foo &amp;&lt;&gt;&amp; Bar!</span><br />"

    line='echo foo 2>&1'
    assert::equals "$(html::make_paragraph "$line")" "<span>echo foo 2&gt;&amp;1</span><br />"

    line='# Header 1'
    local id='header-1'
    assert::equals "$(html::make_heading "$line" 1)" "<h1 style='display: inline' id='${id}'>Header 1</h1><br />"

    line='## Header 2'
    id='header-2'
    assert::equals "$(html::make_heading "$line" 2)" "<h2 style='display: inline' id='${id}'>Header 2</h2><br />"

    line='### Header 3'
    id='header-3'
    assert::equals "$(html::make_heading "$line" 3)" "<h3 style='display: inline' id='${id}'>Header 3</h3><br />"

    line='> This is a quote'
    assert::equals "$(html::make_quote "$line")" "<span class='quote'>This is a quote</span><br />"
    MASTODON_URI=''

    line='Hello world! This is a paragraph.'
    assert::equals "$(html::make_paragraph "$line")" '<span>Hello world! This is a paragraph.</span><br />'

    line=''
    assert::equals "$(html::make_paragraph "$line")" '<br />'

    line='Foo &<>& Bar!'
    assert::equals "$(html::make_paragraph "$line")" '<span>Foo &amp;&lt;&gt;&amp; Bar!</span><br />'

    line='echo foo 2>&1'
    assert::equals "$(html::make_paragraph "$line")" '<span>echo foo 2&gt;&amp;1</span><br />'

    line='> This is a quote'
    assert::equals "$(html::make_quote "$line")" "<span class='quote'>This is a quote</span><br />"

    line='Testing: `hello_world.sh --debug` :-) `another one`!'
    assert::equals "$(echo "$line" | html::process_inline)" \
        "Testing: <span class='inlinecode'>hello_world.sh --debug</span> :-) <span class='inlinecode'>another one</span>!"

    line='=> https://example.org'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://example.org'>https://example.org</a><br />"

    line="=> https://example.org/foo'bar"
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://example.org/foo&#39;bar'>https://example.org/foo'bar</a><br />"

    # Query strings must not break the XHTML
    line='=> https://example.org/?a=1&b=2'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://example.org/?a=1&amp;b=2'>https://example.org/?a=1&amp;b=2</a><br />"

    line='=> ./a&b.png'
    assert::equals "$(generate::make_link html "$line")" \
        "<a href='./a&amp;b.png'><img alt='' src='./a&amp;b.png' /></a><br />"

    # Titles may contain anything, including what's special to sed
    assert::equals "$(html::expand_placeholders 'R&D | <b> \1 %%SCRIPT%%' /p s.css o.css '' \
        <<< '%%TITLE%%,%%CURRENT_PAGE%%,%%STYLESHEET%%,%%STYLESHEET_OVERRIDE%%,%%SCRIPT%%,%%DOMAIN%%')" \
        "R&amp;D | &lt;b&gt; \\1 %%SCRIPT%%,/p,s.css,o.css,,$DOMAIN"

    line='=> index.html'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='index.html'>index.html</a><br />"

    line='=> http://example.org Description of the link'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='http://example.org'>Description of the link</a><br />"

    # Test Mastodon verification.
    MASTODON_URI='https://fosstodon.org/@snonux'
    line='=> https://fosstodon.org/@snonux Me at Mastodon'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://fosstodon.org/@snonux' rel='me'>Me at Mastodon</a><br />"
    MASTODON_URI=''

    line='=> http://example.org/image.png'
    assert::equals "$(generate::make_link html "$line")" \
        "<a href='http://example.org/image.png'><img alt='' src='http://example.org/image.png' /></a><br />"

    line='=> http://example.org/image.png Image description'
    assert::equals "$(generate::make_link html "$line")" \
        "<a href='http://example.org/image.png'><img alt='Image description' title='Image description' src='http://example.org/image.png' /></a><br />"

    # Heading anchors and ToC links must share a valid XHTML ID.
    assert::equals "$(html::internal_link_id '123 examples')" 'heading-123-examples'
    assert::equals "$(html::internal_link_id '!!!')" 'heading'
    assert::equals "$(html::list::encode '⇢ 123 examples')" \
        "<a href='#heading-123-examples'>123 examples</a>"

    # Repeated headings and suffix collisions must not create duplicate IDs.
    local headings=$'# 123 examples\n## Repeat\n## Repeat\n## Repeat-2\n## !!!\n## !!!'
    local rendered_headings="$(html::fromgmi <<< "$headings")"
    assert::contains "$rendered_headings" "id='heading-123-examples'"
    assert::contains "$rendered_headings" "id='repeat-2'"
    assert::contains "$rendered_headings" "id='repeat-2-2'"
    assert::contains "$rendered_headings" "id='heading-2'"
    assert::equals "$(html::fromgmi <<< '## Repeat')" \
        "<h2 style='display: inline' id='repeat'>Repeat</h2><br />"

    # Each ToC element links to its own heading, in every list
    rendered_headings="$(html::fromgmi <<< $'* ⇢ Foo\n* ⇢ ⇢ Foo\n\n# Foo\n## Foo\n* ⇢ Foo')"
    assert::equals "$($GREP -c "href='#foo'" <<< "$rendered_headings")" 2
    assert::equals "$($GREP -c "href='#foo-2'" <<< "$rendered_headings")" 1

    # Verify all theme CSS files declare white-space: pre-wrap for pre blocks
    local css_file
    while IFS= read -r css_file; do
        assert::contains "$(cat "$css_file")" 'white-space: pre-wrap'
    done < <( find ./extras/html/themes -mindepth 2 -maxdepth 2 -name style.css | sort )

    local input_block='```
this
    is
      a
       bare block
```'

    local output_block='<pre>
this
    is
      a
       bare block
</pre>'

    assert::equals "$(html::fromgmi <<< "$input_block")" "$output_block"

    # ASCII tables get a class so themes can stop them from wrapping
    input_block='```
+-----+------+
| Pos | Host |
+-----+------+
```'
    output_block="<pre class='ascii-table'>
+-----+------+
| Pos | Host |
+-----+------+
</pre>"

    assert::equals "$(html::fromgmi <<< "$input_block")" "$output_block"

    # Negative: a block starting with '+' that is no table border (e.g. a
    # diff) must stay a plain <pre>
    input_block='```
+ added line
| not a table
```'
    output_block='<pre>
+ added line
| not a table
</pre>'

    assert::equals "$(html::fromgmi <<< "$input_block")" "$output_block"

    # A line directly following a list must not get lost, no matter its type
    assert::equals "$(html::fromgmi <<< $'* foo\nbar')" \
        $'<ul>\n<li>foo</li>\n</ul><br />\n<span>bar</span><br />'
    assert::equals "$(html::fromgmi <<< $'* foo\n```\n* bar\n```')" \
        $'<ul>\n<li>foo</li>\n</ul><br />\n<pre>\n* bar\n</pre>'
    # ... but a blank one only ends the list
    assert::equals "$(html::fromgmi <<< $'* foo\n\nbar')" \
        $'<ul>\n<li>foo</li>\n</ul><br />\n<span>bar</span><br />'

    # Leading blank lines of a bare block are part of its content
    assert::equals "$(html::fromgmi <<< $'```\n\n\nfoo\n```')" $'<pre>\n\n\nfoo\n</pre>'

    # Input ending without a newline, or within a list or a bare block
    assert::equals "$(printf 'foo\nbar' | html::fromgmi)" \
        $'<span>foo</span><br />\n<span>bar</span><br />'
    assert::equals "$(html::fromgmi <<< '* foo')" $'<ul>\n<li>foo</li>\n</ul><br />'
    assert::equals "$(html::fromgmi <<< $'```\nfoo')" $'<pre>\nfoo\n</pre>'

    # Trailing space after fence should not trigger source-highlight
    input_block='``` 
code
```'
    output_block='<pre>
code
</pre>'
    assert::equals "$(html::fromgmi <<< "$input_block")" "$output_block"

    if [ -n "$SOURCE_HIGHLIGHT" ]; then
        input_block='```bash
if [ -z $foo ]; then
    echo $foo
fi
```'
        local highlighted="$(html::fromgmi <<< "$input_block")"
        assert::contains "$highlighted" 'GNU source-highlight'
        assert::contains "$highlighted" '<span style='
        assert::equals "$(printf '%s' "$highlighted" | $GREP -c '<font' || true)" '0'
    fi
}
