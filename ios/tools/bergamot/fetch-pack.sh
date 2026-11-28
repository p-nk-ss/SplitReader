#!/usr/bin/env bash
#
# fetch-pack.sh <src> <tgt> — downloads one Offline HQ pack named in the app's pinned manifest
# (app/src/main/assets/bergamot/manifest.json) into ios/tools/bergamot/packs/<src><tgt>/, for the
# BergamotKit simulator tests. Files are gunzipped and named as on Android (BergamotModelStore):
# model.bin, vocab.spm, [vocab.trg.spm,] lex.s2t.bin. Checksums in the manifest are of the
# decompressed file; a mismatch deletes the file and fails. Re-running skips verified files.
set -euo pipefail

[ $# -eq 2 ] || { echo "usage: $0 <src> <tgt>   e.g. $0 en de" >&2; exit 2; }
SRC_LANG="$1" TGT_LANG="$2"
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
MANIFEST="$ROOT/app/src/main/assets/bergamot/manifest.json"
DEST="$HERE/packs/$SRC_LANG$TGT_LANG"

# One line per file: <local name> <url> <sha256 or -> <size or ->
LIST="$(/usr/bin/python3 -I - "$MANIFEST" "$SRC_LANG" "$TGT_LANG" <<'PY'
import json, sys
manifest, src, tgt = sys.argv[1:]
m = json.load(open(manifest))
pack = next((p for p in m["packs"] if p["source"] == src and p["target"] == tgt), None)
if pack is None:
    sys.exit(f"no {src}->{tgt} pack in {manifest}")
files = [("model.bin", pack["model"]), ("vocab.spm", pack["vocab"])]
if pack.get("targetVocab"):
    files.append(("vocab.trg.spm", pack["targetVocab"]))
files.append(("lex.s2t.bin", pack["shortlist"]))
for name, f in files:
    print(name, m["baseUrl"].rstrip("/") + "/" + f["path"], f.get("sha256") or "-", f.get("size") or "-")
PY
)"

mkdir -p "$DEST"
while read -r name url sha size; do
  out="$DEST/$name"
  if [ -f "$out" ] && { [ "$sha" = "-" ] || [ "$(shasum -a 256 "$out" | cut -d' ' -f1)" = "$sha" ]; }; then
    echo "    have $name"
    continue
  fi
  echo "    fetch $name"
  curl --fail --location --silent --show-error --retry 5 --retry-all-errors --continue-at - -o "$out.gz.part" "$url"
  # A broken download must not be resumed on the next run.
  gunzip -c "$out.gz.part" > "$out.tmp" || { rm -f "$out.gz.part" "$out.tmp"; echo "bad gzip for $name" >&2; exit 1; }
  rm -f "$out.gz.part"
  if [ "$size" != "-" ] && [ "$(stat -f %z "$out.tmp")" != "$size" ]; then
    rm -f "$out.tmp"; echo "size mismatch for $name (expected $size)" >&2; exit 1
  fi
  if [ "$sha" != "-" ] && [ "$(shasum -a 256 "$out.tmp" | cut -d' ' -f1)" != "$sha" ]; then
    rm -f "$out.tmp"; echo "sha256 mismatch for $name" >&2; exit 1
  fi
  mv "$out.tmp" "$out"
done <<< "$LIST"
ls -l "$DEST"
