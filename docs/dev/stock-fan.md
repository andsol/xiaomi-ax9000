# Fan control in the stock Xiaomi firmware

How the stock firmware of the Xiaomi AX9000 (MiWiFi RA70, version 1.0.168,
kernel 4.4.60) controls the fan. This was worked out from the firmware image
alone: the root file system was unpacked and the controlling program was
disassembled. It was never observed on a running stock router.

## Summary

- The kernel does not control the fan. The stock device tree has no cooling
  maps for it. The device tree describes several fan controllers on I2C bus 1
  (`emc2301@2E`, `emc2305@2F`, `emc2302@2C`, `emc2303@2D`, `lm63@4C`), but
  the kernel has no EMC230x driver built in.
- A user-space program, `/usr/sbin/mitempcontrol`, runs from cron every
  3 minutes. It reads six temperatures and moves the fan speed by at most one
  step per run.
- The fan is stopped at boot. It starts only when a radio exceeds 104 °C or a
  CPU sensor exceeds 96–97 °C. It then speeds up by 5 % every 3 minutes, and
  slows down by one step only when all six sensors are below their lower
  thresholds.

## Pieces

| File | Role |
|---|---|
| `/etc/init.d/boot_check` | At boot: `fancycle 0` (fan stopped), then `i2cset -f -y 1 0x2f 0x38 0x18` and `i2cset -f -y 1 0x2f 0x2b 0x01` |
| `/etc/crontabs/root` | `*/3 * * * * /usr/sbin/mitempcontrol >/tmp/mitempcontrol.log 2>&1` |
| `/usr/sbin/mitempcontrol` | The regulator (a small aarch64 binary that runs shell commands through `popen`) |
| `/usr/sbin/fancycle` | Shell script: `fancycle N` (N = 0..20) writes `255 * N / 20` to `pwm1` |
| `/tmp/mitempcontrol.conf` | State between runs: per sensor, the last temperature and the up and down flags |
| `/etc/config/misc`, section `fantmp` | `fantmp_en 0`; no reader of this option was found |
| `/etc/init.d/thermal`, `/usr/sbin/thermald` | Qualcomm `thermald`; its configurations exist only for IPQ806x, nothing for IPQ807x or the fan |

`fancycle` and `mitempcontrol` use the hwmon files of the controller at I2C
address `0x2f`:
`/sys/devices/platform/soc/78ba000.i2c/i2c-1/1-002f/{pwm1,pwm1_enable,fan1_input}`.
If that directory is missing, they fall back to an LM63 at `0x4c`. The program
prints "Use ECM2301 fan driver!" (sic).

The two `i2cset` writes go to EMC2301 registers `0x38` (fan maximum step, set to
`0x18`) and `0x2B` (PWM output configuration, set to `0x01`, push-pull).

## Sensors and thresholds

| Name in the program | Read with | Raise above | Lower below |
|---|---|---|---|
| `wifi0` | `thermaltool -i wifi0 -get` | 104 °C | 100 °C |
| `wifi1` | `thermaltool -i wifi1 -get` | 104 °C | 100 °C |
| `wifi2` | `thermaltool -i wifi2 -get` | 104 °C | 100 °C |
| `cpu1` | `cat /sys/devices/virtual/thermal/thermal_zone4/temp` | 96 °C | 92 °C |
| `cpu2` | `cat .../thermal_zone5/temp` | 97 °C | 93 °C |
| `cpu3` | `cat .../thermal_zone6/temp` | 97 °C | 93 °C |

- `wifi0`–`wifi2` are the three radios; the Wi-Fi driver reports them.
- The stock kernel reports `thermal_zone*/temp` in whole °C, not millidegrees.
- The stock device tree lists its TSENS zones starting with sensor 4.
  Thermal zones 4, 5 and 6 are therefore probably TSENS sensors 8, 9 and 10,
  which upstream Linux calls `wcss-phya1`, `cpu0` and `cpu1`. The names
  `cpu1`–`cpu3` are Xiaomi's. The exact mapping can only be checked on a
  router that runs the stock firmware.

The thresholds are a table in the program's `.data` section: two 32-bit
integers (high, low) at the start of each 36-byte per-sensor record.

## Algorithm

Speed is a level from 0 to 20. Each level is 5 %: `pwm1 = 255 * level / 20`,
and level 20 is about 2500 rpm (`MAXRPM` in `fancycle`). The current level is
read back from the controller at every run.

For every sensor, each run computes:

- **trend:** +1 if the temperature is higher than at the last run, 0 if it is
  the same, −1 if it is lower;
- **zone:** +1 above the high threshold, −1 below the low threshold, 0 in
  between;
- **the up and down flags** saved by the last run.

From these it chooses a verdict. The "limit" compares the measured rpm
(`fan1_input`, or `level * 125` when the reading is 960 rpm or less) with a
stored value, most likely the 2500 rpm maximum.



| Zone | Condition | Verdict |
|---|---|---|
| above high | the last run raised the speed and the temperature is now falling | hold |
| above high | otherwise, and the measured speed is not above a limit | **raise** |
| above high | otherwise, measured speed above the limit | hold, clear flags |
| between | — | hold, clear flags |
| below low | the last run lowered the speed and the temperature is now rising | hold |
| below low | otherwise, and the level is above 0 | **lower** |
| below low | otherwise, level already 0 | hold, clear flags |

The verdicts are ordered from weakest to strongest: lower, hold, hold and
clear flags, raise. The program applies the strongest verdict of the six
sensors:

- **raise:** level + 1, up to 20. From level 0 the fan goes straight to
  level 2 (10 %). Every sensor's up flag is set.
- **lower:** level − 1, down to 0. Every sensor's down flag is set.
- **hold, clear flags:** both flags of every sensor are cleared.
- **hold:** nothing changes.

So one hot sensor is enough to raise the speed, but the speed goes down only
when all six sensors are below their low thresholds. The flags and the trend
add damping: right after a step, the next step in the same direction waits
until the temperature moves the "wrong" way.

## Other things the program does

- **Factory mode.** If `/proc/xiaoqiang/ft_mode` reports factory mode, it
  prints "工厂模式，风扇不开启!" ("factory mode, the fan is not started") and
  does nothing.
- **Radio over-temperature protection.** This sets the Wi-Fi throttling
  thresholds and has nothing to do with the fan:
  - `thermaltool -i wifi0 -set -lo1 105`
  - `thermaltool -i wifi1 -set -lo1 105`
  - `thermaltool -i wifi2 -set -hi0 108 -lo1 105 -hi1 113 -lo2 110 -hi2 118 -lo3 115 -hi3 123`
- **Logging.** It writes `/tmp/temp_limit.conf` and prints a table of each
  sensor's state, the decision and the "highest speed so far" to
  `/tmp/mitempcontrol.log`.

## Comparison with this project

| | Stock | This project |
|---|---|---|
| Regulator | `mitempcontrol` from cron, every 3 min | `ax9000-fand`, every `interval` seconds (default 5) |
| Sensors | 3 radios + 3 TSENS zones | All TSENS zones (CPU, NSS, WCSS PHY) and `ath11k_hwmon`, configurable |
| Control | ±1 step of 5 % per run | A 4-point curve (or a fixed speed) with hysteresis, day and night profiles |
| Fan starts at | radio > 104 °C or CPU > 96 °C | the first curve point |
| Kernel failsafe | none | device tree trips: 60 % above 75 °C, 100 % above 85 °C |

## Reproducing

1. Strip the 692-byte `HDR1` header from the firmware image; the UBI image
   follows.
2. Extract the volumes with `ubireader_extract_images` (Python package
   `ubi_reader`).
3. Unpack `ubi_rootfs` with `unsquashfs`. Do this on a Linux file system, for
   example inside a container: unpacked onto a Windows volume, whole
   directories such as `usr/sbin` silently go missing.
4. The kernel volume is a FIT image. `dumpimage -T flat_dt -p 0` extracts the
   gzip-compressed kernel. The device tree of the AX9000 is the one with
   `compatible = "qcom,ipq807x-hk14"`.
5. Disassemble `usr/sbin/mitempcontrol` with `aarch64-linux-gnu-objdump -d`.
   It is small (about 14 KiB) and uses only libc. The strings in its
   `.rodata` (Chinese log messages) name the decisions.
