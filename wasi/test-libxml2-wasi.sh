#!/usr/bin/env bash
# Smoke test for the WASI xmllint component under the wasmtime CLI.
#
# Runs typical command lines on files in a temporary directory and compares
# the output, the messages and the exit status.
#
# Environment:
#   XMLLINT_WASM   component to test (default: build-wasip2/xmllint)
#   WASMTIME       wasmtime CLI (default: wasmtime on PATH)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XMLLINT_WASM="$(realpath "${XMLLINT_WASM:-$ROOT/build-wasip2/xmllint}")"
WASMTIME="${WASMTIME:-wasmtime}"

command -v "$WASMTIME" >/dev/null || { echo "Missing $WASMTIME"; exit 1; }
[[ -f "$XMLLINT_WASM" ]] || { echo "Missing $XMLLINT_WASM; run ./build-libxml2-wasi.sh"; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir "$T/work"
cd "$T/work"

failures=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

# The time limit turns a hang into a failed check.
xmllint_wasm() { timeout 60 "$WASMTIME" run --dir . "$XMLLINT_WASM" "$@"; }

# same NAME ACTUAL EXPECTED
same() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: got '$2', want '$3'"; fi
}

# check NAME STATUS OUTPUT ARGUMENT... : run xmllint and compare status and
# stdout. The error output stays in $T/err.
check() {
  local name="$1" want="status $2: $3" status=0 out
  shift 3
  out="$(xmllint_wasm "$@" 2>"$T/err")" || status=$?
  same "$name" "status $status: $out" "$want"
}

# message NAME TEXT : the first line of the error output contains TEXT.
message() {
  local line
  line="$(head -n 1 "$T/err")"
  if [[ "$line" == *"$2"* ]]; then pass "$1"; else fail "$1: got '$line', want '$2'"; fi
}

# nested N : N nested elements.
nested() {
  printf '<a>%.0s' $(seq "$1")
  printf x
  printf '</a>%.0s' $(seq "$1")
}

cat >shop.xml <<'EOF'
<shop><title>Tea &amp; Co</title><item id="1"/><item id="2"><n>Käse</n></item></shop>
EOF
printf '<root>\n<a>one</b>\n</root>\n' >bad.xml
printf '<!DOCTYPE r [<!ENTITY e SYSTEM "part.txt">]>\n<r>&e;</r>\n' >entity.xml
printf 'external' >part.txt
printf '<!DOCTYPE r [<!ENTITY e SYSTEM "http://example.com/x">]>\n<r>&e;</r>\n' >url.xml
printf '<a xmlns="urn:n"><b>yes</b></a>\n' >names.xml
printf '<n>10</n>\n' >number.xml
printf '<n>ten</n>\n' >part.xml
printf '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"><xs:element name="n" type="xs:integer"/></xs:schema>\n' >number.xsd
printf '<!ELEMENT shop (title,item*)>\n<!ELEMENT title (#PCDATA)>\n' >shop.dtd
printf '<!ELEMENT item (n?)>\n<!ELEMENT n (#PCDATA)>\n<!ATTLIST item id CDATA #REQUIRED>\n' >>shop.dtd

# Formatting and output.
check "format" 0 $'<?xml version="1.0"?>\n<a>\n  <b>1</b>\n  <c/>\n</a>' --format - <<<'<a><b>1</b><c/></a>'
check "output file" 0 "" --format --output out.xml shop.xml
same "content of the output file" "$(sed -n 3p out.xml)" "  <title>Tea &amp; Co</title>"
check "canonical XML" 0 '<a b="1" c="2"></a>' --c14n - <<<"<a c='2' b='1'/>"
check "malformed document" 4 "" --noout bad.xml
message "malformed document message" "bad.xml:2: parser error : Opening and ending tag mismatch: a line 2 and b"
check "missing file" 4 "" --noout missing.xml
message "missing file message" 'failed to load "missing.xml": No such file or directory'

# XPath and HTML.
check "attributes" 0 $' id="1"\n id="2"' --xpath '//item/@id' shop.xml
check "string value" 0 "Tea & Co" --xpath 'string(//title)' shop.xml
check "count" 0 2 --xpath 'count(//item)' shop.xml
check "no match" 11 "" --xpath '//nothing' shop.xml
check "bad expression" 10 "" --xpath '//item[' shop.xml
check "HTML" 0 $' href="/1"\n href="/2"' --html --xpath '//a/@href' - \
  <<<'<p><a href="/1">x</b><p><a href=/2>y'
check "shell with a namespace" 0 $'/ > / >  -------\nyes\n/ > ' --shell names.xml \
  <<<$'setns n=urn:n\ncat //n:b/text()'

# Validation: DTD, XSD and RELAX NG.
check "DTD" 0 "" --noout --dtdvalid shop.dtd shop.xml
check "XSD" 0 "" --noout --schema number.xsd number.xml
check "XSD, invalid" 3 "" --noout --schema number.xsd part.xml
message "XSD message" "'ten' is not a valid value of the atomic type 'xs:integer'"
cat >nested.rng <<'EOF'
<grammar xmlns="http://relaxng.org/ns/structure/1.0"><start><ref name="a"/></start>
<define name="a"><element name="a"><choice><text/><ref name="a"/></choice></element></define></grammar>
EOF
nested 200 >deep200.xml
check "RELAX NG" 0 "" --noout --relaxng nested.rng deep200.xml
check "RELAX NG, invalid" 3 "" --noout --relaxng nested.rng shop.xml

# Files and URLs that a document names.
check "external entity" 0 external --noent --xpath 'string(/r)' entity.xml
check "URL" 0 "" --noent --xpath 'string(/r)' url.xml
message "URL message" 'failed to load "http://example.com/x": Network access is not supported'

# Encodings. A character that the output encoding does not have must become a
# character reference.
printf '<?xml version="1.0" encoding="windows-1252"?>\n<r>\200\374</r>\n' >cp1252.xml
check "windows-1252 input" 0 "€ü" --xpath 'string(/r)' cp1252.xml
printf '<?xml version="1.0" encoding="Shift_JIS"?>\n<r>\223\372\226\173</r>\n' >sjis.xml
check "Shift_JIS input" 0 日本 --xpath 'string(/r)' sjis.xml
same "character reference" "$(xmllint_wasm --encode ISO-8859-2 cp1252.xml | tail -n 1 | od -An -c | tr -d ' \n')" '<r>&#8364;374</r>\n'

# Large output: every byte must arrive.
{ echo '<r>'; seq -f '<i>%g</i>' 380000; echo '</r>'; } >big.xml
same "5 MB canonical XML" "$(xmllint_wasm --c14n big.xml | cksum)" "$(printf '%s' "$(cat big.xml)" | cksum)"
same "5 MB formatted" "$(xmllint_wasm --format - <big.xml | tail -n +2 | sed 's/^  //' | cksum)" "$(cksum <big.xml)"

# Attacks and deep nesting end with a message, not with a trap.
{
  echo '<!DOCTYPE r [<!ENTITY l0 "lol">'
  for i in 1 2 3 4 5 6 7 8 9; do
    printf '<!ENTITY l%d "%s">\n' "$i" "$(printf "&l$((i - 1));%.0s" 1 2 3 4 5 6 7 8 9 10)"
  done
  echo ']><r>&l9;</r>'
} >laughs.xml
check "entity expansion" 4 "" --noout laughs.xml
message "entity expansion message" "Maximum entity amplification factor exceeded"
nested 5000 >deep5000.xml
check "5000 nested elements" 4 "" --huge --noout deep5000.xml
message "nested elements message" "Excessive depth in document"
nested 1500 >deep1500.xml
check "canonical XML of 1500 nested elements" 6 "" --huge --c14n deep1500.xml
message "canonical XML message" "Recursion limit exceeded"
check "RELAX NG with 1500 nested elements" 3 "" --huge --noout --relaxng nested.rng deep1500.xml
message "RELAX NG message" "Recursion limit exceeded"
check "XPath with 5000 parentheses" 10 "" --xpath "$(printf '(%.0s' $(seq 5000))1" shop.xml
message "XPath message" "Recursion limit exceeded"

if [[ $failures -ne 0 ]]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
