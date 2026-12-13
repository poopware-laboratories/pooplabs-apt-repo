#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT_DIR=${OUT_DIR:-"$ROOT/_site/rpm"}
FEED_URL=${FEED_URL:-https://poopware-laboratories.github.io/pooplabs-apt-repo}
mkdir -p "$OUT_DIR/packages"

# Fall back to the copy that is already published, as build-feed.sh does, so that
# one unreachable repository does not stop the whole feed.
carry_over() {
  local package=$1 pattern=$2 index name
  index=$(curl -fsSL --retry 3 "$FEED_URL/rpm/repodata/repomd.xml" | grep -o 'repodata/[^"]*primary\.xml\.[a-z0-9]*' | head -n 1) || true
  name=""
  if [[ -n "$index" ]]; then
    name=$(curl -fsSL --retry 3 "$FEED_URL/rpm/$index" | case "$index" in *.zst) zstd -dc ;; *) gzip -dc ;; esac |
      grep -o 'href="packages/[^"]*"' | sed 's/.*packages\///; s/"$//' | grep -P -- "$pattern" | tail -n 1) || true
  fi
  if [[ "$name" =~ ^[A-Za-z0-9._+~-]+\.rpm$ ]] && curl -fsSL --retry 3 "$FEED_URL/rpm/packages/$name" -o "$OUT_DIR/packages/$name"; then
    [[ "$(rpm -qp --qf '%{NAME}' "$OUT_DIR/packages/$name")" == "$package" ]]
    echo "::warning::Kept the previously published $name for $package"
  else
    echo "::warning::No previously published RPM of $package is available"
  fi
}

api=()
[[ -z "${GH_TOKEN:-}" ]] || api=(-H "Authorization: Bearer $GH_TOKEN")
while IFS= read -r entry; do
  repo=$(jq -r .repo <<<"$entry")
  tag=$(jq -r .release_tag <<<"$entry")
  package=$(jq -r .package <<<"$entry")
  pattern=$(jq -r .asset_pattern <<<"$entry")
  if ! release=$(curl -fsSL --retry 3 "${api[@]}" "https://api.github.com/repos/$repo/releases/tags/$tag"); then
    carry_over "$package" "$pattern"
    continue
  fi
  asset=$(jq -ce --arg pattern "$pattern" '[.assets[] | select(.name | test($pattern))] | if length==1 then .[0] else error("Expected one RPM release asset") end' <<<"$release")
  name=$(jq -r .name <<<"$asset")
  url=$(jq -r .browser_download_url <<<"$asset")
  digest=$(jq -r '.digest // empty' <<<"$asset")
  [[ "$name" =~ ^[A-Za-z0-9._+~-]+\.rpm$ && "$url" == https://github.com/"$repo"/* && "$digest" =~ ^sha256:[0-9a-f]{64}$ ]]
  curl -fLsS --retry 3 "$url" -o "$OUT_DIR/packages/$name"
  printf '%s  %s\n' "${digest#sha256:}" "$OUT_DIR/packages/$name" | sha256sum -c
  [[ "$(rpm -qp --qf '%{NAME}' "$OUT_DIR/packages/$name")" == "$package" ]]
done < <(jq -c '.[]' "$ROOT/rpm-upstream.json")
createrepo_c "$OUT_DIR"
cat > "$OUT_DIR/pooplabs.repo" <<'REPO'
[pooplabs]
name=Poop Labs RPM packages
baseurl=https://poopware-laboratories.github.io/pooplabs-apt-repo/rpm/
enabled=1
gpgcheck=0
REPO
