# still-linux

It's a phone, but it's still Linux. A Magisk module for aarch64 Android.

**Status:** early. SSH at boot, the `sl-ctl` command, and experimental direct screen access (`sl-drm`). `probe`, `take` and `steal` have run on a moto g stylus 2025 (Android 16); the tty is untested on hardware.

## Install

1. Build the zip (see [Build](#build)) and install it from the Magisk app.
2. Put your public key in `/data/adb/still-linux/ssh/authorized_keys`.
3. SSH starts during install: `ssh root@PHONE_IP`. The Action button works after one reboot.

## Action button

Volume DOWN moves to the next item, Volume UP selects. The menu times out after 30 seconds.

It can start or stop SSH, toggle start on boot, switch login mode, change the port, enable `sl-ctl`, probe the screen and take over the screen for 10 seconds.

## sl-ctl

Off by default; turn it on from the Action menu. The system command appears after a reboot. If Termux is installed it gets a copy too (allow Termux in Magisk when asked).

    sl-ctl ssh start|stop|status|boot|login|passwd|port [number]
    sl-ctl drm probe|take|steal|log [seconds]
    sl-ctl drm tty take|steal keys|ssh|both|buttons [seconds]

## SSH

- Static OpenSSH, with `sftp` and `scp`.
- Port 22 by default. The menu cycles 22, 2222 and 8022.
- ed25519 keys. RSA is not supported (built without OpenSSL).
- Key login by default. For password login, run `sl-ctl ssh passwd`, then `sl-ctl ssh login`. This opens **root password login on every network** the phone joins.
- Config and keys live in `/data/adb/still-linux/ssh/`.

## Screen (experimental)

**This can freeze or reboot the phone.** Save your work first. It never runs at boot.

`sl-drm` is the system shortcut for `sl-ctl drm`, and means `take` if given no argument. In Termux, use `sl-ctl drm`.

| Command | What it does |
|---|---|
| `probe` | Lists connectors and modes. Changes nothing. |
| `take [seconds]` | Stops Android's display stack, fills the screen teal, restarts Android's display. |
| `steal [seconds]` | Borrows the composer's display handle, freezes the composer, fills the screen, unfreezes it. |
| `tty take\|steal INPUT [seconds]` | A shell on the phone's screen. See [TTY](#tty). |
| `log` | Prints the latest log. |

For `take` and `steal`, duration is 1 to 60 seconds, default 10. If a run's script dies, a backup timer restores the display (`take`) or unfreezes the composer (`steal`).

### TTY

    sl-ctl drm tty take ssh 120    # type here, see it on the phone too

| Input | Typing comes from |
|---|---|
| `ssh` | The terminal running the command, which also mirrors the output. |
| `keys` | A keyboard attached to the phone (US layout). |
| `both` | Both of the above. |
| `buttons` | Power opens a menu of test commands; volume keys move. |

- The time limit is optional. Without one the tty runs until you type `exit`.
- **Holding both volume keys for 2 seconds always quits.**
- With `take`, quitting soft reboots the phone. Bluetooth keyboards are unlikely to work there, since Android's Bluetooth stops with it; use USB.
- With `steal`, Android is left frozen behind the tty and may soft reboot itself on long runs. The tty then quits.
- The screen is 50 columns by 53 rows. A larger SSH window will not match full-screen programs.

### Logs

Logs are written to `/data/adb/still-linux/drm-logs/` and copied to `/storage/emulated/0/sl-drm/`:

- `latest-log.txt`: the most recent run
- `YYYYMMDD-HHMMSS.log`: one per run

The copy happens after a run, or at the next boot if the phone rebooted. In that case the log also gets the boot reason and, where the kernel provides it, the end of the previous kernel log. Copy failures are noted in `drm-logs/publish-error.txt`.

## Build

Needs [tapepack](https://github.com/toxichemicals/tape-utils).

    tapepack                    # on this machine -> artifacts/still-linux.zip
    tapepack -d user@raye-host  # on a remote builder; the zip is sent back

The build fetches the newest signed OpenSSH release and cross-compiles it with zig and musl, no NDK.

## Uninstall

Remove the module in Magisk. Keys and settings stay in `/data/adb/still-linux/`, and logs stay in shared storage.

## License

GPL-3.0. See [LICENSE](LICENSE). The tty uses [libvterm](https://github.com/neovim/libvterm) (MIT) and the [Spleen](https://github.com/fcambus/spleen) font (BSD-2); their notices are included in the zip.
