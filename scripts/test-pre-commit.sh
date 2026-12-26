#!/bin/sh
# Self-test of the hook before a commit (scripts/hooks/pre-commit), with real commits in a temporary
# repo that has the hook, the two checks and core.hooksPath set. What each rule finds is tested in
# test-check-rules.sh and test-check-forbidden.sh.
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

fail() {
    echo "FAIL: $1"
    exit 1
}

# Nobody's own Git settings, such as signed commits or a hooks folder of their own.
GIT_CONFIG_GLOBAL="$here/test.gitconfig"
GIT_CONFIG_NOSYSTEM=1
GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.com
GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.com
export GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL
export GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

repo="$tmp/repo"
mkdir -p "$repo/scripts/hooks" "$repo/Config" "$repo/docs"
git -c init.defaultBranch=main init -q "$repo" || fail "git init failed"
cp "$here/check_rules.py" "$here/check_forbidden.py" "$repo/scripts/"
cp "$here/hooks/pre-commit" "$repo/scripts/hooks/"
rules="$here/rules-fixtures/Fixtures"
cp "$rules/Base.xcconfig" "$repo/Config/"
git -C "$repo" config core.hooksPath scripts/hooks
cd "$repo" || exit 1

# Commits what's staged. Sets out and code.
commit() {
    before=$(git status --porcelain)
    out=$(git commit -q -m "$1" 2>&1)
    code=$?
}
expect_commit() {
    commit "$1"
    [ "$code" -eq 0 ] || fail "$1: expected a commit, got $code: $out"
    [ -z "$out" ] || fail "$1: expected no words, got: $out"
}
# Arguments: the case, the start of the finding's line.
expect_refusal() {
    commit "$1"
    [ "$code" -ne 0 ] || fail "$1: expected no commit"
    printf '%s\n' "$out" | grep -q "^$2" || fail "$1: no line for $2: $out"
    [ "$(git status --porcelain)" = "$before" ] || fail "$1: the hook changed something"
}

git add .
expect_commit "a clean first commit"

# What's staged counts, whatever the file says by now.
long=$(printf '%0101d' 0)
echo "$long" >"docs/a page.md"
git add docs
echo "short" >"docs/a page.md"
expect_refusal "a long line that's only staged" "docs/a page.md:1: long-line: "
git add docs
echo "$long" >"docs/a page.md"
expect_commit "a long line that isn't staged"
git checkout -q -- docs

# A rule about Swift, with what to do instead.
model=Packages/Bifrost/Sources/BifrostReviews/Model
mkdir -p $model
cp "$here/forbidden-fixtures/bad/try-bang.swift" $model/Bang.swift
git add Packages
expect_refusal "a forbidden construct" "$model/Bang.swift:[0-9]*: try-bang: "
printf '%s\n' "$out" | grep -q "^    Catch the error" || fail "no remedy: $out"

# A fault that's in the repo already stops only a commit of that file.
git commit -q --no-verify -m "a fault that got in"
echo "text" >docs/other.md
git add docs
expect_commit "another file beside a fault"
git rm -q $model/Bang.swift
expect_commit "a file that goes"

# A new type in Services that a rule in Model already names, which only the two files together show.
mkdir -p $model $model/../Services
cp "$rules/bad/upward-model.swift" $model/Rule.swift
git add Packages
expect_commit "a rule with a name nothing declares"
cp "$rules/bad/upward-service.swift" $model/../Services/Pusher.swift
git add Packages
expect_refusal "a type above the rule that names it" "$model/Rule.swift:5: model-upward: "
git reset -q --hard

# The same hook in another worktree, from a folder inside it.
git worktree add -q -b other "$tmp/other" || fail "git worktree add failed"
cd "$tmp/other/docs" || exit 1
echo "$long" >new.md
git add new.md
expect_refusal "another worktree" "docs/new.md:1: long-line: "
echo "short" >new.md
git add new.md
expect_commit "another worktree, put right"

echo PASS
