#!/usr/bin/env bash
# Renders every page of every drawio diagram in the repository to a PNG next
# to its source, named after the page (tab) name: renaming a page in draw.io
# renames its PNG on the next run. Skips _-prefixed files (shared element
# definitions, no standalone render), matching the render-puml.sh convention.
#
# Uses drawio CLI if available; otherwise falls back to a container image
# (rlespinasse/drawio-export: bundled drawio + Xvfb), via docker or podman.
# The container CLI cannot select a page, so the fallback renders each page
# through a temporary single-page copy of the source file.
set -euo pipefail

die() {
  echo "error: $*" >&2
  exit 1
}

IMAGE="docker.io/rlespinasse/drawio-export:latest"

# page_names <file>: prints one page name per line, in page order. Pages sit
# at the top level of the file, one <diagram> element per page; the name is
# read from the <diagram> tag and the predefined XML entities are decoded.
page_names() {
  grep -o '<diagram[^>]*>' "$1" \
    | sed -e 's|.*name="\([^"]*\)".*|\1|' -e t -e 's|.*||' \
    | sed -e 's/&lt;/</g' -e 's/&gt;/>/g' -e 's/&quot;/"/g' \
          -e "s/&apos;/'/g" -e 's/&amp;/\&/g'
}

# png_base <name>: safe PNG base name for a page name. Whitespace and every
# character outside letters, digits, ".", "_" and "-" becomes "_"; runs of
# underscores collapse and edge underscores are trimmed.
png_base() {
  printf '%s' "$1" \
    | tr '[:space:]' '_' \
    | sed -e 's|[^[:alnum:]_.-]|_|g' -e 's|__*|_|g' -e 's|^_*||' -e 's|_*$||'
}

# extract_page <file> <index> <output>
# Writes a standalone single-page drawio file with the given page. Cutting
# between the Nth <diagram line and its matching </diagram> line is exact.
extract_page() {
  local file=$1 index=$2 out=$3
  {
    echo '<mxfile host="app.diagrams.net">'
    awk -v n="$index" '
      /<diagram/ { p++ }
      p == n { print }
      /<\/diagram>/ && p == n { exit }
    ' "$file"
    echo '</mxfile>'
  } > "$out"
}

if command -v drawio >/dev/null 2>&1; then
  # drawio CLI: -p selects a page, 1-based.
  render_page() {
    drawio -x -f png -s 2 --border 20 -p "$2" -o "$3" "$1"
  }
elif command -v docker >/dev/null 2>&1 || command -v podman >/dev/null 2>&1; then
  command -v docker >/dev/null 2>&1 && ENGINE=docker || ENGINE=podman
  # The container renders a single-page copy of each page; --remove-page-suffix
  # keeps the output name predictable (page.drawio -> page.png).
  render_page() {
    local file=$1 index=$2 target=$3 tmpdir
    tmpdir=$(mktemp -d)
    trap 'rm -rf "$tmpdir"' RETURN
    extract_page "$file" "$index" "$tmpdir/page.drawio"
    "$ENGINE" run --rm -v "$tmpdir:/data" -w /data "$IMAGE" \
      -f png -s 2 --border 20 --remove-page-suffix --output . page.drawio
    mv "$tmpdir/page.png" "$target"
  }
else
  die "neither drawio nor docker/podman is installed"
fi

root=$(git rev-parse --show-toplevel 2>/dev/null) || root=$PWD
cd "$root"

found=0
declare -A seen=()

# -print0/read -d '' keeps spaces in filenames safe.
while IFS= read -r -d '' file; do
  found=1
  mapfile -t names < <(page_names "$file")
  [ "${#names[@]}" -gt 0 ] || die "$file: no pages found"
  echo "$file: ${#names[@]} pages"
  outdir=$(dirname "$file")
  index=0
  for name in "${names[@]}"; do
    index=$((index + 1))
    base=$(png_base "$name")
    [ -n "$base" ] || base="page_$index"
    target="$outdir/$base.png"
    [ -z "${seen[$target]:-}" ] ||
      die "$target: pages '${seen[$target]}' and '$name' both render here; rename a page"
    seen[$target]="$name ($file)"
    echo "  $index/${#names[@]} $name -> $target"
    render_page "$file" "$index" "$target"
  done
done < <(find . -type f -name '*.drawio' ! -name '_*.drawio' ! -path './.git/*' -print0)

[ "$found" -eq 1 ] || die "no drawio files found"