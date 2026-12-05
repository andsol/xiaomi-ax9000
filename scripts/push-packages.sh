#!/usr/bin/env bash
# Put the package repository of the last build (out/packages) on a router, so
# LuCI (System > Software) can install kernel modules for this firmware.
#
# Usage: scripts/push-packages.sh <main|second|user@host> [--port N] [--force]
#   main, second   take SSH_<NAME>_USER/_IP/_PORT from .env
#   --force        push even if the router runs a different kernel build
# SSH uses your default keys; set AX9000_SSH_KEY to use a specific key file.
#
# Run it again after every flash: sysupgrade drops the repository (it belongs
# to the old kernel) but keeps the line in customfeeds.list.
set -euo pipefail
cd "$(dirname "$0")/.."

SRC=out/packages
DEST=/opt/ax9000-packages
FEEDS=/etc/apk/repositories.d/customfeeds.list
KEY="${AX9000_SSH_KEY:-$HOME/.ssh/id_ed25519_ax9000}"
key_opt=()
[ -f "$KEY" ] && key_opt=(-i "$KEY")

die() { echo "error: $*" >&2; exit 1; }

target="" port=22 force=0
while [ $# -gt 0 ]; do
    case "$1" in
        --port)  port="${2:?--port needs a number}"; shift 2 ;;
        --force) force=1; shift ;;
        -h|--help) sed -n 2,11p "$0"; exit 0 ;;
        -*) die "unknown option: $1" ;;
        *) [ -z "$target" ] || die "one target only"; target="$1"; shift ;;
    esac
done
[ -n "$target" ] || { sed -n 2,11p "$0"; exit 64; }

case "$target" in
    main|second)
        [ -f .env ] || die ".env not found (needed for '$target')"
        name="$(echo "$target" | tr a-z A-Z)"
        # shellcheck disable=SC1091
        set -a; . ./.env; set +a
        user="$(eval echo "\${SSH_${name}_USER:-root}")"
        host="$(eval echo "\${SSH_${name}_IP:-}")"
        port="$(eval echo "\${SSH_${name}_PORT:-22}")"
        [ -n "$host" ] || die "SSH_${name}_IP is not set in .env"
        target="$user@$host" ;;
esac

[ -f "$SRC/packages.adb" ] || die "$SRC/packages.adb not found: run ./build.sh first"
kernel_apk="$(cd "$SRC" && ls kernel-*.apk 2>/dev/null)" || die "no kernel package in $SRC"
[ "$(echo "$kernel_apk" | wc -l)" = 1 ] || die "several kernel packages in $SRC: $kernel_apk"
want="${kernel_apk%.apk}"
size_kb="$(du -sk "$SRC" | cut -f1)"

ssh_r() { ssh "${key_opt[@]}" -o BatchMode=yes -p "$port" "$target" "$@"; }

have="$(ssh_r "apk list --installed kernel 2>/dev/null | cut -d' ' -f1")"
echo "==> Router kernel:     ${have:-unknown}"
echo "==> Repository kernel: $want"
if [ "$have" != "$want" ] && [ "$force" != 1 ]; then
    die "the router does not run this build; flash out/*sysupgrade.bin first (or use --force)"
fi

free_kb="$(ssh_r "df -k /overlay | awk 'NR==2 {print \$4}'")"
[ "$free_kb" -gt $((size_kb + 10240)) ] ||
    die "not enough space on /overlay: ${free_kb} KiB free, ${size_kb} KiB needed plus 10 MiB"

echo "==> Copying $((size_kb / 1024)) MiB to $target:$DEST"
ssh_r "rm -rf $DEST && mkdir -p $DEST"
tar -C "$SRC" -cf - . | ssh_r "tar -C $DEST -xf -"

ssh_r "grep -qxF '$DEST/packages.adb' $FEEDS 2>/dev/null || echo '$DEST/packages.adb' >> $FEEDS"
out="$(ssh_r "apk update 2>&1" || true)"
echo "$out" | grep -F "$DEST" || true
if echo "$out" | grep -F "$DEST" | grep -q UNTRUSTED; then
    die "the router does not trust this signature: its image was built with another key (see keys/ in docs/build.md)"
fi
echo "==> Done. Kernel modules for this build: LuCI > System > Software, or apk add kmod-..."
