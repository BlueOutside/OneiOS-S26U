#!/bin/bash
# Compatibility entry point for the hosted OneiOS XNU build. The implementation is oneios-kernel::hosted_build;
# `oneios-tool build kernel` calls it directly, without this script. UniXNU's pinned compiler driver remains external.
#   scripts/bg.sh kernel-hosted env HOSTED_OUT=<name> kernel/build-hosted.sh
#   XNU_FILESET_REFERENCE=1 ...  also the RELEASE reference -> out/kernel/current-hosted*/reference.macho
#   ONEIOS_OS_PROFILE=ios-27.0.1-24A446 ...  the kernel for iOS 27.0.1 (default ios-27.2.1-24B156 since 2026-12-04:
#                                         the phone boots iOS 27.2.1; a kernel or plug-in built for another build on a
#                                         27.0.1 image crash-looped backboardd)
#   ONEIOS_CRYPTO=original ...  append original-corecrypto-only.patch and audit that no source corecrypto is linked
# HOSTED_OUT=NAME selects out/kernel-hosted-NAME, out/hosted-device-NAME and out/kernel/current-hosted-NAME.
# HOSTED_OUT=lead is the default (suffix-less) lead tree. Output: xnu.macho, xnu.macho.build.json and series.txt;
# source mode also writes xnu.macho.crypto-hmac.json. The VM kernel's out/kernel/current is not touched.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HOST=$(uname -s)
case "$HOST" in Linux|Darwin) ;; *) echo "build-hosted: Linux or macOS only" >&2; exit 1 ;; esac
[ -n "${HOSTED_OUT:-}" ] || { echo "build-hosted: set HOSTED_OUT=<your name> (your own work tree; 'lead' is the lead's)" >&2; exit 2; }
[ "$HOSTED_OUT" != lead ] || HOSTED_OUT=
. "$ROOT/kernel/lib/host.sh"
JOBS=${JOBS:-$(host_jobs)}
. "$ROOT/scripts/lib/oneios-tool.sh"
oneios_tool "$ROOT"
case "$ONEIOS_TOOL" in /*) ;; *) ONEIOS_TOOL=$PWD/$ONEIOS_TOOL ;; esac
REFERENCE=()
[ "${XNU_FILESET_REFERENCE:-0}" != 1 ] || REFERENCE=(--reference)
# The layout's own LLVM first: its llvm-objcopy (23) writes the Mach-O late objects the storage archive needs, where the
# host's /usr/bin one (18) refuses them ("option is not supported for MachO"). unixnu-layout.sh installs it there.
toolchain_prefix=${XNU_LINUX_PREFIX:-$ROOT/out/toolchain}
if [ -d "$toolchain_prefix/unixnu/llvm/bin" ]; then
  PATH="$toolchain_prefix/unixnu/llvm/bin:$PATH"
  export PATH
fi
# The build tree is metadata-bound. out/kernel-hosted-NAME holds the staged sources, .cache/xnu-work and a whole XNU
# object tree: 1.6 GiB in tens of thousands of small files, and make stats every one of them on each run. A repository
# on a Windows drive under WSL is drvfs, where creating 1500 small files takes 6.5 s against 43 ms on the VM's own disk
# (measured 2026-12-12, and the hosted build ran 9 of its minutes there). So when the repository is not on a native
# filesystem the tree lives on one and out/kernel-hosted-NAME is a symlink to it; an existing tree is moved over once.
#   ONEIOS_BUILD_DIR=DIR     where the trees live (default: $HOME/.cache/oneios-build)
#   ONEIOS_BUILD_ON_DRVFS=1  keep the tree inside the repository (the layout before 2026-12-12)
hosted_suffix=""
[ -z "${HOSTED_OUT}" ] || hosted_suffix="-${HOSTED_OUT}"
hosted_tree="$ROOT/out/kernel-hosted${hosted_suffix}"
if [ "$HOST" = Linux ] && [ "${ONEIOS_BUILD_ON_DRVFS:-0}" != 1 ]; then
  case "$(stat -f -c %T "$ROOT" 2>/dev/null || echo native)" in
    msdos|vfat|exfat|fuseblk|9p|v9fs|virtiofs|cifs|smb2|smbfs)
      build_dir=${ONEIOS_BUILD_DIR:-$HOME/.cache/oneios-build}
      if [ -d "$hosted_tree" ] && [ ! -L "$hosted_tree" ]; then
        mkdir -p "$build_dir"
        echo "build-hosted: moving the tree to $build_dir (a copy, once: the repository is not on a native filesystem)"
        rm -rf "${build_dir}/kernel-hosted${hosted_suffix}"
        mv "$hosted_tree" "$build_dir/" || {
          echo "build-hosted: could not move $hosted_tree to $build_dir; set ONEIOS_BUILD_DIR to a filesystem with room" >&2
          exit 2
        }
      fi
      if [ ! -e "$hosted_tree" ]; then
        mkdir -p "$build_dir"
        ln -s "${build_dir}/kernel-hosted${hosted_suffix}" "$hosted_tree"
        echo "build-hosted: the tree is $build_dir/kernel-hosted${hosted_suffix} (symlinked as out/kernel-hosted${hosted_suffix})"
      fi
      ;;
  esac
fi
# The Rust builder keeps the former shell ordering and freshness invariants, checked by kernel/tests/host.sh:
#   "$ROOT/kernel/fetch.sh" Droid-VM-UniXNU
#   "$ROOT/kernel/linux/setup-toolchain.sh"
#   [ -x "$TOOLCHAIN/unixnu/CommandLineTools/usr/bin/xnu-host-cc" ] && [ -x "$TOOLCHAIN/unixnu/CommandLineTools/usr/bin/ld" ]
#   [ "$TOOLCHAIN/unixnu" -nt "$ROOT/kernel/linux/unixnu-layout.sh" ]
#   "$ROOT/kernel/linux/unixnu-layout.sh"
# Its archive order is likewise the old shell list:
#   for name in storage board aes keystore fairplay net hid audio codec gpu display; do ...; done
exec "$ONEIOS_TOOL" kernel hosted-build --root "$ROOT" --name "$HOSTED_OUT" \
  --profile "${ONEIOS_OS_PROFILE:-ios-27.2.1-24B156}" --jobs "$JOBS" \
  --crypto "${ONEIOS_CRYPTO:-source}" --tool "$ONEIOS_TOOL" "${REFERENCE[@]}"
