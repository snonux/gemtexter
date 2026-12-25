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

    # Files may lack a newline at their end, read fails for such a last line
    while IFS='' read -r line || [[ -n "$line" ]]; do
        # Bare blocks are the same in Markdown. A => in there is no link but e.g.
        # the output of a program.
        if [[ "$line" == '```'* ]]; then
            if [[ "$is_bare" == yes ]]; then is_bare=no; else is_bare=yes; fi
        fi
        if [[ "$is_bare" == yes ]]; then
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
                # Not echo, as it would take a line like -n for an option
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

    # Bare blocks must stay as they are, other than the same lines around them
    assert::equals "$(md::fromgmi <<< $'=> a.gmi A\n```\n=> main\n* ⇢ Foo\n```\n* ⇢ Foo')" \
        $'[A](a.md)  \n```\n=> main\n* ⇢ Foo\n```\n* [⇢ Foo](#foo)'

    # All kinds of lines must make it to the output
    assert::equals "$(md::fromgmi <<< '-n')" '-n'
    assert::equals "$(printf 'foo\nbar' | md::fromgmi)" $'foo\nbar'
}
