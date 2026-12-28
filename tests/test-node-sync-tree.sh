#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

source "${SCRIPT_DIR}/commonCT.sh"

mkdir -p "${TEST_ROOT}/bin" "${TEST_ROOT}/source/nested" "${TEST_ROOT}/local-target/stale"
printf 'new content\n' >"${TEST_ROOT}/source/.hidden"
printf 'nested content\n' >"${TEST_ROOT}/source/nested/file"
printf 'old content\n' >"${TEST_ROOT}/local-target/stale/file"
local_inode=$(stat -c '%i' "${TEST_ROOT}/local-target")

node_sync_tree "$(hostname -s)" "${TEST_ROOT}/source" "${TEST_ROOT}/local-target"

[[ "$(stat -c '%i' "${TEST_ROOT}/local-target")" == "$local_inode" ]]
[[ -f "${TEST_ROOT}/local-target/.hidden" ]]
[[ "$(cat "${TEST_ROOT}/local-target/nested/file")" == "nested content" ]]
[[ ! -e "${TEST_ROOT}/local-target/stale" ]]
if find "$TEST_ROOT" -maxdepth 1 -name 'local-target.sync.*' -print -quit | grep -q .; then
  echo "not ok - local sync removes staging directory" >&2
  exit 1
fi
echo "ok - local sync updates contents without replacing the mounted directory"

cat >"${TEST_ROOT}/bin/ssh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
while [[ "${1:-}" == "-o" ]]; do shift 2; done
node="${1:?missing ssh destination}"
shift
printf '%s\n' "$node" >"${SSH_NODE_LOG:?}"
exec bash -c "${1:?missing remote command}"
EOF
chmod 0755 "${TEST_ROOT}/bin/ssh"
mkdir -p "${TEST_ROOT}/remote-target/stale"
printf 'old remote content\n' >"${TEST_ROOT}/remote-target/stale/file"
remote_inode=$(stat -c '%i' "${TEST_ROOT}/remote-target")

PATH="${TEST_ROOT}/bin:${PATH}" SSH_NODE_LOG="${TEST_ROOT}/ssh-node" \
  node_sync_tree pve02 "${TEST_ROOT}/source" "${TEST_ROOT}/remote-target"

[[ "$(cat "${TEST_ROOT}/ssh-node")" == "pve02" ]]
[[ "$(stat -c '%i' "${TEST_ROOT}/remote-target")" == "$remote_inode" ]]
[[ -f "${TEST_ROOT}/remote-target/.hidden" ]]
[[ "$(cat "${TEST_ROOT}/remote-target/nested/file")" == "nested content" ]]
[[ ! -e "${TEST_ROOT}/remote-target/stale" ]]
if find "$TEST_ROOT" -maxdepth 1 -name 'remote-target.sync.*' -print -quit | grep -q .; then
  echo "not ok - remote sync removes staging directory" >&2
  exit 1
fi
echo "ok - remote sync targets the CT owner and preserves the mounted directory"
