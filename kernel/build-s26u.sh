#!/usr/bin/env bash
#
# Build the Galaxy S26 Ultra (SM-S948B) hosted kernel, then check that the binary carries the
# strings you say it should. See docs/HANDOFF-2026-12-13.md.
#
#   wsl -d Ubuntu -- bash /oneios/kernel/build-s26u.sh --expect "wired underflow on enter"
#
# --expect may be repeated. Each string must appear in the built kernel.kc, which is what stops a
# build that silently lost a patch from being staged.

set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TOOLCHAIN=${XNU_LINUX_PREFIX:-$HOME/oneios-toolchain}
OUT_NAME=s26u
EXPECT=()

while [ $# -gt 0 ]; do
	case "$1" in
	--expect)
		[ $# -ge 2 ] || { echo "build-s26u: --expect needs a string" >&2; exit 2; }
		EXPECT+=("$2")
		shift 2
		;;
	-h | --help)
		sed -n '3,9p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
		exit 0
		;;
	*)
		echo "build-s26u: unknown argument $1" >&2
		exit 2
		;;
	esac
done

# A merge leaves conflicted sources in the tree the build reads, and the patches it applies are
# then resolved however git left them. Refuse rather than produce a kernel nobody can explain.
if [ -e "$ROOT/.git/MERGE_HEAD" ]; then
	echo "build-s26u: a merge is in progress; resolve it (or git merge --abort) before building" >&2
	exit 1
fi

# llvm-objcopy from the toolchain must win: the system one cannot rewrite Mach-O and the storage
# component fails with "option is not supported for MachO".
export PATH="$HOME/.cargo/bin:$TOOLCHAIN/unixnu/llvm/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
export XNU_LINUX_PREFIX="$TOOLCHAIN"

LOG=${TMPDIR:-/tmp}/build-s26u-$(date +%Y%m%d-%H%M%S).log
echo "build-s26u: log $LOG"

"$ROOT/tools/oneios-tool/target/release/oneios-tool" build kernel --out "$OUT_NAME" 2>&1 | tee "$LOG"
status=${PIPESTATUS[0]}
if [ "$status" -ne 0 ]; then
	echo "build-s26u: FAILED (exit $status), see $LOG" >&2
	exit "$status"
fi

# Which tree the build actually used. There is more than one kernel-hosted-s26u* directory, and
# editing the wrong one looks completely convincing and changes nothing.
tree=$(sed -n 's/^== tree \(.*\)$/\1/p' "$LOG" | tail -1)
[ -n "$tree" ] && echo "build-s26u: tree $tree"

kc=$(ls -t "$ROOT"/out/kernel/*/kernel.kc 2>/dev/null | head -1)
if [ -z "$kc" ]; then
	echo "build-s26u: no kernel.kc under out/kernel/*/ — nothing to check" >&2
	exit 1
fi
echo "build-s26u: $kc ($(stat -c %s "$kc") bytes, $(date -r "$kc" '+%Y-%m-%d %H:%M'))"

missing=0
for want in ${EXPECT+"${EXPECT[@]}"}; do
	if grep -aqF -- "$want" "$kc"; then
		echo "build-s26u: ok    \"$want\""
	else
		echo "build-s26u: MISSING \"$want\" — the binary does not carry it" >&2
		missing=1
	fi
done

if [ "$missing" -ne 0 ]; then
	echo "build-s26u: the build succeeded but the result is not what you asked for; do not stage it" >&2
	exit 1
fi

echo "build-s26u: ok"
