#!/bin/zsh
# Finish a release after the "Release X.Y.Z" PR is merged on main.
# Usage: scripts/finish-release.sh upload   tag origin/main, push the tag, wait for the draft release,
#                                           then build, notarize and upload the zip (scripts/upload-release.sh)
#        scripts/finish-release.sh check    after the release is published: wait for the verify and tap jobs,
#                                           then print the Homebrew cask version and sha256
# Notes and Publish stay manual.
# DEVELOPER_ID_IDENTITY and NOTARY_KEYCHAIN_PROFILE default to the local git config values
# runway.signingIdentity and runway.notaryProfile, which the user sets once (they are not committed).
set -euo pipefail

repo_root="${0:A:h:h}"
cd "$repo_root"

github_repo="wilsonfaustino/copilot-runway"

fail() {
  echo "error: $1" >&2
  exit 1
}

git fetch -q origin --tags
version="$(git show origin/main:CopilotRunway.xcodeproj/project.xcproj | sed -n 's/^[[:space:]]*"MARKETING_VERSION": "\([^"]*\)",$/\1/p' | sort -u)"
[[ -n "$version" && "$version" != *$'\n'* ]] || fail "expected one MARKETING_VERSION on origin/main"
tag="v$version"

wait_for_release_run() {
  local event="$1" run_id=""
  for attempt in {1..30}; do
    run_id="$(gh run list --repo "$github_repo" --workflow release.yml --event "$event" --commit "$tag_commit" \
      --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
    [[ -n "$run_id" ]] && break
    sleep 10
  done
  [[ -n "$run_id" ]] || fail "no '$event' run of release.yml for $tag after 5 minutes"
  gh run watch "$run_id" --repo "$github_repo" --exit-status --compact --interval 15 >/dev/null \
    || fail "release.yml run $run_id failed: gh run view $run_id --repo $github_repo --log-failed"
  echo "release.yml '$event' run $run_id passed"
}

case "${1:-}" in
  upload)
    : "${DEVELOPER_ID_IDENTITY:=$(git config --get runway.signingIdentity || true)}"
    : "${NOTARY_KEYCHAIN_PROFILE:=$(git config --get runway.notaryProfile || true)}"
    [[ -n "$DEVELOPER_ID_IDENTITY" ]] \
      || fail "runway.signingIdentity is not set; ask the user for the value, then run: git config runway.signingIdentity '<identity>'"
    [[ -n "$NOTARY_KEYCHAIN_PROFILE" ]] \
      || fail "runway.notaryProfile is not set; ask the user for the value, then run: git config runway.notaryProfile '<profile>'"
    export DEVELOPER_ID_IDENTITY NOTARY_KEYCHAIN_PROFILE

    [[ -z "$(git status --porcelain --untracked-files=all)" ]] || fail "the working tree is not clean"
    git switch -q main
    git merge -q --ff-only origin/main
    tag_commit="$(git rev-parse HEAD)"
    if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
      [[ "$(git rev-parse "$tag^{commit}")" == "$tag_commit" ]] || fail "$tag exists on another commit"
    else
      git tag -a "$tag" -m "Copilot Runway $version"
    fi
    git push -q origin "refs/tags/$tag"
    echo "pushed $tag at $tag_commit"
    wait_for_release_run push
    ./scripts/upload-release.sh
    ;;
  check)
    tag_commit="$(git rev-parse "$tag^{commit}")"
    [[ "$(gh release view "$tag" --repo "$github_repo" --json isDraft --jq .isDraft)" == "false" ]] \
      || fail "$tag is still a draft; publish it first"
    wait_for_release_run release
    gh api repos/wilsonfaustino/homebrew-tap/contents/Casks/copilot-runway.rb -H 'Accept: application/vnd.github.raw+json' \
      | grep -E '^[[:space:]]*(version|sha256) '
    ;;
  *)
    fail "usage: finish-release.sh upload | check"
    ;;
esac
