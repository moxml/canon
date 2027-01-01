#!/usr/bin/env bash
# Fetch the W3C C14N example fixtures (spec/fixtures/c14n/) derived from
# the pinned moxml/conformance corpus (moxml/conformance#2).
#
# The corpus is the single source of truth: tools/export_legacy_views.py
# reconstructs the canon C14N example fixtures from the corpus
# xml-c14n vectors at CONFORMANCE_REF, and the resulting files are
# verified against pinned SHA-256 digests. The directory is gitignored;
# the hand-maintained copies are gone and must not be committed again.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
CONFORMANCE_REF="${CONFORMANCE_REF:-e4b9895e5ff141adb0cdfefe66f39f139f126d13}"
target="$here/spec/fixtures/c14n"
pin="$target/.pin-conformance-views.json"

# Portable file list/expected digests (no associative arrays: macOS bash 3.2).
c14n_names="example-3.1-pis-comments.input.xml
example-3.1-pis-comments.canonical.xml
example-3.3-start-end-tags.input.xml
example-3.3-start-end-tags.canonical.xml"

expected_sha() {
  case "$1" in
    example-3.1-pis-comments.input.xml) echo "822859bbf3d84637dc561e19f3be099edb2b16d2d9142fb713f1b441a53bb3c8" ;;
    example-3.1-pis-comments.canonical.xml) echo "fb3bd0e91ed6893b79c01abcc3c6e766a953e164cb89ff1af3ea2dec4df4f8fe" ;;
    example-3.3-start-end-tags.input.xml) echo "499aa7b6fccf4827e69eaf059b1f3daa321021f45170b570635cf93eb50d17e6" ;;
    example-3.3-start-end-tags.canonical.xml) echo "a0124555a29ba42e6459a55bc392ecf32b0e3c40f3a1506c3c84988d6a60c395" ;;
    *) echo "" ;;
  esac
}

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d' ' -f1
  else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

if [ -f "$pin" ] && [ "$(cat "$pin")" = "$CONFORMANCE_REF" ]; then
  ok=1
  for name in $c14n_names; do
    [ -f "$target/$name" ] || ok=0
  done
  if [ "$ok" = "1" ]; then exit 0; fi
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/corpus" "$tmpdir/views" "$target"
curl -fsSL --retry 8 --retry-delay 5 --retry-all-errors --connect-timeout 20 \
  -o "$tmpdir/corpus.tar.gz" \
  "https://github.com/moxml/conformance/archive/${CONFORMANCE_REF}.tar.gz"
tar -xzf "$tmpdir/corpus.tar.gz" -C "$tmpdir/corpus" --strip-components=1
python3 "$tmpdir/corpus/tools/export_legacy_views.py" \
  --corpus "$tmpdir/corpus" --out-dir "$tmpdir/views" --c14n-dir "$target"
for name in $c14n_names; do
  expected="$(expected_sha "$name")"
  actual="$(sha256_of "$target/$name")"
  if [ "$actual" != "$expected" ]; then
    echo "checksum mismatch for c14n/$name: expected ${expected}, got ${actual}" >&2
    exit 1
  fi
done
printf '%s\n' "$CONFORMANCE_REF" > "$pin"
echo "spec/fixtures/c14n/ derived from moxml/conformance at $CONFORMANCE_REF"
