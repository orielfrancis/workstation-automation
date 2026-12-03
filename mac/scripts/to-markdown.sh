#!/bin/bash
# to-markdown.sh (Mac Mini) - convert study files to Markdown with MarkItDown, so Claude can
# read or search the text instead of a whole PDF (no page images: fewer tokens).
#
# For each file it:
#   1. copies the original into the study library (the original stays where it was);
#   2. converts it to NAME.md next to the copy, with a small header saying where it came from;
#   3. never overwrites: an older NAME.md becomes NAME.md.prev (an older copy: NAME.EXT.prev);
#   4. checks the result is not empty and, for a PDF, that there is enough text per page.
#      Very little text means a scanned or image-only PDF: keep using the PDF for that one;
#   5. prints a rough token estimate, Markdown versus uploading the PDF.
#
# Usage:   to-markdown.sh [--topic NAME] [--dry-run] FILE...
#          --topic NAME   put the files in a subfolder of the library (letters, digits, . _ -)
#          --dry-run      show what would happen; change nothing, write no log
# Formats: PDF, Word, PowerPoint, Excel, EPUB, HTML, CSV, JSON, XML (MarkItDown's).
# Needs:   uv tool install 'markitdown[pdf,docx,pptx,xlsx]'   (installs ~/.local/bin/markitdown)
# Library: ~/syncshared/study (Syncthing-shared with the XPS, and in the restic backup).
# Install: ~/ai/sysadmin/markitdown/to-markdown.sh (deployed by auto-deploy).
# Log:     ~/ai/notes/health/to-markdown-<host>.log, one line per run. A desktop notice when a
#          conversion fails or a PDF looks scanned; none for a normal success.
# Exit:    0 all converted (warnings included), 1 a file failed, 2 usage error.
# macOS system bash 3.2: no mapfile, no associative arrays, no ${var,,}.

set -u
LIB="${TO_MARKDOWN_LIBRARY:-$HOME/syncshared/study}"            # the overrides are for tests
HOST=$(hostname -s)
LOG="${TO_MARKDOWN_LOG:-$HOME/ai/notes/health/to-markdown-$HOST.log}"
MARKITDOWN="${MARKITDOWN:-$HOME/.local/bin/markitdown}"
PYTHON="${MARKITDOWN_PYTHON:-$HOME/.local/share/uv/tools/markitdown/bin/python}"
MIN_CHARS_PER_PAGE=200     # less text than this per PDF page = probably scanned
IMAGE_TOKENS_PER_PAGE=1568 # Claude's maximum for one PDF page image (Anthropic PDF docs)

usage() { sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; }

DRY=0; TOPIC=""; files=""; nfiles=0
NL='
'
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1 ;;
    --topic) [ $# -ge 2 ] || { echo "--topic needs a name" >&2; exit 2; }; TOPIC=$2; shift ;;
    -h|--help) usage; exit 0 ;;
    --) shift; break ;;
    -*) echo "Unknown option: $1 (see --help)" >&2; exit 2 ;;
    *) files="$files$1$NL"; nfiles=$((nfiles + 1)) ;;
  esac
  shift
done
while [ $# -gt 0 ]; do files="$files$1$NL"; nfiles=$((nfiles + 1)); shift; done
[ "$nfiles" -gt 0 ] || { usage; exit 2; }

case "$TOPIC" in
  "") DEST="$LIB" ;;
  .*|*[!A-Za-z0-9._-]*) echo "Topic may use letters, digits, . _ - only, and not start with a dot" >&2; exit 2 ;;
  *) DEST="$LIB/$TOPIC" ;;
esac

log() {
  if [ "$DRY" -eq 1 ]; then echo "LOG: $1"; return 0; fi
  mkdir -p "$(dirname "$LOG")"
  printf '%s %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$1" >> "$LOG"
}
notify() {
  if [ "$DRY" -eq 1 ]; then echo "NOTICE: $1 - $2"; return 0; fi
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}
pdf_pages() {  # number of pages, or nothing if unknown
  [ -x "$PYTHON" ] || return 0
  "$PYTHON" -I -c 'import sys, pypdfium2 as p; print(len(p.PdfDocument(sys.argv[1])))' "$1" </dev/null 2>/dev/null
}
front_source() {  # the "source:" line of a converted file's header, or nothing
  sed -n '1,8{s/^source: //p;}' "$1" 2>/dev/null | head -n 1
}
body_of() {  # a converted file without its header (and the blank line after it)
  awk 'h < 2 { if ($0 == "---") h++; next } h == 2 { h = 3; if ($0 == "") next } { print }' "$1"
}

if [ ! -x "$MARKITDOWN" ]; then
  msg="markitdown is not installed: uv tool install 'markitdown[pdf,docx,pptx,xlsx]'"
  echo "FAIL $msg" >&2; log "FAIL $msg"; notify "to-markdown failed" "$msg"; exit 1
fi
VERSION=$("$MARKITDOWN" --version 2>/dev/null | head -n 1)
[ -n "$VERSION" ] || VERSION="markitdown"
[ "$DRY" -eq 1 ] || mkdir -p "$DEST"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/to-markdown.XXXXXX") || { echo "FAIL cannot make a temp folder" >&2; exit 1; }

ok=""; n_ok=0; warn=""; n_warn=0; fail=""; n_fail=0
while IFS= read -r src; do
  [ -n "$src" ] || continue
  name=${src##*/}
  if [ ! -f "$src" ]; then
    echo "FAIL $src: not a file"; fail="$fail $name"; n_fail=$((n_fail + 1)); continue
  fi
  ext=$(printf '%s' "${name##*.}" | tr '[:upper:]' '[:lower:]')
  [ "$ext" = "$name" ] && ext=""
  if [ "$ext" = "md" ]; then echo "SKIP $name: already Markdown"; continue; fi
  base=${name%.*}; [ -n "$ext" ] || base=$name
  copy="$DEST/$name"
  md="$DEST/$base.md"
  # Two sources with the same base name (paper.pdf, paper.docx): keep them apart.
  if [ -f "$md" ] && [ "$(front_source "$md")" != "$name" ]; then md="$DEST/$name.md"; fi

  if [ "$DRY" -eq 1 ]; then
    echo "would copy:    $src -> $copy"
    echo "would convert: $copy -> $md$([ -f "$md" ] && echo " (older one kept as ${md##*/}.prev)")"
    ok="$ok $name"; n_ok=$((n_ok + 1)); continue
  fi

  # 1. Copy the original in (unless it is already that file); keep a different older copy.
  if [ ! "$src" -ef "$copy" ]; then
    if [ -f "$copy" ] && ! cmp -s "$src" "$copy"; then mv -f "$copy" "$copy.prev"; fi
    [ -f "$copy" ] || cp -p "$src" "$copy" || {
      echo "FAIL $name: could not copy into $DEST"; fail="$fail $name"; n_fail=$((n_fail + 1)); continue; }
  fi

  # 2. Convert into the temp folder first, so a failed run never touches the library's .md.
  out="$WORK/$base.md"
  if ! "$MARKITDOWN" "$copy" -o "$out.body" </dev/null 2>"$WORK/$base.err"; then
    err=$(tail -n 1 "$WORK/$base.err")
    echo "FAIL $name: markitdown error: $err"; fail="$fail $name"; n_fail=$((n_fail + 1)); continue
  fi
  chars=$(tr -d '[:space:]' < "$out.body" | wc -c | tr -d ' ')
  if [ "$chars" -eq 0 ]; then
    echo "FAIL $name: no text came out (scanned or image-only?). Use the original."
    fail="$fail $name"; n_fail=$((n_fail + 1)); continue
  fi

  # Same text as last time: leave the existing file alone (no pointless .prev).
  if [ -f "$md" ] && body_of "$md" | cmp -s - "$out.body"; then
    echo "SAME $name: $md is already up to date"; ok="$ok $name"; n_ok=$((n_ok + 1)); continue
  fi

  # 4. For a PDF, check there is enough text per page.
  pages=""; per_page=""; status=OK
  if [ "$ext" = "pdf" ]; then
    pages=$(pdf_pages "$copy")
    if [ -n "$pages" ] && [ "$pages" -gt 0 ]; then
      per_page=$((chars / pages))
      [ "$per_page" -lt "$MIN_CHARS_PER_PAGE" ] && status=WARN
    fi
  fi

  # 3. Header (where it came from), then move into place, keeping any older version.
  {
    echo "---"
    echo "source: $name"
    echo "converted: $(date +%Y-%m-%d)"
    echo "tool: $VERSION"
    [ -n "$pages" ] && echo "pages: $pages"
    echo "---"
    echo
    cat "$out.body"
  } > "$out"
  [ -f "$md" ] && mv -f "$md" "$md.prev"
  mv "$out" "$md"

  # 5. Rough token estimate: about 4 characters per token; a PDF upload also costs a page image.
  total=$(wc -c < "$md" | tr -d ' ')
  tok=$((total / 4))
  est="about $tok tokens as Markdown"
  [ -n "$pages" ] && est="$pages pages, $est; as a PDF upload about $((tok + pages * IMAGE_TOKENS_PER_PAGE))"
  if [ "$status" = WARN ]; then
    echo "WARN $name -> $md ($est). Only $per_page characters per page: probably scanned. Use the PDF."
    warn="$warn $name"; n_warn=$((n_warn + 1))
  else
    echo "OK   $name -> $md ($est)"
    ok="$ok $name"; n_ok=$((n_ok + 1))
  fi
done <<EOF
$files
EOF

if [ "$n_fail" -gt 0 ]; then
  log "FAIL $n_fail failed:$fail; $n_ok converted${ok:+:$ok}; $n_warn look scanned${warn:+:$warn}"
  notify "to-markdown failed" "$n_fail file(s) could not be converted:$fail"
  exit 1
fi
if [ "$n_warn" -gt 0 ]; then
  log "WARN $n_warn look scanned:$warn; $n_ok converted${ok:+:$ok}"
  notify "to-markdown: check the result" "$n_warn PDF(s) look scanned, keep using the PDF:$warn"
  exit 0
fi
log "OK $n_ok converted${ok:+:$ok} into $DEST"
exit 0
