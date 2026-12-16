#!/bin/sh
# Refreshes the pinned browser bundles, checksums, and redistribution notices.
# Review bundle/dependency and source notices whenever a version changes.
set -eu

cd "$(dirname "$0")/.."
out=assets/vendor
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

# package version files-inside-package
PINS="markdown-it 15.1.0 dist/browser/markdown-it.umd.min.js
markdown-it-footnote 4.0.0 dist/markdown-it-footnote.min.js
markdown-it-emoji 3.1.0 dist/markdown-it-emoji.min.js
js-yaml 5.6.0 dist/browser/js-yaml.umd.min.js
mermaid 12.4.1 dist/mermaid.min.js
@highlightjs/cdn-assets 11.11.1 highlight.min.js languages/scala.min.js"

: > "$tmp/VERSIONS"
echo "$PINS" | while read -r name version files; do
  archive=$(cd "$tmp" && npm pack --ignore-scripts --silent "$name@$version")
  for file in $files; do
    dest="$tmp/$(basename "$file")"
    tar xOf "$tmp/$archive" "package/$file" > "$dest"
    printf '%s %s %s %s\n' "$name" "$version" "$(sha "$dest")" "$(basename "$dest")" >> "$tmp/VERSIONS"
  done
done
node scripts/vendor-licenses.cjs "$tmp" > "$tmp/THIRD_PARTY_LICENSES.txt"
cp "$tmp"/*.js "$tmp/VERSIONS" "$tmp/THIRD_PARTY_LICENSES.txt" "$out/"
cat "$out/VERSIONS"
du -ch "$out"/* | tail -1
