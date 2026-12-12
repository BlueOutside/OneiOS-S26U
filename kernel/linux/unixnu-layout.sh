#!/bin/bash
# Arrange out/toolchain (xnu-linux-toolchain: cctools-port, mig, iig, lzfse, tcsh, unifdef) the way UniXNU's Linux
# kernel step expects its toolchain (scripts/unixnu/kernel.py linux_env, scripts/linux/setup-toolchain.py), in
# out/toolchain/unixnu, without root and without building LLVM:
#   llvm/bin/clang                       the host's clang (no __builtin_xnu_type_*: the series carries
#                                        xnu-linux-toolchain's portable-kalloc-type-builtins.patch instead)
#   CommandLineTools/usr/bin             cctools' ld64 and Mach-O tools, mig, UniXNU's shims (cc, codesign, gm4,
#                                        install, plutil), our clang wrapper (arm64e), xnu-host-cc
#   CommandLineTools/usr/libexec/migcom
#   XcodeDefault.xctoolchain/usr/bin/iig the Python iig of xnu-linux-toolchain, with the two xnu-12377 fixes
#                                        (`oneios-tool kernel iig-fix`: Rust, built when missing or stale)
#   bin/lzfse, usrbin/{xcrun,plutil,codesign}  UniXNU's shims; build-linux.sh binds them into /usr/bin
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
SRC=${XNU_LINUX_PREFIX:-$ROOT/out/toolchain}
# The real path: a worktree whose out/ (or out/toolchain) links to the main checkout's must not write its own path
# into the shared layout's links, or they all break when that worktree is removed (2026-11-25: every ld, mig and
# clang link named OneiOS-wt/codec-irq/out/toolchain/... after that worktree went, and both release kernels failed).
SRC=$(cd "$SRC" && pwd -P)
DST=$SRC/unixnu
# UNIXNU_LAYOUT_SRC: another UniXNU checkout to take the shims from (kernel/tests/host.sh uses a made-up one)
UNIXNU=${UNIXNU_LAYOUT_SRC:-$ROOT/external/Droid-VM-UniXNU}
[ -x "$SRC/cctools/bin/ld" ] && [ -x "$SRC/bin/migcom" ] || { echo "unixnu-layout: run kernel/linux/setup-toolchain.sh first" >&2; exit 1; }
# Every input is checked before the old layout is removed: a missing one stops here and leaves the layout that worked
# (YMGPwcca/OneiOS 5d5ed36b: on a clean checkout UniXNU was not fetched yet, and the layout was removed, then failed).
# Run by hand on a clean checkout, the pin is fetched first (build-hosted.sh fetches it before it calls this).
[ -n "${UNIXNU_LAYOUT_SRC:-}" ] || [ -d "$UNIXNU" ] || "$ROOT/kernel/fetch.sh" Droid-VM-UniXNU
for need in "$UNIXNU"/scripts/linux/{cc,codesign,gm4,install,plutil,xcrun,setup-toolchain.py} "$ROOT/kernel/linux/clang-wrapper" \
    "$SRC"/bin/{tcsh,mig,iig,lzfse,unifdef} "$SRC/src/cctools-port/cctools/libmacho/.libs/libmacho.a" \
    "$SRC/src/cctools-port/cctools/libstuff/.libs/libstuff.a"; do
  [ -f "$need" ] || { echo "unixnu-layout: $need is missing (the old layout is kept)" >&2; exit 1; }
done
CLT=$DST/CommandLineTools/usr
XCT=$DST/XcodeDefault.xctoolchain/usr
rm -rf "$DST"
mkdir -p "$DST/llvm/bin" "$DST/bin" "$CLT/bin" "$CLT/lib" "$CLT/libexec" "$CLT/include" "$XCT/bin"
# A host clang without Apple's pointer authentication cannot compile this kernel: corecrypto's archives then stop with
# "unknown argument: '-fptrauth-intrinsics'" minutes into the build, after the layout has already replaced the one that
# worked. The flag is only accepted for an arm64e target, so that is how this asks (clang 18 on the PC of 2026-11-12
# fails, clang 20 and 23 pass). XNU_LINUX_CLANG still wins; otherwise the newest on PATH, then a refusal here where the
# cause is visible.
#
# The probe is the floor, not the whole story, and only 23 clears it on the PC of 2026-12-12: clang 20 takes the flags
# and then fails corecrypto-2023's `__ptrauth(ptrauth_key_process_independent_code, 1,
# ptrauth_string_discriminator(...))` ("expected ')'", "field '__ptrauth' declared as a function" in ccrng.h through
# CC_SPTR), so the kernel needs 23 in practice. It also means a kernel that panics with "PAC failure from kernel with DA
# key" is not explained by a compiler swap on this machine: 23 is the only one that links one.
ptrauth() {
  "$1" -target arm64e-apple-ios27.0 -fptrauth-intrinsics -fptrauth-calls -fptrauth-returns -fsyntax-only -x c \
    /dev/null >/dev/null 2>&1
}
if [ -n "${XNU_LINUX_CLANG:-}" ]; then
  HOST_CLANG=$(command -v "$XNU_LINUX_CLANG") || {
    echo "unixnu-layout: XNU_LINUX_CLANG=$XNU_LINUX_CLANG is not on PATH" >&2
    exit 1
  }
  ptrauth "$HOST_CLANG" || {
    echo "unixnu-layout: $HOST_CLANG (XNU_LINUX_CLANG) takes no -fptrauth-intrinsics for arm64e: it cannot build this kernel" >&2
    exit 1
  }
else
  HOST_CLANG=
  for candidate in clang clang-23 clang-22 clang-21 clang-20 clang-19 clang-18; do
    path=$(command -v "$candidate" 2>/dev/null) || continue
    if ptrauth "$path"; then
      HOST_CLANG=$path
      break
    fi
  done
  [ -n "$HOST_CLANG" ] || {
    echo "unixnu-layout: no clang on PATH takes -fptrauth-intrinsics for arm64e (clang 20 does on the PC of 2026-12-12);" >&2
    echo "unixnu-layout: install one or name one with XNU_LINUX_CLANG" >&2
    exit 1
  }
fi
ln -s "$HOST_CLANG" "$DST/llvm/bin/clang"
# A versioned clang's C++ driver is clang++-NN next to it, not clang++ (which on this PC is the host's 18): clang-20
# gets clang++-20.
ln -s "${HOST_CLANG/clang/clang++}" "$DST/llvm/bin/clang++"
for tool in "$SRC"/cctools/bin/*; do ln -s "$tool" "$CLT/bin/$(basename "$tool")"; done
# ld is the one tool that cannot be that plain link: cctools' ld64 loads the libLTO of the LLVM it was configured against
# (through its RUNPATH), and a host whose kernel clang is newer gets a reader that refuses the kernel's bitcode and kills
# the fileset reference's LTO link ("Unknown attribute kind (102) (Producer: 'LLVM23.1.8' Reader: 'LLVM 18.1.3')").
# kernel/linux/ld-wrapper loads the libLTO of this layout's own clang for that one process instead.
rm -f "$CLT/bin/ld"
install -m755 "$ROOT/kernel/linux/ld-wrapper" "$CLT/bin/ld"
# The LLVM tools of the host, at the version of the clang this layout links rather than the newest installed: they
# rewrite the objects that clang makes, and a layout whose compiler is 20 has no reason to hand its Mach-O writes to
# 23. They must be at least 20: the storage archive's late-object step globalizes a symbol, and `llvm-objcopy 18`
# (the host's /usr/bin one) answers "option is not supported for MachO" for `--globalize-symbol` (it does handle
# `--remove-section`, which is why the failure looked unrelated). build-hosted.sh puts this layout's llvm/bin first
# on PATH for that step (2026-12-12: the tree's re-layout linked 18 back and the build stopped there).
CLANG_MAJOR=$(readlink -f "$HOST_CLANG" | sed -n 's|.*/llvm-\([0-9][0-9]*\)/.*|\1|p')
llvm_tool() {
  for candidate in "$1-${CLANG_MAJOR}" "$1-23" "$1-22" "$1-21" "$1-20" "$1-19" "$1"; do
    path=$(command -v "$candidate" 2>/dev/null) || continue
    [ -n "$path" ] && { echo "$path"; return 0; }
  done
  return 1
}
# dsymutil and the other LLVM tools xnu's makefiles ask xcrun for
for tool in dsymutil; do
  path=$(llvm_tool "$tool") || path=$(command -v "$tool" || command -v "llvm-$tool")
  ln -s "$path" "$CLT/bin/$tool"
done
for tool in llvm-objcopy llvm-nm llvm-strip llvm-readobj llvm-otool; do
  path=$(llvm_tool "$tool") || continue
  ln -sf "$path" "$DST/llvm/bin/$tool"
done
echo "unixnu-layout: clang $CLANG_MAJOR, LLVM tools $(readlink -f "$DST/llvm/bin/llvm-objcopy" 2>/dev/null || echo none)" >&2
for shim in cc codesign gm4 install plutil; do install -m755 "$UNIXNU/scripts/linux/$shim" "$CLT/bin/$shim"; done
install -m755 "$ROOT/kernel/linux/clang-wrapper" "$CLT/bin/clang"
ln -s clang "$CLT/bin/clang++"
# The three shims UniXNU's installer writes to /usr/bin as root (USR_BIN_SHIMS); build-linux.sh binds them there.
mkdir -p "$DST/usrbin"
for shim in xcrun plutil codesign; do install -m755 "$UNIXNU/scripts/linux/$shim" "$DST/usrbin/$shim"; done
ln -s ../usrbin/xcrun "$DST/bin/xcrun"
# xnu's SETUP/config/doconf starts with #!/bin/csh; a host without csh gets the toolchain's tcsh there the same way.
install -m755 "$SRC/bin/tcsh" "$DST/usrbin/csh"
install -m755 "$SRC/bin/mig" "$CLT/bin/mig"
ln -s "$SRC/bin/migcom" "$CLT/libexec/migcom"
for tool in unifdef tcsh csh; do ln -s "$SRC/bin/$tool" "$CLT/bin/$tool"; done
ln -s "$SRC/bin/lzfse" "$DST/bin/lzfse"
# Host tools the driver looks for on PATH before it sets its own (unifdef, and csh for xnu's doconf).
mkdir -p "$DST/hostbin"
for tool in unifdef tcsh csh; do ln -s "$SRC/bin/$tool" "$DST/hostbin/$tool"; done
# xnu's makefiles ask sw_vers for the host version (only to print it): the macOS release of this XNU.
printf '#!/bin/sh\ncase "${1:-}" in -productVersion) echo 26.5 ;; -buildVersion) echo 25F71 ;; *) printf "ProductName:\\tmacOS\\nProductVersion:\\t26.5\\n" ;; esac\n' > "$DST/hostbin/sw_vers"
chmod +x "$DST/hostbin/sw_vers"
# iig: a copy with the fixes iOSPlus10's scripts/laurel/ios26-iig-fix.py found for xnu-12377's .iig files
# (`oneios-tool kernel iig-fix`, kernel/linux/iig-fix.py until 2026-11-13; ONEIOS_TOOL=PATH names another binary).
cp "$SRC/bin/iig" "$XCT/bin/iig"
. "$ROOT/scripts/lib/oneios-tool.sh"
oneios_tool "$ROOT"
"$ONEIOS_TOOL" kernel iig-fix "$XCT/bin/iig"
chmod +x "$XCT/bin/iig"
# Host headers and libraries of xnu's SETUP tools: cctools' <mach-o/*.h> and libmacho/libstuff, and UniXNU's
# xnu-host-cc with its prefix header and copyfile.h (`oneios-tool kernel host-cc`: the texts are read from its
# setup-toolchain.py, never run, so they stay in step with the pin; an inline Python import of it until 2026-11-21).
cp -R "$SRC/cctools/include/." "$CLT/include/"
cp "$SRC/src/cctools-port/cctools/libmacho/.libs/libmacho.a" "$SRC/src/cctools-port/cctools/libstuff/.libs/libstuff.a" "$CLT/lib/"
"$ONEIOS_TOOL" kernel host-cc "$UNIXNU/scripts/linux/setup-toolchain.py" "$CLT" "$HOST_CLANG"
echo "unixnu-layout: $DST"
