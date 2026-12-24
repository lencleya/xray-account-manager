#!/bin/bash
set -euo pipefail

TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

assert_json() {
    local file="$1"
    local filter="$2"
    jq -e "$filter" "$file" >/dev/null || fail "$file: $filter"
}

cat > "$TEST_DIR/state.json" <<'JSON'
{
  "schema_version": 1,
  "role": "entry",
  "server_name": "entry-test"
}
JSON
assert_json "$TEST_DIR/state.json" '.schema_version == 1 and .role == "entry" and (.server_name | length > 0)'

cat > "$TEST_DIR/entry.json" <<'JSON'
{
  "inbounds": [{"streamSettings": {"network": "raw"}}],
  "outbounds": [{"tag": "to-foreign", "protocol": "vless"}],
  "routing": {"rules": [{"type": "field", "network": "tcp,udp", "outboundTag": "to-foreign"}]}
}
JSON
assert_json "$TEST_DIR/entry.json" '.inbounds[0].streamSettings.network == "raw" and any(.outbounds[]; .tag == "to-foreign") and any(.routing.rules[]; .outboundTag == "to-foreign")'

cat > "$TEST_DIR/exit.json" <<'JSON'
{
  "inbounds": [{
    "streamSettings": {"network": "raw"},
    "settings": {"clients": [{"id": "test-link", "email": "__server_link__entry"}]}
  }],
  "outbounds": [{"tag": "direct", "protocol": "freedom"}]
}
JSON
assert_json "$TEST_DIR/exit.json" '.inbounds[0].streamSettings.network == "raw" and (.inbounds[0].settings.clients[0].email | startswith("__server_link__")) and any(.outbounds[]; .tag == "direct")'

cat > "$TEST_DIR/links.json" <<'JSON'
{
  "schema_version": 1,
  "links": [{
    "type": "entry-to-exit",
    "source_server": "entry-test",
    "target_server": "exit-test",
    "remote_port": 443,
    "remote_uuid": "test-link"
  }]
}
JSON
assert_json "$TEST_DIR/links.json" '.schema_version == 1 and (.links | all(.[]; .source_server != .target_server and .remote_port > 0 and (.remote_port < 65536) and (.remote_uuid | length > 0)))'

cat > "$TEST_DIR/cycle.json" <<'JSON'
{
  "schema_version": 1,
  "links": [
    {"source_server": "entry-test", "target_server": "exit-test", "remote_port": 443, "remote_uuid": "a"},
    {"source_server": "exit-test", "target_server": "entry-test", "remote_port": 443, "remote_uuid": "b"}
  ]
}
JSON
if jq -e '.links | any(.[] as $a; any(.[]; .source_server == $a.target_server and .target_server == $a.source_server))' "$TEST_DIR/cycle.json" >/dev/null; then
    fail "cycle was accepted"
fi

echo "role config tests: OK"
