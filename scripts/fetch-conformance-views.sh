#!/usr/bin/env bash
# Fetch the consumer fixture views derived from the pinned moxml/conformance
# corpus (moxml/conformance#2):
#
#   spec/fixtures/c14n/                     W3C C14N example fixtures
#   spec/fixtures/jcs_vectors/vectors.json  JCS conformance vectors
#   spec/fixtures/agent_payload/vectors.json shared agent-payload vectors
#   spec/fixtures/rdfc10/                   W3C RDFC-1.0 suite (153 files)
#   spec/fixtures/jsonld/                   W3C JSON-LD 1.1 + 1.2 draft views (166 files)
#
# The corpus is the single source of truth: tools/export_legacy_views.py
# reconstructs the C14N fixtures, and tools/export_fixture_views.py renders
# the four suite views from the corpus manifests and vectors at
# CONFORMANCE_REF. Every output is verified against pinned SHA-256 digests
# (file hashes and deterministic tree digests) before being copied into
# place. All outputs are gitignored; the hand-maintained copies are gone
# and must not be committed again.
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
CONFORMANCE_REF="${CONFORMANCE_REF:-c1cca696a8d22df24edc62851aa960caaba3d13b}"
fixtures="$here/spec/fixtures"
target="$fixtures/c14n"
pin="$target/.pin-conformance-views.json"

JCS_SHA256="bbdc9ddaaabb2d0ced4592783ccab7c4e584fc5924ab19f898538e10a7bafd47"
AGENT_PAYLOAD_SHA256="f9fb700429406289c95fa872902ef5f910588df44fa66bc07dfc95a1e2da10f2"
JSONLD_MANIFEST_SHA256="64d8959e3e086ce7ef2c0df362cb3770c30fe5912a32007fd48d67199c5971e2"
JSONLD_DRAFT12_MANIFEST_SHA256="fe3a1994a03ece3c7d6ee430e362b7f79aa5ee5abe05cc2e31f5f8cea89033a4"
RDFC10_TREE_SHA256="c0ad772fdcd96aee8cb741000244f7f13b253f3fb6ab98843884bb85e42dca80"
JSONLD_TREE_SHA256="df505e9eda070ab342e17516c9d651223527ceb22abcb7a236e263edcc1b9c07"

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

tree_sha256() {
  python3 - "$1" <<'PY'
import hashlib, sys
from pathlib import Path
root = Path(sys.argv[1])
digest = hashlib.sha256()
entries = sorted(
    (p.relative_to(root).as_posix(), p)
    for p in root.rglob("*")
    if p.is_file()
)
for rel, path in entries:
    digest.update(rel.encode("utf-8"))
    digest.update(b"\0")
    digest.update(path.read_bytes())
    digest.update(b"\0")
print(digest.hexdigest())
PY
}

check_file_sha() {
  local path="$1" expected="$2" label="$3"
  local actual
  actual="$(sha256_of "$path")"
  if [ "$actual" != "$expected" ]; then
    echo "checksum mismatch for $label: expected ${expected}, got ${actual}" >&2
    exit 1
  fi
}

check_tree_sha() {
  local path="$1" expected="$2" label="$3"
  local actual
  actual="$(tree_sha256 "$path")"
  if [ "$actual" != "$expected" ]; then
    echo "checksum mismatch for $label tree: expected ${expected}, got ${actual}" >&2
    exit 1
  fi
}

if [ -f "$pin" ] && [ "$(cat "$pin")" = "$CONFORMANCE_REF" ] \
  && [ -f "$fixtures/jcs_vectors/vectors.json" ] \
  && [ -f "$fixtures/agent_payload/vectors.json" ] \
  && [ -f "$fixtures/rdfc10/manifest.csv" ] \
  && [ -f "$fixtures/rdfc10/test001-in.nq" ] \
  && [ -f "$fixtures/jsonld/manifest.json" ] \
  && [ -f "$fixtures/jsonld/draft12/manifest.json" ] \
  && [ -f "$fixtures/jsonld/toRdf/0001-in.jsonld" ]; then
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
  --corpus "$tmpdir/corpus" --out-dir "$tmpdir/views" --c14n-dir "$tmpdir/views/c14n"
python3 "$tmpdir/corpus/tools/export_fixture_views.py" \
  --corpus "$tmpdir/corpus" \
  --jcs-file "$tmpdir/views/jcs_vectors/vectors.json" \
  --agent-payload-file "$tmpdir/views/agent_payload/vectors.json" \
  --rdfc10-dir "$tmpdir/views/rdfc10" \
  --jsonld-dir "$tmpdir/views/jsonld"

for name in $c14n_names; do
  check_file_sha "$tmpdir/views/c14n/$name" "$(expected_sha "$name")" "c14n/$name"
done
check_file_sha "$tmpdir/views/jcs_vectors/vectors.json" "$JCS_SHA256" "jcs_vectors/vectors.json"
check_file_sha "$tmpdir/views/agent_payload/vectors.json" "$AGENT_PAYLOAD_SHA256" "agent_payload/vectors.json"
check_file_sha "$tmpdir/views/jsonld/manifest.json" "$JSONLD_MANIFEST_SHA256" "jsonld/manifest.json"
check_file_sha "$tmpdir/views/jsonld/draft12/manifest.json" "$JSONLD_DRAFT12_MANIFEST_SHA256" "jsonld/draft12/manifest.json"
check_tree_sha "$tmpdir/views/rdfc10" "$RDFC10_TREE_SHA256" "rdfc10"
check_tree_sha "$tmpdir/views/jsonld" "$JSONLD_TREE_SHA256" "jsonld"

mkdir -p "$fixtures/jcs_vectors" "$fixtures/agent_payload" \
  "$fixtures/rdfc10" "$fixtures/jsonld"
cp "$tmpdir/views/c14n/"* "$target/"
cp "$tmpdir/views/jcs_vectors/vectors.json" "$fixtures/jcs_vectors/vectors.json"
cp "$tmpdir/views/agent_payload/vectors.json" "$fixtures/agent_payload/vectors.json"
cp -R "$tmpdir/views/rdfc10/." "$fixtures/rdfc10/"
cp -R "$tmpdir/views/jsonld/." "$fixtures/jsonld/"
check_tree_sha "$fixtures/rdfc10" "$RDFC10_TREE_SHA256" "spec/fixtures/rdfc10"
check_tree_sha "$fixtures/jsonld" "$JSONLD_TREE_SHA256" "spec/fixtures/jsonld"
printf '%s\n' "$CONFORMANCE_REF" > "$pin"
echo "spec/fixtures/{c14n,jcs_vectors,agent_payload,rdfc10,jsonld} derived from moxml/conformance at $CONFORMANCE_REF"
