# Make a Markdown image.
md::make_img () {
    local link="$1"; shift
    local descr="$1"; shift

    if [ -z "$descr" ]; then
        echo "[![$link]($link)]($link)  "
    else
        echo "[![$descr]($link \"$descr\")]($link)  "
    fi
}

# Make a Markdown hyperlink.
md::make_link () {
    local link="$1"; shift
    local descr="$1"; shift

    if ! $GREP -F -q '://' <<< "$link"; then
        link=${link/.gmi/.md}
    fi
    if [[ -z "$descr" ]]; then
        descr="$link"
    fi

    echo "[$descr]($link)  "
}

md::make_toc_link () {
    local -r descr="$1"; shift
    local -r text="$($SED -E 's/⇢ //g' <<< "$descr")"
    echo "[$descr](#$(generate::internal_link_id "$text"))"
}

# Convert Gemtext to Markdown.
md::fromgmi () {
    local is_bare=no

    while IFS='' read -r line || [[ -n "$line" ]]; do
        # Bare blocks are Markdown already. Whatever looks like a link in there
        # (e.g. the output of irb) is not one.
        if [[ "$line" == '```'* ]]; then
            [[ "$is_bare" == yes ]] && is_bare=no || is_bare=yes
        elif [[ "$is_bare" == yes ]]; then
            printf '%s\n' "$line"
            continue
        fi

        case "$line" in
            '=> '*)
                generate::make_link md "$line"
                ;;
            '* ⇢'*)
                echo -n '* '
                md::make_toc_link "${line/\* /}"
                ;;
            *)
                # Not echo, as it would swallow lines such as '-n'
                printf '%s\n' "$line"
                ;;
        esac
    done
}

# Test the Markdown package.
md::test () {
    local line='=> https://example.org'
    assert::equals "$(generate::make_link md "$line")" \
        '[https://example.org](https://example.org)  '

    line='=> index.md'
    assert::equals "$(generate::make_link md "$line")" \
        '[index.md](index.md)  '

    line='=> http://example.org Description of the link'
    assert::equals "$(generate::make_link md "$line")" \
        '[Description of the link](http://example.org)  '

    line='=> http://example.org/image.png'
    assert::equals "$(generate::make_link md "$line")" \
        '[![http://example.org/image.png](http://example.org/image.png)](http://example.org/image.png)  '

    line='=> http://example.org/image.png Image description'
    assert::equals "$(generate::make_link md "$line")" \
        '[![Image description](http://example.org/image.png "Image description")](http://example.org/image.png)  '

    # Bare blocks must be left alone
    local -r block=$'```\n=> foo.gmi bar\n* ⇢ baz\n```'
    assert::equals "$(md::fromgmi <<< "$block")" "$block"
    assert::equals "$(md::fromgmi <<< "$block"$'\n=> foo.gmi bar')" "$block"$'\n[bar](foo.md)  '

    # Neither echo options nor a missing newline at the end may eat a line
    assert::equals "$(printf -- '-n\nfoo' | md::fromgmi)" $'-n\nfoo'
}
