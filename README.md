# luci-app-online-upgrade (hardened)

A LuCI app that upgrades an OpenWrt / ImmortalWrt router to the newest
firmware published in a GitHub repository's Releases.

This is a hardened rewrite of
[gooyjq/luci-app-online-upgrade](https://github.com/gooyjq/luci-app-online-upgrade)
for firmware built by [legon752/OpenWRT-CI](https://github.com/legon752/OpenWRT-CI).

## How it works

1. Reads the router's board name (for example `jdcloud,re-cs-02`) and looks
   for that router's **sysupgrade** image (`-jdcloud_re-cs-02-squashfs-sysupgrade-…bin`)
   in the newest releases. Exactly one file must match.
2. Compares the build date in the file name with the running firmware's build date.
3. On upgrade: downloads the image to RAM, checks the size and the **SHA-256
   digest that GitHub publishes for the file**, runs `sysupgrade -T`, then flashes
   with `sysupgrade` (settings kept unless "Keep settings" is off).

Page: **System → Online Upgrade**. Command line: `online-upgrade.sh check | start [force] | status | log`.

## What changed from the original

| Original | This version |
| --- | --- |
| `/www/cgi-bin/online-upgrade-restore` unpacked any uploaded archive over `/` as root, **without login** | Removed |
| After every upgrade, downloaded and installed the author's latest package with `--allow-untrusted` | Removed |
| No integrity check of the firmware; downloads went through a third-party mirror by default | SHA-256 from the GitHub API is required; no proxy by default, and the API is never proxied |
| No image check before flashing | `sysupgrade -T` must pass |
| Default source: the author's x86 firmware with a fixed tag | Your repo; picks this router's file automatically from the newest releases |
| ACL let the page run `/bin/sh` with any command | The page can run only `online-upgrade.sh check/status/log/start` |
| Two of three views were never installed; mixed Lua/JS code | One JS view, standard `luci.mk` package, zh_Hans translation |
| Could flash an older or identical build | Refused unless "Force reinstall" is used |

## Settings (`/etc/config/online-upgrade`)

| Option | Default | Meaning |
| --- | --- | --- |
| `repo` | `legon752/OpenWRT-CI` | GitHub `owner/name` |
| `tag` | empty | Empty: newest release containing a file for this router |
| `firmware_pattern` | empty | Empty: this router's sysupgrade image (extended regex) |
| `proxy` | empty | Optional `https://…/` prefix for the firmware download only |
| `keep_config` | `1` | `0` flashes with `sysupgrade -n` (reset to defaults) |

## License

GPL-2.0-only, same as the original.
