#!/usr/bin/env bash
# tool_server_test.sh — audit_mcp_server.py against fake stdio servers, offline.
#
# What must hold:
#   * a well described server and a consistent repo report no gap
#   * vague names, missing annotations, undescribed parameters, hidden characters
#     and an unstable tool order are each a GAP
#   * both handshakes work: `initialize`, and a server that refuses it
#   * a version mismatch, a missing or glued ownership marker and an unpinned
#     publisher are each a GAP
#   * no server, a log line on stdout or a silent server exits 2, not a traceback
#
# Exit: 0 on PASS, 1 on FAIL.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUDIT="${HERE}/../skills/tool-server/scripts/audit_mcp_server.py"
tmp=$(mktemp -d)
trap 'rm -rf "${tmp}"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }
has() { grep -qF -- "$2" <<<"$1" || fail "expected '$2' in: $1"; }

cat > "${tmp}/server.py" <<'PY'
import json, sys

mode = sys.argv[1]
calls = 0


def tool(name, sibling, hint=True):
    return {
        "name": name,
        "title": name.replace("_", " "),
        "description": f"Return one item in full. Use it once the id is known; `{sibling}` finds ids.",
        "inputSchema": {
            "type": "object",
            "properties": {"item_id": {"type": "string", "description": "An id, e.g. `a1`."}},
        },
        "outputSchema": {"type": "object"},
        "annotations": {"readOnlyHint": hint},
    }


good = [tool("get_item", "find_items"), tool("find_items", "get_item"), tool("list_kinds", "get_item")]
bad = [
    {"name": "render", "description": "render", "inputSchema": {"type": "object", "properties": {"x": {}}}},
    {**tool("delete_item", "render"), "description": "Delete one item for good.\u200b " + "x" * 60},
]
if mode == "silent":
    sys.stdin.read()
if mode == "noisy":
    print("starting up", flush=True)
for line in sys.stdin:
    message = json.loads(line)
    if "id" not in message:
        continue
    if "method" not in message:
        continue
    if mode == "asking":
        print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "method": "ping"}), flush=True)
        if json.loads(sys.stdin.readline()).get("result") != {}:
            sys.exit("the ping was not answered")
    while mode == "chatty":  # talks for ever and never answers
        print('{"jsonrpc": "2.0", "method": "notifications/message"}', flush=True)
    reply = {"jsonrpc": "2.0", "id": message["id"]}
    if message["method"] == "initialize":
        if mode == "stateless":
            reply["error"] = {"code": -32601, "message": "no initialize"}
        else:
            reply["result"] = {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}}}
    elif mode == "stateless" and "_meta" not in message["params"]:
        reply["error"] = {"code": -32602, "message": "_meta missing"}
    else:
        calls += 1
        tools = bad if mode == "bad" else good
        if mode == "shuffled" and calls % 2 == 0:
            tools = tools[::-1]
        if mode == "endless":
            reply["result"] = {"tools": tools, "nextCursor": "2"}
        elif mode == "paged":
            first = "cursor" not in message["params"]
            reply["result"] = {"tools": tools[:1], "nextCursor": "2"} if first else {"tools": tools[1:]}
        else:
            reply["result"] = {"tools": tools}
    print(json.dumps(reply), flush=True)
PY
run() { python3 "${AUDIT}" --command "python3 ${tmp}/server.py $1" --timeout "${2:-20}" --fail-on-gaps 2>&1; }

# --- 1: the tools --------------------------------------------------------------
for mode in good stateless paged asking; do
    out=$(run "${mode}") || fail "${mode}: exit $?: ${out}"
    has "${out}" "PASS tool count: 3"
    has "${out}" "0 gap(s)"
done

out=$(run bad); [[ $? -eq 1 ]] || fail "bad server: expected exit 1: ${out}"
has "${out}" "GAP  tool naming: not verb_noun, says no resource: render"
has "${out}" "render: restates the name"
has "${out}" "render: no readOnlyHint"
has "${out}" "NOTE open-world hints: render"
has "${out}" "delete_item: read-only, but the name says it writes"
has "${out}" "GAP  parameter descriptions: render: x"
has "${out}" "GAP  hidden characters: delete_item: U+200B"

# a gap the project keeps on purpose is a NOTE, and only that one
out=$(python3 "${AUDIT}" --command "python3 ${tmp}/server.py bad" --accept "tool naming")
has "${out}" "NOTE tool naming: accepted: not verb_noun"
has "${out}" "GAP  descriptions"

# tools that share a problem are named once; the SDK's string wrapper is no schema
python3 - > "${tmp}/same.json" <<'PY'
import json
wrapped = {"type": "object", "properties": {"result": {"type": "string"}}}
names = ("get_a", "get_b", "get_c")
print(json.dumps([{"name": n, "outputSchema": wrapped} for n in names]))
PY
out=$(python3 "${AUDIT}" --input "${tmp}/same.json")
has "${out}" "GAP  titles: all 3 tools: no title"
has "${out}" "NOTE output schemas: all 3 tools: only wraps text"

out=$(run shuffled); has "${out}" "GAP  tool order"

# --- 2: failures are named, exit 2 ----------------------------------------------
out=$(run noisy); [[ $? -eq 2 ]] || fail "noisy server: ${out}"
has "${out}" "logs belong on stderr"
out=$(run endless); [[ $? -eq 2 ]] || fail "endless pages: ${out}"
has "${out}" "repeats the cursor"
out=$(run silent 1); [[ $? -eq 2 ]] || fail "silent server: ${out}"
has "${out}" "no answer to initialize"
out=$(run chatty 1); [[ $? -eq 2 ]] || fail "chatty server: ${out}"
has "${out}" "no answer to initialize"
out=$(python3 "${AUDIT}" --command "${tmp}/absent" 2>&1); [[ $? -eq 2 ]] || fail "absent server: ${out}"
grep -q Traceback <<<"${out}" && fail "absent server gives a traceback"
echo '{"tools": "x"}' > "${tmp}/broken.json"
python3 "${AUDIT}" --input "${tmp}/broken.json" >/dev/null 2>&1; [[ $? -eq 2 ]] || fail "broken input accepted"

for broken in '[{"name": "get_item", "annotations": [1]}]' '[{"name": 3}]'; do
    out=$(python3 "${AUDIT}" --input - 2>&1 <<<"${broken}"); [[ $? -eq 2 ]] || fail "accepted ${broken}"
    grep -q Traceback <<<"${out}" && fail "traceback on ${broken}"
done
has "$(python3 "${AUDIT}" --input - <<<'[{"name": "get_item\n"}]')" "GAP  tool names valid"
python3 - "${AUDIT}" <<'PY' || fail "a server that never reads blocks the write"
import importlib.util, sys
spec = importlib.util.spec_from_file_location("audit", sys.argv[1])
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)
session = audit.Stdio([sys.executable, "-c", "import time; time.sleep(60)"], 1)
try:
    session.send({"method": "x" * 1_000_000})
except audit.ServerError:
    sys.exit(0)
sys.exit(1)
PY

# --- 3: the packaging ------------------------------------------------------------
repo="${tmp}/repo"; mkdir -p "${repo}/.github/workflows"
printf '[project]\nname = "yourproject"\nversion = "1.2.0"\nreadme = "README.md"\n' > "${repo}/pyproject.toml"
printf '# yourproject\n<!-- mcp-name: io.github.owner/yourproject -->\n' > "${repo}/README.md"
cat > "${repo}/server.json" <<'JSON'
{"name": "io.github.owner/yourproject", "description": "Does one thing.", "version": "1.2.0",
 "packages": [{"registryType": "pypi", "identifier": "yourproject", "version": "1.2.0"}]}
JSON
echo '{"maintainers": ["owner"]}' > "${repo}/glama.json"
printf 'FROM scratch\nCMD ["yourproject", "mcp"]\n' > "${repo}/Dockerfile"
echo MIT > "${repo}/LICENSE"
cat > "${repo}/.github/workflows/release.yml" <<'YML'
permissions:
  id-token: write
run: |
  curl -o p https://example.com/releases/download/v1/mcp-publisher && sha256sum -c sums
  ./mcp-publisher login github-oidc
YML
audit_repo() { python3 "${AUDIT}" --repo-path "${repo}" 2>&1; }
out=$(audit_repo); has "${out}" "0 gap(s)"

# a URL may be a proxy target or just an argument, so it is a question, not a gap
cp "${repo}/Dockerfile" "${tmp}/Dockerfile"
printf 'FROM scratch\nCMD ["yourproject", "--api", "https://example.com"]\n' > "${repo}/Dockerfile"
out=$(audit_repo); has "${out}" "NOTE Dockerfile: starts with a URL"; has "${out}" "0 gap(s)"
cp "${tmp}/Dockerfile" "${repo}/Dockerfile"

sed -i.bak 's/"version": "1.2.0",$/"version": "1.1.0",/' "${repo}/server.json"
out=$(audit_repo); has "${out}" "NOTE registry version: 1.1.0"; has "${out}" "0 gap(s)"
mv "${repo}/server.json.bak" "${repo}/server.json"
sed -i.bak 's/"version": "1.2.0"}/"version": "1.1.0"}/' "${repo}/server.json"
has "$(audit_repo)" "GAP  pypi version: disagree: 1.1.0, 1.2.0"
mv "${repo}/server.json.bak" "${repo}/server.json"

# another directory's file is optional, and an odd shape is a finding, not a crash
mv "${repo}/glama.json" "${tmp}/glama.json"
out=$(audit_repo); has "${out}" "NOTE glama.json: missing"; has "${out}" "0 gap(s)"
echo '{"maintainers": 1}' > "${repo}/glama.json"
has "$(audit_repo)" "GAP  glama.json: names no maintainers"
mv "${tmp}/glama.json" "${repo}/glama.json"
cp "${repo}/server.json" "${tmp}/server.json"
echo '{"name": "io.github.owner/yourproject", "description": "x", "version": "1", "packages": 1}' > "${repo}/server.json"
has "$(audit_repo)" "packages is not a list of objects"
cp "${tmp}/server.json" "${repo}/server.json"

# the registry takes one exact version; `x` inside a prerelease tag is no range
for version in '^1.2.0' '1.x' 'latest'; do
    sed -i.bak "s/\"version\": \"1.2.0\"/\"version\": \"${version}\"/g" "${repo}/server.json"
    has "$(audit_repo)" "not one exact version: ${version}"
    mv "${repo}/server.json.bak" "${repo}/server.json"
done
for version in '1.2.0-next.1' '1.2.0+build.x'; do
    sed -i.bak "s/\"version\": \"1.2.0\"/\"version\": \"${version}\"/g" "${repo}/server.json"
    grep -qF "not one exact" <<<"$(audit_repo)" && fail "${version} is taken for a range"
    mv "${repo}/server.json.bak" "${repo}/server.json"
done

printf 'mcp-name: io.github.owner/yourproject.\n' > "${repo}/README.md"
has "$(audit_repo)" "GAP  pypi ownership"

sed -i.bak 's#releases/download/v1#releases/latest/download#' "${repo}/.github/workflows/release.yml"
has "$(audit_repo)" "pin a version"

# crates.io strips comments, so a hidden marker does not count there
printf '[package]\nname = "yourproject"\nversion = "1.2.0"\n' > "${repo}/Cargo.toml"
sed -i.bak 's/"pypi"/"cargo"/' "${repo}/server.json"
printf '<!-- mcp-name: io.github.owner/yourproject -->\n' > "${repo}/README.md"
has "$(audit_repo)" "GAP  cargo ownership"
printf -- '- mcp-name: io.github.owner/yourproject\n' > "${repo}/README.md"
has "$(audit_repo)" "PASS cargo ownership"
printf 'readme = "CRATE.md"\n' >> "${repo}/Cargo.toml"; echo '# yourproject' > "${repo}/CRATE.md"
has "$(audit_repo)" "GAP  cargo ownership"

echo "PASS: tool_server_test"
