# Most functions here run for each single line. So none of them starts a process, as this
# takes longer than everything else together. This includes pipes and $(...), for which
# Bash has to fork as well. That's why helper functions have their result in the variable
# REPLY. It's the one which is also the default of read.

# Convert special characters to their HTML codes. The result is in REPLY.
html::encode () {
    # Quote the codes: Since Bash 5.2, a bare & there means the text to be replaced
    REPLY=${1//&/"&amp;"}
    REPLY=${REPLY//</"&lt;"}
    REPLY=${REPLY//>/"&gt;"}
    REPLY=${REPLY//\'/"&#39;"}
}

# Convert the inline code of an encoded text, i.e. what is between two backticks. The
# result is in REPLY.
html::process_inline () {
    local rest="$1"; shift
    local code
    REPLY=''

    while [[ "$rest" == *\`*\`* ]]; do
        REPLY+="${rest%%\`*}"
        rest="${rest#*\`}"
        code="${rest%%\`*}"

        if [[ -z "$code" ]]; then
            # There is nothing in between, but the second one may begin some code
            REPLY+='`'
        else
            REPLY+="<span class='inlinecode'>$code</span>"
            rest="${rest#*\`}"
        fi
    done

    REPLY+="$rest"
}

# Convert a text with all what can be in it. The result is in REPLY.
html::encode_text () {
    html::encode "$1"
    html::process_inline "$REPLY"
}

# Make a HTML paragraph.
html::make_paragraph () {
    local -r text="$1"; shift

    if [ -n "$text" ]; then
        html::encode_text "$text"
        echo "<span>$REPLY</span><br />"
    else
        echo '<br />'
    fi
}

# XHTML IDs must begin with a letter. Keep ordinary heading anchors unchanged. The result
# is in REPLY.
html::internal_link_id () {
    generate::internal_link_id "$1"
    case "$REPLY" in
        [a-zA-Z]*) ;;
        '') REPLY=heading ;;
        *) REPLY="heading-$REPLY" ;;
    esac
}

# Make a HTML header.
html::make_heading () {
    local -r text="${1#* }"; shift
    local -r level="$1"; shift
    local id="${1:-}"

    if [ -z "$id" ]; then
        html::internal_link_id "$text"
        id="$REPLY"
    fi

    html::encode_text "$text"
    echo "<h${level} style='display: inline' id='${id}'>$REPLY</h${level}><br />"
}

# Make a HTML quotation
html::make_quote () {
    html::encode_text "${1#'> '}"
    echo "<span class='quote'>$REPLY</span><br />"
}

# Make a HTML image
html::make_img () {
    html::encode "$1"; shift
    local -r link="$REPLY"
    # No inline code here, as there can't be any tags in an attribute
    html::encode "$1"; shift
    local -r descr="$REPLY"

    if [ -z "$descr" ]; then
        echo "<a href='$link'><img alt='' src='$link' /></a><br />"
    else
        echo "<a href='$link'><img alt='$descr' title='$descr' src='$link' /></a><br />"
    fi
}

# Make a HTML hyperlink
html::make_link () {
    local link="$1"; shift
    local -r descr="$1"; shift

    if [[ "$link" != *'://'* ]]; then
        link=${link/.gmi/.html}
    fi

    local mastodon_verify=''
    if [[ "$link" = "$MASTODON_URI" ]]; then
        mastodon_verify=" rel='me'"
    fi

    html::encode "$link"
    local -r href="$REPLY"
    html::encode_text "${descr:-$link}"
    echo "<a class='textlink' href='$href'$mastodon_verify>$REPLY</a><br />"
}

html::theme () {
    local -r html_base_dir="$CONTENT_BASE_DIR/html"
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
            touch "$override_dest" # Empty override
        else
            cp "$override_source" "$override_dest"
        fi
    done < <(find "$html_base_dir" -mindepth 1 -maxdepth 1 -type d | $GREP -E -v '(\.git)')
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
# line is a border such as "+-----+-----+". Such blocks are
# column-aligned, so they must never be soft-wrapped by the browser (that
# garbles the alignment, see the uptime stats page); themes style
# pre.ascii-table to scroll horizontally instead.
html::is_ascii_table () {
    local -r first_line="${1%%$'\n'*}"; shift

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
    # Not echo, as it would take a text like -n for an option
    printf '%s\n' "$REPLY"
    echo '</pre>'
}

# Emit a <pre> block of the given language. This one can't do without a process.
html::source_highlight () {
    local -r bare_text="$1"; shift
    local language highlighted

    # Trim whitespace from language (handles cases like "``` ")
    read -r language <<< "$1"; shift

    if [[ -z "$language" || -z "$SOURCE_HIGHLIGHT" ]]; then
        html::bare_pre "$bare_text"
        return
    elif [[ "$language" == AUTO ]]; then
        log WARN "GNU Source Highlight auto detection not yet supported!"
        html::bare_pre "$bare_text"
        return
    fi

    # Build command safely to avoid empty args and word splitting
    local -a cmd=("$SOURCE_HIGHLIGHT" "--src-lang=$language" --out-format=xhtml)
    if [ -n "$SOURCE_HIGHLIGHT_CSS" ]; then
        cmd+=("--style-css-file=$SOURCE_HIGHLIGHT_CSS")
    fi

    if highlighted="$("${cmd[@]}" <<< "$bare_text" 2>/dev/null)"; then
        highlighted="${highlighted/<tt>/}"
        echo "${highlighted/<\/tt>/}"
    else
        # Fallback if source-highlight doesn't support the language
        html::bare_pre "$bare_text"
    fi
}

# Encode the text of a list element. The result is in REPLY.
html::list::encode () {
    local text="$1"; shift
    local indent=''

    # An arrow at the beginning of the list element indicates a ToC element
    if [[ "$text" != '⇢ '* ]]; then
        html::encode_text "$text"
        return
    fi

    # There is one arrow per heading level, and the first level needs no indentation
    text="${text#'⇢ '}"
    while [[ "$text" == '⇢ '* ]]; do
        text="${text#'⇢ '}"
        indent+='⇢ '
    done

    html::internal_link_id "$text"
    local -r id="$REPLY"
    html::encode_text "$text"
    REPLY="$indent<a href='#$id'>$REPLY</a>"
}

# Get an ID for a heading which no other one on the same page has. The caller has to
# provide the associative array heading_ids for them. The result is in REPLY.
html::_unique_heading_id () {
    html::internal_link_id "$1"
    local -r base_id="$REPLY"
    local -i number=1

    while [[ -n "${heading_ids[$REPLY]:-}" ]]; do
        number=$(( number + 1 ))
        REPLY="$base_id-$number"
    done
    heading_ids[$REPLY]=yes
}

# Convert one line of Gemtext to HTML, which is neither in a list nor in a bare block.
html::_line () {
    local -r line="$1"; shift
    local heading_marks

    case "$line" in
        '# '*|'## '*|'### '*)
            heading_marks="${line%% *}"
            html::_unique_heading_id "${line#* }"
            html::make_heading "$line" "${#heading_marks}" "$REPLY"
            ;;
        '> '*)
            html::make_quote "$line"
            ;;
        '=> '*)
            generate::make_link html "$line"
            ;;
        *)
            html::make_paragraph "$line"
            ;;
    esac
}

# Convert the list which begins at the current line (see html::fromgmi), and move on to
# its last line.
html::_list () {
    echo '<ul>'
    while [[ "${lines[i]:-}" == '* '* ]]; do
        html::list::encode "${lines[i]#'* '}"
        echo "<li>$REPLY</li>"
        i=$(( i + 1 ))
    done
    echo '</ul><br />'

    # A blank line which ends the list is a part of it, but anything else is content
    if [[ "${lines[i]:-}" == *[![:space:]]* ]]; then
        i=$(( i - 1 ))
    fi
}

# Convert the bare block which begins at the current line (see html::fromgmi), and move
# on to its last line. The end of the file also ends a block.
html::_bare_block () {
    local -r language="${lines[i]:3}"
    local text=''

    for (( i = i + 1; i < ${#lines[@]}; i++ )); do
        if [[ "${lines[i]}" == '```'* ]]; then
            break
        elif [ -z "$text" ]; then
            text="${lines[i]}"
        else
            text+=$'\n'"${lines[i]}"
        fi
    done

    html::source_highlight "$text" "$language"
}

# Convert Gemtext to HTML
html::fromgmi () {
    # The functions above work with these, too: all lines, the current one, and the IDs
    # of the headings so far.
    local -a lines
    local -i i
    local -A heading_ids=()

    mapfile -t lines
    for (( i = 0; i < ${#lines[@]}; i++ )); do
        case "${lines[i]}" in
            '* '*)
                html::_list
                ;;
            '```'*)
                html::_bare_block
                ;;
            *)
                html::_line "${lines[i]}"
                ;;
        esac
    done
}

html::test () {
    html::test::text
    html::test::inline_code
    html::test::links
    html::test::images
    html::test::headings
    html::test::toc
    html::test::bare_blocks
    html::test::ascii_tables
    html::test::highlighted_blocks
    html::test::list_end
    html::test::themes
}

html::test::text () {
    local line='Hello world! This is a paragraph.'
    assert::equals "$(html::make_paragraph "$line")" '<span>Hello world! This is a paragraph.</span><br />'

    line=''
    assert::equals "$(html::make_paragraph "$line")" '<br />'

    line='Foo &<>& Bar!'
    assert::equals "$(html::make_paragraph "$line")" '<span>Foo &amp;&lt;&gt;&amp; Bar!</span><br />'

    line='echo foo 2>&1'
    assert::equals "$(html::make_paragraph "$line")" '<span>echo foo 2&gt;&amp;1</span><br />'

    line="Don't encode &amp; \\1 once only"
    assert::equals "$(html::make_paragraph "$line")" \
        '<span>Don&#39;t encode &amp;amp; \1 once only</span><br />'

    line='> This is a quote'
    assert::equals "$(html::make_quote "$line")" "<span class='quote'>This is a quote</span><br />"

    line='> 1 > 0'
    assert::equals "$(html::make_quote "$line")" "<span class='quote'>1 &gt; 0</span><br />"
}

html::test::inline_code () {
    local -r begin="<span class='inlinecode'>"
    local -r end='</span>'

    html::process_inline 'Testing: `hello_world.sh --debug` :-) `another one`!'
    assert::equals "$REPLY" "Testing: ${begin}hello_world.sh --debug$end :-) ${begin}another one$end!"

    # Backticks which don't enclose anything must stay as they are
    html::process_inline 'One ` only'
    assert::equals "$REPLY" 'One ` only'
    html::process_inline '`foo` and `bar'
    assert::equals "$REPLY" "${begin}foo$end and \`bar"
    html::process_inline '``foo``'
    assert::equals "$REPLY" "\`${begin}foo$end\`"
    html::process_inline '``'
    assert::equals "$REPLY" '``'

    # All kinds of text can have inline code
    local -r code="${begin}a &amp; b$end"
    assert::equals "$(html::fromgmi <<< '`a & b`')" "<span>$code</span><br />"
    assert::equals "$(html::fromgmi <<< '> `a & b`')" "<span class='quote'>$code</span><br />"
    assert::equals "$(html::fromgmi <<< '=> foo `a & b`')" \
        "<a class='textlink' href='foo'>$code</a><br />"
    assert::equals "$(html::fromgmi <<< '# `a & b`')" \
        "<h1 style='display: inline' id='a--b'>$code</h1><br />"
    assert::equals "$(html::fromgmi <<< '* `a & b`')" "<ul>
<li>$code</li>
</ul><br />"
}

html::test::links () {
    MASTODON_URI=''

    local line='=> https://example.org'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://example.org'>https://example.org</a><br />"

    line="=> https://example.org/foo'bar?a=b&c=d"
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://example.org/foo&#39;bar?a=b&amp;c=d'>https://example.org/foo&#39;bar?a=b&amp;c=d</a><br />"

    line='=> index.html'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='index.html'>index.html</a><br />"

    line='=> ./foo.gmi'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='./foo.html'>./foo.html</a><br />"

    # Negative: there is no HTML file of a Gemtext file on another site
    line='=> gemini://example.org/foo.gmi Foo'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='gemini://example.org/foo.gmi'>Foo</a><br />"

    line='=> http://example.org Description of the link'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='http://example.org'>Description of the link</a><br />"

    # Any white space can separate the link from its description
    line=$'=>  http://example.org \t  Description  of the link'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='http://example.org'>Description  of the link</a><br />"

    # Test Mastodon verification.
    MASTODON_URI='https://fosstodon.org/@snonux'
    line='=> https://fosstodon.org/@snonux Me at Mastodon'
    assert::equals "$(generate::make_link html "$line")" \
        "<a class='textlink' href='https://fosstodon.org/@snonux' rel='me'>Me at Mastodon</a><br />"
    MASTODON_URI=''
}

html::test::images () {
    local line='=> http://example.org/image.png'
    assert::equals "$(generate::make_link html "$line")" \
        "<a href='http://example.org/image.png'><img alt='' src='http://example.org/image.png' /></a><br />"

    line='=> http://example.org/image.png Image description'
    assert::equals "$(generate::make_link html "$line")" \
        "<a href='http://example.org/image.png'><img alt='Image description' title='Image description' src='http://example.org/image.png' /></a><br />"

    # There can't be any tags in an attribute, so the backticks must stay
    line="=> ./a&b.png It's \`code\`"
    assert::equals "$(html::fromgmi <<< "$line")" \
        "<a href='./a&amp;b.png'><img alt='It&#39;s \`code\`' title='It&#39;s \`code\`' src='./a&amp;b.png' /></a><br />"
}

html::test::headings () {
    local line='# Header 1'
    local id='header-1'
    assert::equals "$(html::make_heading "$line" 1)" "<h1 style='display: inline' id='${id}'>Header 1</h1><br />"

    line='## Header 2'
    id='header-2'
    assert::equals "$(html::make_heading "$line" 2)" "<h2 style='display: inline' id='${id}'>Header 2</h2><br />"

    line='### Header 3'
    id='header-3'
    assert::equals "$(html::make_heading "$line" 3)" "<h3 style='display: inline' id='${id}'>Header 3</h3><br />"

    # Repeated headings and suffix collisions must not create duplicate IDs.
    local headings=$'# 123 examples\n## Repeat\n## Repeat\n## Repeat-2\n## !!!\n## !!!'
    local rendered_headings="$(html::fromgmi <<< "$headings")"
    assert::contains "$rendered_headings" "id='heading-123-examples'"
    assert::contains "$rendered_headings" "id='repeat-2'"
    assert::contains "$rendered_headings" "id='repeat-2-2'"
    assert::contains "$rendered_headings" "id='heading-2'"
    assert::equals "$(html::fromgmi <<< '## Repeat')" \
        "<h2 style='display: inline' id='repeat'>Repeat</h2><br />"
}

# Heading anchors and ToC links must share a valid XHTML ID.
html::test::toc () {
    html::internal_link_id '123 examples'
    assert::equals "$REPLY" 'heading-123-examples'
    html::internal_link_id '!!!'
    assert::equals "$REPLY" 'heading'
    html::list::encode '⇢ 123 examples'
    assert::equals "$REPLY" "<a href='#heading-123-examples'>123 examples</a>"

    # The level of the heading becomes the indentation
    html::list::encode "⇢ ⇢ ⇢ Tea & 'coffee'"
    assert::equals "$REPLY" "⇢ ⇢ <a href='#tea---coffee-'>Tea &amp; &#39;coffee&#39;</a>"
    # Negative: this is no ToC element
    html::list::encode 'Tea ⇢ coffee'
    assert::equals "$REPLY" 'Tea ⇢ coffee'
}

html::test::bare_blocks () {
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

    # Gemtext and options of echo have no meaning in there
    assert::equals "$(html::fromgmi <<< $'```\n-n\n```\n```\n* `a`\n=> b\n```')" '<pre>
-n
</pre>
<pre>
* `a`
=&gt; b
</pre>'
}

# ASCII tables get a class so themes can stop them from wrapping
html::test::ascii_tables () {
    local input_block='```
+-----+------+
| Pos | Host |
+-----+------+
```'
    local output_block="<pre class='ascii-table'>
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
}

html::test::highlighted_blocks () {
    # Trailing space after fence should not trigger source-highlight
    local input_block='``` 
code
```'
    local output_block='<pre>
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
        assert::equals "$(printf '%s' "$highlighted" | $GREP -c '<tt>\|</tt>' || true)" '0'

        # It must not be lost when there is no highlighting for a language
        assert::equals "$(html::fromgmi <<< $'```no-such-language\ncode\n```')" "$output_block"
    fi
}

# Verify all theme CSS files declare white-space: pre-wrap for pre blocks
html::test::themes () {
    local css_file
    while IFS= read -r css_file; do
        assert::contains "$(cat "$css_file")" 'white-space: pre-wrap'
    done < <( find ./extras/html/themes -mindepth 2 -maxdepth 2 -name style.css | sort )
}

# Whatever follows a list must neither get lost nor become a part of it.
html::test::list_end () {
    local -r list='<ul>
<li>foo</li>
</ul><br />'

    # Only the blank line which ends a list has no output of its own
    assert::equals "$(html::fromgmi <<< $'* foo\n\nbar')" "$list
<span>bar</span><br />"
    assert::equals "$(html::fromgmi <<< $'* foo\n \nbar')" "$list
<span>bar</span><br />"
    assert::equals "$(html::fromgmi <<< $'* foo\n\n\nbar')" "$list
<br />
<span>bar</span><br />"

    assert::equals "$(html::fromgmi <<< $'* foo\nbar')" "$list
<span>bar</span><br />"
    assert::equals "$(html::fromgmi <<< $'* foo\n## Bar')" "$list
<h2 style='display: inline' id='bar'>Bar</h2><br />"
    # A lost fence would turn the rest of the page inside out
    assert::equals "$(html::fromgmi <<< $'* foo\n```\nbar\n```\nbaz')" "$list
<pre>
bar
</pre>
<span>baz</span><br />"

    # The end of the file ends a list and a bare block, too
    assert::equals "$(html::fromgmi <<< '* foo')" "$list"
    assert::equals "$(printf '* foo\n* bar' | html::fromgmi)" '<ul>
<li>foo</li>
<li>bar</li>
</ul><br />'
    assert::equals "$(html::fromgmi <<< $'```\nfoo')" '<pre>
foo
</pre>'
}
