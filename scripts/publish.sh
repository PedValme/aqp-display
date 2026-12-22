#!/bin/bash
# Publish the files that scripts/release.sh built: the GitHub release, then the Homebrew formula, then the checks.
# The files and tag of a published release cannot be changed. If a step after publishing fails, run it again: it
# reuses the release when its files are the ones built here.
set -euo pipefail

cd "$(dirname "$0")/.."
if [[ $# != 1 || ! $1 =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  printf '%s\n' 'Usage: scripts/publish.sh <major.minor.patch>' >&2
  exit 1
fi
version=$1
repo=PedValme/aqp-display
tap=PedValme/homebrew-tap
release_dir=build/release
files=(AQP-Display.dmg AQP-Display-app-arm64.tar.gz aqp-display-cli-arm64.tar.gz SHA256SUMS)

die() {
  printf '%s\n' "$1" >&2
  exit 1
}

work=$(mktemp -d "${TMPDIR:-/tmp}/aqp-display-publish.XXXXXX")
trap 'rm -rf "$work"' EXIT

[[ -f $release_dir/COMMIT && -f $release_dir/VERSION ]] || die "Build the files first: scripts/release.sh $version"
commit=$(cat "$release_dir/COMMIT")
[[ $(cat "$release_dir/VERSION") == "$version" ]] || die "$release_dir holds another version. Run scripts/release.sh $version"
git fetch --quiet origin main
git merge-base --is-ancestor "$commit" origin/main || die "The files were built from $commit, which is not in origin/main."

(cd "$release_dir" && shasum -a 256 -c SHA256SUMS)
AQP_DISPLAY_RELEASE_DIR="$PWD/$release_dir" /bin/bash -s -- --verify-only < install.sh
git show "$commit:CHANGELOG.md" |
  awk -v heading="## $version" '$0 == heading { on = 1; next } /^## / { on = 0 } on' > "$work/notes.md"
grep -q '[^[:space:]]' "$work/notes.md" || die "CHANGELOG.md has no notes under \"## ${version}\"."
printf '\n%s\n' "Install or update: see the [README](https://github.com/$repo#install). Apple Silicon, macOS 14 or later; tested on macOS 27. Known issues: see the README." \
  >> "$work/notes.md"

draft=$(gh release view "v$version" --repo "$repo" --json isDraft --jq .isDraft 2> /dev/null || true)
[[ $draft != true ]] || die "Release v$version is an unfinished draft. Delete it on GitHub, then run this again."
if [[ -z $draft ]]; then
  # gh would ignore --target if the tag existed.
  [[ -z $(git ls-remote --tags origin "refs/tags/v$version") ]] || die "Tag v$version exists without a release."
  # With files, gh uploads them to a draft and publishes it once they are all there.
  gh release create "v$version" "${files[@]/#/$release_dir/}" --repo "$repo" --target "$commit" --title "$version" \
    --notes-file "$work/notes.md"
fi

gh api "repos/$repo/releases/tags/v$version" --jq '.assets[] | "\(.digest | ltrimstr("sha256:"))  \(.name)"' |
  LC_ALL=C sort > "$work/published"
(cd "$release_dir" && shasum -a 256 "${files[@]}") | LC_ALL=C sort > "$work/built"
diff -u "$work/built" "$work/published" || die "The files of release v$version are not the ones built here."
[[ $(gh api "repos/$repo/commits/v$version" --jq .sha) == "$commit" ]] || die "Tag v$version does not point to $commit."
[[ $(gh release view "v$version" --repo "$repo" --json isImmutable --jq .isImmutable) == true ]] ||
  die "Release v$version is not immutable: the repository setting was off when it was published. Enable it and publish a new version."

scripts/update-formula.sh "$version"
gh repo clone "$tap" "$work/tap" -- --quiet
cp "$release_dir/aqp-display.rb" "$work/tap/Formula/aqp-display.rb"
if [[ -n $(git -C "$work/tap" status --porcelain) ]]; then
  git -C "$work/tap" -c user.name="$(git config user.name)" -c user.email="$(git config user.email)" \
    commit --quiet --all --message "aqp-display $version"
  git -C "$work/tap" push --quiet
fi
scripts/update-formula.sh --check "$version"
printf 'Published v%s: immutable release, tag and Homebrew formula checked.\n' "$version"
