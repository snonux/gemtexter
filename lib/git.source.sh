
git::_content_dirs_in_git () {
    find "$CONTENT_BASE_DIR" -maxdepth 1 -mindepth 1 -type d |
    while read -r content_dir; do
        if [ -d "$content_dir/.git" ]; then
            echo "$content_dir"
        fi
    done
}

git::add_all () {
    local message="$1"; shift
    if [ -z "$message" ]; then
        message='Update content'
    fi

    while read -r content_dir; do
        log INFO "Adding content from $content_dir to git"
        git::_add_all "$message" "$content_dir"
    done < <(git::_content_dirs_in_git)
}

git::_add_all () {
    local -r message="$1"; shift
    local -r content_dir="$1"; shift
    local -r format="$(basename "$content_dir")"

    # This includes deleted files, but not the ignored ones
    git -C "$content_dir" add --all
    if git -C "$content_dir" commit -m "$message for $format"; then
        return
    elif git -C "$content_dir" diff --cached --quiet; then
        # Without any changes, git commit also fails
        log INFO 'Nothing new to be added'
    else
        log ERROR "Unable to commit the changes in $content_dir"
        return 1
    fi
}

git::sync_all () {
    git::_content_dirs_in_git | while read -r content_dir; do
        log INFO "Synchronizing content from $content_dir with remote git"
        git::_sync_all "$content_dir"
    done
}

git::_sync_all () {
    local -r content_dir="$1"; shift
    cd "$content_dir" || log PANIC "Unable to chdir to $content_dir"

    git pull
    git push
    git status

    cd -
}

git::test () {
    if ! git --version &>/dev/null; then
        log WARN 'Skipping the Git tests as there is no "git" command'
        return
    fi

    local -r tmp_dir=$(mktemp -d)
    local -r repo="$tmp_dir/gemtext"
    local file

    generate::test::_make_site "$tmp_dir"
    git::test::_make_repo "$repo"

    git::test::_add "$tmp_dir" 'New post'
    assert::equals "$(git -C "$repo" ls-files)" '.gitignore
bar.gmi
foo.gmi'
    assert::equals "$(git -C "$repo" log --format=%s)" 'New post for gemtext'

    # A new, a changed, and a deleted file, and only one commit for all of them
    mkdir "$repo/a dir"
    for file in 'a dir/a file.gmi' foo.gmi; do
        echo Changed >> "$repo/$file"
    done
    rm "$repo/bar.gmi"
    git::test::_add "$tmp_dir" ''
    assert::equals "$(git -C "$repo" show --name-status --format=%s)" 'Update content for gemtext

A	a dir/a file.gmi
D	bar.gmi
M	foo.gmi'

    # Without any changes, there is nothing to be committed. But this is no failure.
    assert::equals "$(git::test::_add "$tmp_dir" '' && echo ok)" ok
    assert::equals "$(git -C "$repo" rev-list --count HEAD)" 2

    # But it is one if there are changes, as nobody would publish them
    printf '#!/bin/sh\nexit 1\n' > "$repo/.git/hooks/pre-commit"
    chmod +x "$repo/.git/hooks/pre-commit"
    echo Changed >> "$repo/foo.gmi"
    assert::equals "$(git::test::_add "$tmp_dir" '' || echo failed)" failed

    rm -rf "$tmp_dir"
}

# Make a repository of the given directory, with a file which Git has to ignore.
git::test::_make_repo () {
    local -r repo="$1"; shift

    git -C "$repo" init --quiet
    git -C "$repo" config user.name Test
    git -C "$repo" config user.email test@example.org
    # Don't let the test ask for a passphrase
    git -C "$repo" config commit.gpgsign false
    echo '*.ignored' > "$repo/.gitignore"
    touch "$repo/foo.ignored"
}

git::test::_add () {
    CONFIG_FILE_PATH="$1/gemtexter.conf" GIT_COMMIT_MESSAGE="$2" "$0" --git-add >/dev/null 2>&1
}
