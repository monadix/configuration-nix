# Refresh all automatically managed dependency versions. Review and commit locks.
update:
    nix flake update
    just update-logseq-vim-deps
    just update-pi-extensions

# Recompute the pnpm dependency hash of the Logseq vim-shortcuts plugin by
# letting the fetcher report it; a matching hash is left untouched.
update-logseq-vim-deps:
    #!/usr/bin/env bash
    set -euo pipefail
    output=$(nix build --no-link --print-out-paths .#logseq-vim-pnpm-deps 2>&1 || true)
    hash=$(sed -n 's/^ *got: *//p' <<<"$output" | head -1)
    if [ -z "$hash" ]; then
        if grep -q '^error:' <<<"$output"; then
            printf '%s\n' "$output" >&2
            exit 1
        fi
        echo "pnpm dependency hash is up to date"
        exit 0
    fi
    if [ "\"$hash\"" = "$(cat modules/home/logseq/_pnpm-deps.nix)" ]; then
        echo "pnpm dependency hash is up to date"
        exit 0
    fi
    printf '"%s"\n' "$hash" > modules/home/logseq/_pnpm-deps.nix
    echo "updated pnpm dependency hash to $hash"

# Sync the extensions lockfile with extensions/_pins.nix.
lock-pi-extensions: (_lock-pi-extensions "install")

# Refresh the extensions lockfile, including floating versions.
update-pi-extensions: (_lock-pi-extensions "update")

# Run npm in a temporary directory against the generated manifest, so no
# package.json or node_modules is written into the checkout.
_lock-pi-extensions action:
    #!/usr/bin/env bash
    set -euo pipefail
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cp "$(nix build --no-link --print-out-paths .#pi-extensions-manifest)/package.json" "$work/"
    if test -f modules/home/agents/pi/extensions/package-lock.json; then
        cp modules/home/agents/pi/extensions/package-lock.json "$work/"
    fi
    WORK="$work" ACTION="{{action}}" nix develop .#pi-extensions --command bash -c '
        cd "$WORK"
        npm "$ACTION" --package-lock-only --ignore-scripts --legacy-peer-deps --no-audit
    '
    cp "$work/package-lock.json" modules/home/agents/pi/extensions/package-lock.json
