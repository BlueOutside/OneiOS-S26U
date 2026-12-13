# Experimental cellular guest services

Adapted from [ASoftware asoft-hosted](https://github.com/alpersamur3/asoft-hosted/tree/f3af69576aff59c8b54058586c95236e7c290244/kernel/hosted-patches/baseband), with MIT notices beside the source. This is built through the hosted kernel's regular `oneios-tool` archive plan. Registration is late, only for a kernel boot with the native cellular flag and host channel 9; channel 7 remains keystore. The user clients require Apple's baseband access entitlement. Firmware download interfaces are never published. Guest logs omit raw arguments, registry property values, and packet contents.

The device uses the 24A446 IOKit interface. Verify the build, entitlement and the absence of conflicting baseband classes before enabling it on a new iOS image. No new patch to Apple's signing, entitlement checks, or activation is required.

The [SM-S948B experiment](../../../../docs/cellular.md#opt-in-native-radio-on-the-galaxy-s26-ultra) uses this same guest driver and protocol policy. OneiOS passes the boot argument only after session and matching-kernel checks and successful worker startup; this does not establish working service on a carrier.

## The switch, and the two device-tree nodes

`oneios-native-cellular=1` is what starts any of this (`oneios_baseband_start` returns at once without it, and now says
so). xnuhost adds it only when its own eligibility passes (`runtime/xnuhost/src/session/board.rs`: an exclusive Takeover
session with `pidof system_server` = 1, Android 17, an image of iOS `24A446` or `24B156`, this kernel's
`oneios-baseband-abi-v1` marker, no Apple `AppleBaseband*` kext in the collection; the S26 Ultra's guest build must be
`24B156` — `native_cellular_guest_build` refuses `24A446` on that board). On the S26 Ultra
(`SM-S948*`/`m3q`/`SM8850`) the session must also pass `s26-cellular=1` (`docs/switches.md`): the board is where this is
being brought up, so it is opt-in per session and never automatic.

`/baseband` in the ADT is the other half: launchd refuses `com.apple.CommCenter.plist` without a device-tree `baseband`
node and loads `com.apple.CommCenter-noncellular.plist` instead, which has no radio module to show. Two shapes are
written (`runtime/loader/src/machine.rs`):

| Board | Node | Properties |
|---|---|---|
| S24 Ultra, S25 Ultra, S26 | `native_cellular` as before | `compatible baseband,n41`, `device_type baseband`, `class` 3, `imeisv` 13, `device-imei` (the IMEI, when one was given) |
| S26 Ultra | `s26_baseband_node` (the session's `s26-cellular=1` on that board) | the same four with `imeisv` 14, plus `device-imei` (32 bytes, zeros when no IMEI was given), `smc-thermal-report-version` 2, `backpowering-pin-count` 0, `default-options` 4, the firmware `config` (40 bytes: ten u32 timing budgets) and the `ppm-max`/`ppm-low`/`ppm-idle-budget` trio |

The S26 Ultra also gets the two nodes and the two /product properties the iPhone18,2 carries for cellular, at the
paths Apple has them (`/arm-io/aop/iop-aop-nub` for `firmware-name` and `has-baseband`; `/product` for
`baseband-chipset` `mav25` and `high-bandwidth-radio` 1). `baseband-chipset` is the property the kernel tree's porting
doc names as the cellular identity launchd and CommCenter's radio-module table go by
(`external/UniXNU/docs/porting/baseband.md` §3.4, where the reference publishes `mav16`); it was the one piece of the
real node missing from every earlier attempt, so an S26 Ultra boot is the first test of it.

Left out of the S26 Ultra node on purpose: `baseband-heb`, `baseband-idc`, `interrupt-parent`, `interrupts` and
`AAPL,phandle` (phandles of nodes this board does not have — a dangling reference is worse than an absent property),
the `function-*` SMC descriptors (they name SMC functions Apple's own kext would call; that kext is not in the
collection), `region-sku` (a placeholder the boot fills from `syscfg`), and `supports-cpms-via-spmi` plus
`backpowering-alias-count`/`backpowering-alias0` (they describe an SPMI channel and a power-controller link this
virtual board does not have).

## The steps, and the line each one leaves

In the order a session takes them. A failure names its own step by the last line that appears.

| # | Step | The line (host `xnuhost.log`, or the guest's console with `ONEIOS BB:`) |
|---|---|---|
| 1 | the session decided for the modem | no line of its own any more: the `/baseband` node follows the session's `s26-cellular=1` on that board, and step 2's line is the first evidence |
| 2 | the bridge device came up with the cellular worker | `cellular: native modem bridge enabled` (its absence leaves `cellular: keeping existing network path (<why>)`, which names the failed prerequisite) |
| 3 | the ADT node made launchd pick the cellular CommCenter | guest `CommCenter` running, no `CommCenter-noncellular` line in launchd's log |
| 4 | the kernel classes registered | `oneios-baseband-abi-v1: 14 operating interfaces published` (or `off: no matching host channel`, `off: a class <name> exists already`, `off: the baseband classes did not register`) |
| 5 | the data units exist | `data interfaces: pdp_ip0 .. pdp_ip9, 10 made; cellular plumbers IPv4 0, IPv6 0` |
| 6 | **the guest matched an interface** | `locationd opens AppleBaseband (user client type 0)` then `<proc> opens interface qmux1 (user client type N)` — the line the 24B156 ABI question turns on |
| 7 | the guest sent its first QMI request | `qmux1: first QMUX frame from <proc>: N bytes, service 11, message 0x002f` (11 is UIM: the card status) |
| 8 | the phone's modem answered over QRTR | host `qmux1 * up: N name service entries, subscription binding B, cards for BSP: slot 1 ICCID IMSI, slot 2 ...` and `qmux1 * UIM c1 first request msg=0x002f, N bytes` |
| 9 | the radio is up for the guest | `host state: link 1, stage 3` |
| 10 | registration and the operator | `qmux1 * NAS c1 first request msg=0x004d, N bytes` (GetServingSystem), then status-bar text in the guest |
| 11 | the data call | `qmux1 * WDS c1 first request msg=0x00af, N bytes` (StartNetworkInterface), and `cellular: data: rmnet_data7..13 ...` from the host |

When a transport cannot be opened the guest sees only "link down", so the host says why: `cellular: qmux1: no transport
to the modem (<errno>)`, and for data `cellular: data: N of rmnet_data7..13 present, missing [...]`.

## What the host side needs

Root in KernelSU's `su` domain, and then only sockets — no binder, no HAL, no `rild`:

- **Control:** `AF_QIPCRTR` (family 42). One socket for the QRTR name service (`NEW_LOOKUP` out, `NEW_SERVER` in: the
  service table) and one per QMI client the guest's CommCenter opens, all from `runtime/bridges/baseband/vendor/qmi`
  (`qmi_core.c`). No `/dev` node is needed on a kernel with `AF_QIPCRTR`; `docs/cellular.md` §1 has the phone's check.
  Already proven from the root domain on this SoC family by the sensor bridge over the same family.
- **Data:** `AF_PACKET`/`SOCK_RAW` on `rmnet_data7..13` (guest `pdp_ip<u>` is `rmnet_data<7+u>`, `baseband/celldata.c`),
  which needs `CAP_NET_RAW` (root has it) and those netdevs to exist and be up — the vendor stack's data call, not
  ours. Not yet proven under One UI's SELinux for `rmnet*`; step 11 above is where a refusal shows.
- SELinux stays enforcing. Nothing here writes NV, a PIN, a slot or a mode: the DENY table in `qmux_proxy.c` refuses
  those, and `Map Provisioning Session To Slot` is answered locally.
