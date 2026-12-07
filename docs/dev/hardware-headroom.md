# Unused hardware: what else the AX9000 can do

A survey of hardware features that this build (OpenWrt 25.12, `qualcommax/ipq807x`)
does not use yet, and of what the stock Xiaomi firmware (MiWiFi RA70 1.0.168, device
tree `AP-HK14`) did with them. Observations come from a router running this project's
image and from the stock device tree. Each item lists its expected benefit, cost and
risk so it can be picked up as a separate piece of work; items 1, 2 and 4 have been
done (see their sections).

## Summary

| # | Item | Benefit | Cost | Risk |
|---|------|---------|------|------|
| 1 | HE160 on the QCN9074 (phy3) | double PHY rate on lower 5 GHz | UCI setting | low (DFS fallback); **tested** |
| 2 | Kernel crash log (ramoops) | panics survive a reboot | DT region + kmod | low; **done** |
| 3 | Mesh button | user-assignable action | hotplug script + UCI | low |
| 4 | LED daemon CPU use | less heat, quieter fan | code change in `ax9000-ledd` | low; **done** |
| 5 | CPU idle states (power collapse) | lower idle temperature | device tree | medium (hangs if TZ refuses) |
| 6 | PMIC ADC sensors | extra temperatures and supply voltage | LuCI/rpcd | none |
| 7 | Reclaim the 16 MB NSS reservation | +16 MB RAM | device tree | low to medium |
| 8 | NSS / PPE offload | hardware NAT, bridging, Wi-Fi offload | wired PPE offload: comes with the next OpenWrt release; Wi-Fi offload: out of tree | medium (PPE) to high (NSS) |

## 1. 160 MHz on the lower 5 GHz radio (QCN9074, phy3)

- `iw phy` reports `HE160/5GHz` and VHT `Supported Channel Width: 160 MHz, 80+80 MHz`
  for phy3, with 4x4 antennas (`TX 0xf RX 0xf`).
- Channels 36-64 (5170-5330 MHz) are exactly one 160 MHz block, so the 5150-5350 MHz
  limit of this build (see [../radio.md](../radio.md)) does not prevent it. Xiaomi
  advertised this radio as 4x4 160 MHz (4804 Mbit/s).
- Channels 52-64 are DFS: hostapd runs a 60 s CAC on start, and a radar event drops the
  AP to a narrower width or another channel.
- Setting: `uci set wireless.radioN.htmode='HE160'` on the phy3 radio, channel 36.
- Tested on the device: hostapd runs a 60 s CAC (`DFS-CAC-START ... width=2,
  seg0=50`), then `DFS-CAC-COMPLETED success=1`, and the AP runs at
  `channel 36 (5180 MHz), width: 160 MHz, center1: 5250 MHz` with the BDF of this
  project.
- Client test (Intel BE202, Windows, 2x2, about -45 dBm): the link comes up at
  160 MHz in both directions, AP TX `2401.9 MBit/s 160MHz HE-MCS 11 HE-NSS 2`
  (Windows reports 2402 Mbit/s receive). A single-stream HTTP download of a 300 MB
  file served by the AP itself (uhttpd from tmpfs) reached about 795 Mbit/s with
  the AP's CPU mostly idle, so the limit there is one TCP stream to the AP's own web
  server, not the radio.
- A client limited to 80 MHz keeps working at 80 MHz on the same AP.
- phy1 reports HE160 too, but 160 MHz there takes the AP down (no 160 MHz block in
  149-165). LuCI offered it on both radios; `patches/feeds/luci/0001-...` makes the
  wireless page offer only the widths the band's channels can carry. Checked on the
  device: phy1 offers up to 80 MHz, phy3 up to 160 MHz.
- Related: the IPQ8074 upper 5 GHz radio (phy1) also reports HE160 and 4x4
  (`0xf0`), but only channels 149-165 are usable there, so 80 MHz (149-161) is its
  maximum.

## 2. Kernel crash log (ramoops)

- The flash layout has a 1 MiB partition labelled `pstore` (mtd19), inherited from
  the stock layout. It is empty (all `0xff`), and the stock kernel has no pstore,
  mtdoops or ramoops support either.
- **Flash does not work.** Tested with `mtdoops mtddev=pstore` and a sysrq crash: the
  NAND controller cannot write from a panic (`qcom-nandc 79b0000.nand-controller:
  failure in submitting status descriptor`, `mtdoops: write failure at 0`). The
  BAM DMA path needs interrupts. `mtdpstore` uses the same `mtd_panic_write()`.
- **RAM works.** `ramoops` with a 1 MiB region at `0x40f00000` (top of the unused NSS
  reservation, `no-map`) kept both the dmesg record (`Panic#1`, with the call trace)
  and the console record across the reboot after a sysrq panic. After a plain
  `reboot`, the region came back empty: the warm reset of a normal reboot does not
  keep it, the reset after a panic does. A hang caught by the watchdog has not been
  tried.
- Implemented: `patches/openwrt/0203-...` shrinks the `nss@40000000` reservation to
  15 MiB and adds `ramoops@40f00000` (six 128 KiB dmesg records, 256 KiB console);
  `config/ax9000.config` installs `kmod-ramoops`. `kmod-pstore` and `kmod-ramoops`
  load in preinit (`/etc/modules-boot.d`), so `/etc/init.d/boot` mounts
  `/sys/fs/pstore` on its own. `scripts/verify-image.sh pstore` checks both parts.
- After a crash: `ls /sys/fs/pstore`, read `dmesg-ramoops-0`, then delete the files
  to free the records.
- A future NSS port would need the full 16 MiB back; move the ramoops region then.

## 3. Mesh button

- GPIO 46, labelled "Mesh" on the case, is mapped as `KEY_WPS_BUTTON` (`label = "wps"`)
  in `ipq8072-ax9000.dts`. With WPS off it does nothing.
- An `/etc/rc.button/wps` replacement (or a hotplug handler) driven by a UCI option
  could toggle the X light, force night mode, or switch Wi-Fi off and on, configurable
  from the LED page. WPS should stay available as one of the choices.

## 4. LED daemon CPU use

- With the breathing effect active, `ax9000-ledd` used about 40 CPU ticks in 10 s,
  i.e. ~4 % of one core, all the time. `ax9000-fand` used ~4 ticks in the same period.
- About 2.7 % was user time (the ucode interpreter) and 1.2 % system time, so the
  cost was in re-running the whole tick 30 times a second (`stat()`, `localtime()`,
  `decide()` with its regex colour parsing, the status JSON), not in the PWM writes.
- Implemented: `decide()` returns the effect parameters (`fx`), and `next_frame()` in
  `ledctl.uc` computes the frame of that decision for any time. `ax9000-ledd` runs
  the full tick only every 500 ms; the frames in between only call `next_frame()`
  and write `multi_intensity` when it changed. A preview ends on time because `fx`
  carries its `until_ms`. Events and the off flag were already polled every 500 ms;
  only the reaction to a `network.interface` event moves from the next frame to the
  next full tick.
- Measured on the device with the breathing effect: 33 ticks in 20 s (21 user + 12
  system), about 1.65 % of one core instead of 3.9 %.

## 5. CPU idle states

- `/sys/devices/system/cpu/cpu0/cpuidle/` has no states: idle CPUs only execute WFI.
  The upstream `ipq8074.dtsi` defines no `idle-states`.
- The stock device tree has one: `cpu-hotplug`, `compatible = "arm,idle-state"`,
  `arm,psci-suspend-param = <0x10000>`, entry/exit/min-residency 100/700/2000 us,
  `local-timer-stop`, but with `status = "disabled"`. Xiaomi never enabled it.
- The firmware reports PSCI v1.0. Whether TrustZone implements `CPU_SUSPEND` with that
  power-down parameter is unknown.
- Benefit if it works: lower idle power and temperature, so the fan curve runs slower
  or the fan stays off longer.
- Test on the second AP with an initramfs image first. Watch for hangs, lost timer
  interrupts (`local-timer-stop` needs a working broadcast timer) and Wi-Fi firmware
  crashes under load.

## 6. PMIC ADC sensors

The PMP8074 ADC (`iio:device0`, `200f000.spmi:pmic@0:adc@3100`) is probed but unused.
Values read on an idle router:

| Channel | Value | Notes |
|---|---|---|
| `pa_therm1` | -40 °C | not connected |
| `pa_therm2` | -40 °C | not connected |
| `pa_therm3` | ~25 °C | location unknown; low compared with the SoC sensors |
| `xo_therm` | ~46 °C | crystal oscillator thermistor |
| `pmic_die` | ~50 °C | PMIC die |
| `vph_pwr` | ~3.34 V | main supply rail |

`xo_therm`, `pmic_die` and `vph_pwr` could be shown on the Fan page or offered as
fan curve sensors. `pa_therm3` needs its location found before it is trusted.

## 7. NSS memory reservation

- `nss@40000000` reserves 16 MiB (`nomap`). Without the NSS stack (item 8) nothing
  loads code there.
- Dropping the reservation would raise `MemTotal` from ~885 MB to ~901 MB.
- To check: that the boot loader or TrustZone does not use that range (u-boot
  variables, SBL), and that `nss-dp`/EDMA does not depend on it.

## 8. NSS / PPE network offload

### What is unused

- Two NSS network processor cores (stock DT: `qcom,max-frequency` 1.689 GHz), the PPE
  (hardware switch, routing and NAT engine) and the NSS crypto engine
  (`qcom,nss-crypto`). The stock firmware used all of them (see below).
- In this build, `nss-dp` only uses EDMA to move packets to the CPU. Routing, NAT and
  even bridging between LAN ports run in software. All EDMA interrupts
  (`edma_txcmpl`, `edma_rxdesc`) land on CPU3.
- Ports: 4 x 1G (QCA8075, QSGMII) and a 2.5G WAN (QCA8081, `MAC_MODE_SGMII_PLUS`), so
  the WAN port already supports 2.5 Gbit/s without NSS.

### What the stock firmware did

Checked in the stock root file system (UBI volume 1, squashfs) of firmware 1.0.168:

- The full QSDK NSS stack ships and starts at boot: NSS firmware
  `qca-nss0-retail.bin` and `qca-nss1-retail.bin`, `qca-nss-drv` (`S70`), ECM
  (`S19qca-nss-ecm`, `acceleration_engine 'auto'`, which picks NSS when it is
  present), and Shortcut-FE as the fallback connection manager.
- NSS client modules are loaded from `/etc/modules.d`: bridge, VLAN and LAG managers,
  PPPoE, PPTP, L2TPv2, GRE, VXLAN, MAP-T, 6rd, IPsec, MACsec, `nss-qdisc` and NSS crypto
  (`cryptoapi` and `ocf`).
- The ECM init script turns on `dev.nss.general.redirect=1` when NSS is the engine:
  Wi-Fi packets are redirected into NSS, so routed Wi-Fi traffic is accelerated too.
- Full Wi-Fi data-path offload (`nss_wifi_olcfg`) is read by `/lib/wifi/qcawifi.sh`,
  but nothing in the image sets it (no `/lib/wifi/wifi_nss_olcfg`, no UCI default), so
  it was probably off. Not confirmed on a running stock router.
- SSDK is loaded as `qca-ssdk-nohnat`: the SSDK's own hardware NAT is not used;
  NAT acceleration goes through NSS and ECM instead.
- `nf_conntrack_max=96000`, NSS connection tables `ipv4_conn`/`ipv6_conn` 4096.

So hardware offload is a feature the stock firmware had and this build lacks. It is
not something Xiaomi left unimplemented.

### Expected gain on a 1 Gbit/s WAN

| Case | Without NSS | With NSS |
|---|---|---|
| Wired client to WAN, NAT, DHCP/static | likely near line rate with software flow offloading; one core heavily loaded | line rate, CPU nearly idle |
| PPPoE | flow offloading helps less; ceiling below 1 Gbit/s likely | line rate |
| Wi-Fi 6 client to WAN | heaviest CPU load (ath11k without offload) | Wi-Fi offload (`nss-wifi`), largest gain |
| SQM | `cake` on A53 cores unlikely to reach 1 Gbit/s | `cake` does not work with NSS; only `nss-qdisc` shapers |

These are expectations from typical ipq807x results, not measurements on this device.

### Where the pieces come from (state as of December 2026)

Everything needed is public; nothing has to be reverse engineered. The question is
which stack to use and what it costs to maintain.

- **Upstream dropped `nss-dp` and `qca-ssdk`.** openwrt/openwrt
  [#22381](https://github.com/openwrt/openwrt/pull/22381) ("qualcommax: networking
  rework", merged into `main` in July 2026) replaces them with the upstreamable
  `qca_edma` / `qca_ppe` ethernet and DSA drivers. OpenWrt 25.12, which this project
  pins, still uses `nss-dp` and SSDK.
- **PPE offload is in upstream `main`.** openwrt/openwrt
  [#24806](https://github.com/openwrt/openwrt/pull/24806) (merged in October 2026)
  offloads netfilter flowtable flows to the PPE without any NSS firmware: routed
  IPv4/IPv6, SNAT/DNAT, PPPoE and GRE through fw4 `flow_offloading_hw`, shaping through
  tc mqprio/tbf, and CAKE on offloaded flows through driver-created shaper devices
  (`sqm-scripts` `ppe_cake.qos`). Reported on an AX3600: routed TCP between VLANs on one
  port at 933-936 Mbit/s with 0 % softirq. It was not backported to 25.12.
- **NSS firmware.** `NSS.FW.12.5-210-HK.R` is the last firmware Qualcomm published for
  IPQ807x (QSDK 14.0 dropped Hawkeye), so there will be nothing newer. 11.4 is the last
  line with 802.11s mesh offload. The binaries are packaged by
  [qosmio/nss-packages](https://github.com/qosmio/nss-packages); driver sources come
  from CodeLinaro (`nss-drv`, ECM, `nss-clients`).
- **Wi-Fi offload for the QCN9074.** The PCIe radio can be driven by a second wifili
  instance in the NSS firmware: JuliusBairaktaris/openwrt-ppe-nss
  [#44](https://github.com/JuliusBairaktaris/openwrt-ppe-nss/pull/44) and
  [#66](https://github.com/JuliusBairaktaris/openwrt-ppe-nss/pull/66). The qosmio fork
  offloads it as well (`ath11k_nss`).
- Whether a kernel has NSS Wi-Fi support compiled in shows in
  `/sys/module/ath11k/parameters/nss_offload` (absent without it).

### Options

| | A. qosmio `25.12-nss` | B. `ppe-nss` (JuliusBairaktaris) | C. Next OpenWrt release |
|---|---|---|---|
| Base | OpenWrt 25.12, kernel 6.12 | OpenWrt `main`, kernel 6.18 | stock release cut from `main` |
| Wired NAT / PPPoE | NSS firmware + ECM (vendor stack) | PPE via the standard flowtable | PPE via the standard flowtable |
| SQM | `nss-qdisc` only, no `cake` | tc offload, CAKE via PPE shapers | same as B |
| Wi-Fi offload | `ath11k_nss`, QCN9074 included | `nss-wifi-drv` + ath11k patches, QCN9074 included | none in stock; B's Wi-Fi series on top |
| AX9000 | builds; fresh bug reports (below) | builds; untested (test board is an AX3600) | n/a |
| Cost here | move this project's patches onto the fork, rebase on every release | leave the release for a frequently rebased `main` snapshot | rebase the existing patches only |

- **A.** [qosmio/openwrt-ipq](https://github.com/qosmio/openwrt-ipq/tree/25.12-nss),
  branch `25.12-nss`, with the [nss-packages](https://github.com/qosmio/nss-packages)
  feed. The full QSDK-style stack, like the stock firmware: about a hundred patches
  across the kernel, ath11k and mac80211, plus ECM, `nss-drv`, `nss-clients`. Offloaded
  flows skip parts of nftables, and some VLAN and bridge setups behave differently.
- **B.** [JuliusBairaktaris/openwrt-ppe-nss](https://github.com/JuliusBairaktaris/openwrt-ppe-nss),
  branch `ppe-nss`: upstream `qca_edma`/`qca_ppe`, PPE offload from #24806, and NSS
  firmware only for the Wi-Fi data path (no ECM, no NSS qdiscs, no vendor host driver).
  Wi-Fi offload is on by default, off with `uci set nss-wifi.general.offload='0'`. The
  branch is rebased often (`git fetch && git reset --hard`, not `git pull`).
  The older approach from the same author (vendor `qca-nss-drv` and ECM on top of
  upstream EDMA through a `kmod-qca-ppe-nss` glue module,
  [nss-packages `edma-nss`](https://github.com/JuliusBairaktaris/nss-packages)) is
  archived. It listed a panic when the driver is reloaded, an OOM when a LAN port
  loses carrier under an accelerated flow, and no mixed mode: once the NSS firmware
  runs, every wired port must use its data plane or loses RX.
- **C.** Wired offload becomes a stock feature with the first OpenWrt release that
  contains #22381 and #24806. Only Wi-Fi offload would stay out of tree.

### AX9000-specific risks

- qosmio [#143](https://github.com/qosmio/openwrt-ipq/issues/143) (AX9000, `25.12-nss`,
  NSS firmware 12.5): a NULL dereference in `ath11k_peer_map_v2_event` on the QCN9074
  at first boot, and no RX on that radio after a DFS channel switch. The reporter used
  a generic QCN9074 BDF, not the one from this project
  ([../../bdf/README.md](../../bdf/README.md)).
- qosmio [#95](https://github.com/qosmio/openwrt-ipq/issues/95): with `nss_offload=1`,
  Apple clients never complete the WPA handshake. Workaround: `nss_offload=0`, which
  costs 30-40 % of peak Wi-Fi throughput.
- Any option that runs NSS firmware needs the full 16 MiB `nss@40000000` reservation;
  `patches/openwrt/0203-...` takes its top 1 MiB for ramoops (item 2), so that region
  has to move. Option C (PPE only) does not use the reservation.
- This project's device tree patches (PWM, fan, LEDs) would have to be carried onto
  another tree for A and B. Users on the
  [AX9000 forum thread](https://forum.openwrt.org/t/openwrt-support-for-xiaomi-ax9000/98908?page=98)
  report trouble getting NSS and fan control into one build.
- Prebuilt AX9000 images exist for comparison (not as a base):
  [Qualcommax_NSS_Builder](https://github.com/tamer-hassan/Qualcommax_NSS_Builder),
  [ax9000-immortalwrt-nss](https://github.com/HelloFy/ax9000-immortalwrt-nss) (full NSS
  on ImmortalWrt, needs a custom U-Boot layout).

### Recommended order

1. Enable software flow offloading (`firewall.@defaults[0].flow_offloading='1'`).
2. Spread the EDMA interrupts over several cores (`smp_affinity`) on top of
   `packet_steering`.
3. Measure wired and Wi-Fi throughput through NAT with `iperf3`, watching per-core
   softirq load.
4. Get wired PPE offload with the next OpenWrt release (option C) instead of porting a
   fork onto 25.12. It keeps nftables and `cake`.
5. If Wi-Fi throughput is still CPU-bound after that, carry the `nss-wifi-drv` series
   from option B (much smaller than the whole qosmio fork) and try it on the second AP
   first.

## Checked: no headroom

- CPU frequency: the OPP table tops out at 2.208 GHz, the same as stock.
- QCE crypto engine (`qcrypto`) is registered, but the ARMv8 Crypto Extensions have
  higher priority and are faster; the kernel already prefers them.
- Hardware RNG: `qcom_rng` reports "TRNG support not detected" and no hwrng is
  registered; `jitterentropy` and `urngd` provide entropy.
- USB 3.0 runs at 5 Gbit/s; QCN9074 PCIe link is Gen3 x1 (its maximum); the QCA9887
  (ath10k, phy0) link is Gen1 x1 (its maximum).
- I2C bus 0 has only the EMC2301 (`0x2f`); the other fan controllers in the stock DT
  are generic QSDK entries.
- The stock DT also contains a hardware LED blink controller (`qca,ledc`), disabled
  there; the X light already uses hardware PWM in this build.
