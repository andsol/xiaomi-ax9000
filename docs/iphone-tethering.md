# iPhone USB tethering

The router can use an iPhone's mobile data as its Internet uplink: plug the phone into
the USB 3.0 port and the router gets an address from it like from any upstream router.
The image already contains what is needed:

| Package | Role |
|---------|------|
| `kmod-usb-net-ipheth` | Network driver for the iPhone's USB Ethernet interface |
| `usbmuxd` | Pairs with the phone (*Trust This Computer?*); without a pairing, iOS sends no data. Started by hotplug when an Apple device is plugged in. |
| `libimobiledevice-utils` | `idevicepair` and other tools, to pair by hand and to diagnose |

No extra LuCI package is needed: the interface is a plain DHCP client.

## Set up (once)

1. On the iPhone: *Settings → Personal Hotspot → Allow Others to Join* on. Plug it into
   the router's USB port, unlock it and answer **Trust**.
2. Check that the interface is there (SSH): `ip link` shows a new `eth0` (the AX9000 has
   no other `eth*` interface, so the phone gets `eth0`). `dmesg | grep ipheth` shows the
   driver binding.
3. In LuCI: *Network → Interfaces → Add new interface*: name `iphone`, protocol
   **DHCP client**, device **eth0**. On the *Firewall Settings* tab choose the **wan**
   zone. *Save & Apply*.

The same from the shell:

```sh
uci set network.iphone=interface
uci set network.iphone.proto='dhcp'
uci set network.iphone.device='eth0'
uci add_list firewall.@zone[1].network='iphone'   # @zone[1] is "wan" in the default config
uci commit; service network reload; service firewall reload
```

The phone hands out an address from `172.20.10.0/28`; your LAN must not use that range.

## iPhone as a backup uplink

If the router also has its normal WAN, give the phone a higher route metric so the wired
uplink is preferred while its link is up: *Advanced Settings → Use gateway metric* `10`
(`uci set network.iphone.metric='10'`). This only helps when the WAN link goes down. To
switch when the WAN is up but has no Internet, use `mwan3` (`luci-app-mwan3`, from the
official feeds).

## Troubleshooting

| Symptom | What to do |
|---------|------------|
| No `eth0` after plugging in | `lsusb` should list Apple. Unlock the phone and plug it in again; check `dmesg`. |
| `eth0` exists but gets no address | The phone is not paired: `idevicepair validate`; if it fails, unlock the phone and run `idevicepair pair`, then answer *Trust*. Check that *Allow Others to Join* is on. |
| Worked before, stopped after a firmware upgrade | The pairing is stored in `/etc/lockdown/`, which an upgrade does not keep. Answer *Trust* again (or `idevicepair pair`). |
