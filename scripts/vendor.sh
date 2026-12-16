#!/bin/sh
# Refreshes assets/vendor from npm tarballs at the pinned versions and records name, version and
# sha256 of every file in assets/vendor/VERSIONS. Bump a version here, run it, commit the result.
set -eu

cd "$(dirname "$0")/.."
out=assets/vendor
mkdir -p "$out"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

# package version file-inside-package
PINS="markdown-it 15.1.0 dist/browser/markdown-it.umd.min.js
markdown-it-footnote 4.0.0 dist/markdown-it-footnote.min.js
js-yaml 5.6.0 dist/browser/js-yaml.umd.min.js
mermaid 12.4.1 dist/mermaid.min.js"

: > "$tmp/VERSIONS"
echo "$PINS" | while read -r name version file; do
  (cd "$tmp" && npm pack --silent "$name@$version" >/dev/null && mkdir "x-$name" && tar xzf "$name-$version.tgz" -C "x-$name")
  dest="$out/$(basename "$file")"
  cp "$tmp/x-$name/package/$file" "$dest"
  printf '%s %s %s %s\n' "$name" "$version" "$(sha "$dest")" "$(basename "$dest")" >> "$tmp/VERSIONS"
done
mv "$tmp/VERSIONS" "$out/VERSIONS"
cat "$out/VERSIONS"
du -ch "$out"/* | tail -1
