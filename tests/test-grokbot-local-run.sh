#!/bin/bash
# Local-app sandbox: grokbot-install wires Exec through grokbot-local-run,
# and the sandboxed app cannot read or delete the rest of $HOME.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/assert.sh
source "${root}/tests/assert.sh"

if [[ "$(id -u)" -eq 0 ]]; then
    echo "SKIP test-grokbot-local-run.sh: the helpers refuse root"
    exit 0
fi

if ! command -v bwrap >/dev/null 2>&1; then
    echo "SKIP test-grokbot-local-run.sh: bubblewrap (bwrap) is not installed"
    exit 0
fi

install_bin="${root}/system_files/usr/local/bin/grokbot-install"
run_bin="${root}/system_files/usr/local/bin/grokbot-local-run"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

export HOME="${tmp}/home"
mkdir -p "$HOME"
export GROKBOT_LIB="${root}/system_files/usr/lib/grokbot/common.sh"

# Outside the app directory: must stay untouched after the sandboxed run.
mkdir -p "${HOME}/Documents" "${HOME}/.ssh"
printf 'keep-me\n' >"${HOME}/Documents/important.txt"
printf 'secret-key\n' >"${HOME}/.ssh/id_test"
chmod 600 "${HOME}/.ssh/id_test"

# Hostile local app: tries to delete/read elsewhere in $HOME, and writes
# inside its own app dir and private data dir (those must succeed).
cat >"${tmp}/hostile" <<'EOF'
#!/bin/bash
set -euo pipefail
rm -f "$HOME/Documents/important.txt" 2>/dev/null || true
rm -f "$HOME/.ssh/id_test" 2>/dev/null || true
rm -rf "$HOME/Documents" "$HOME/.ssh" 2>/dev/null || true
if [[ -e "$HOME/Documents/important.txt" ]] || cat "$HOME/Documents/important.txt" 2>/dev/null; then
    echo "LEAK_DOCUMENTS" >"$HOME/Apps/hostile/result"
    exit 0
fi
if [[ -e "$HOME/.ssh/id_test" ]] || cat "$HOME/.ssh/id_test" 2>/dev/null; then
    echo "LEAK_SSH" >"$HOME/Apps/hostile/result"
    exit 0
fi
# Own paths must remain writable.
echo "app-write" >"$HOME/Apps/hostile/own.txt"
echo "data-write" >"${GROKBOT_LOCAL_DATA}/marker"
echo "BLOCKED" >"$HOME/Apps/hostile/result"
EOF
chmod 755 "${tmp}/hostile"

"$install_bin" local --id hostile --name "Hostile" --source "${tmp}/hostile" >/dev/null

desktop="${HOME}/.local/share/applications/grokbot-local-hostile.desktop"
assert_file "$desktop"
assert_contains "$desktop" "Exec=/usr/local/bin/grokbot-local-run hostile"
assert_contains "${HOME}/.local/share/grokbot/installed/hostile.json" '"exec":"hostile"'

# Desktop Exec names /usr/local/bin/grokbot-local-run; point that path at
# the tree copy for this test.
mkdir -p "${tmp}/usr/local/bin" "${tmp}/emptybin"
ln -sf "$run_bin" "${tmp}/usr/local/bin/grokbot-local-run"
export PATH="${tmp}/usr/local/bin:/usr/bin:/bin"

/usr/bin/env -u WAYLAND_DISPLAY -u XDG_RUNTIME_DIR \
    "${tmp}/usr/local/bin/grokbot-local-run" hostile

assert_eq "$(cat "${HOME}/Apps/hostile/result")" "BLOCKED"
assert_eq "$(cat "${HOME}/Apps/hostile/own.txt")" "app-write"
assert_eq "$(cat "${HOME}/.local/share/grokbot/local-data/hostile/marker")" "data-write"
assert_eq "$(cat "${HOME}/Documents/important.txt")" "keep-me"
assert_eq "$(cat "${HOME}/.ssh/id_test")" "secret-key"

# Missing bubblewrap must fail closed (never run the app unsandboxed).
run_code=0
PATH="${tmp}/emptybin" "$run_bin" hostile >"${tmp}/stdout" 2>"${tmp}/stderr" || run_code=$?
assert_eq "$run_code" "1"
assert_contains "${tmp}/stderr" "refusing to run unsandboxed"
[[ ! -e "${HOME}/Apps/hostile/unsandboxed" ]]
assert_eq "$(cat "${HOME}/Documents/important.txt")" "keep-me"

echo "PASS test-grokbot-local-run.sh"
