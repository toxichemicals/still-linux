# still-linux

It's a phone, but it's still Linux. A Magisk module for aarch64 Android.

**Status:** early. SSH at boot, the `sl-ctl` command, Linux distros in chroots (untested on hardware), and experimental direct screen access (`sl-drm`). `probe`, `take` and `steal` have run on a moto g stylus 2025 (Android 16); the tty is untested on hardware.

## Install

1. Build the zip (see [Build](#build)) and install it from the Magisk app.
2. Put your public key in `/data/adb/still-linux/ssh/authorized_keys`.
3. SSH starts during install: `ssh root@PHONE_IP`. The Action button works after one reboot.

## Action button

Volume DOWN moves to the next item, Volume UP selects. The menu times out after 30 seconds.

It can start or stop SSH, toggle start on boot, switch login mode, change the port, enable `sl-ctl`, probe the screen, capture a screenshot, copy Bash and SL debug logs, and take over the screen for 10 seconds.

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

## Distros

Real Debian, Arch and Alpine userlands, as root, on Android's kernel.

    sl-ctl distro install debian     # or arch, alpine
    sl-ctl distro use debian         # default for sl-sh
    sl-sh                            # enter the default
    sl-sh arch                       # enter another
    sl-ctl distro run debian apt update
    sl-ctl distro list|stop NAME|remove NAME

`sl-sh` comes with `sl-ctl`; without it, use `sl-ctl distro enter`. Over SSH, `ssh -t root@PHONE_IP sl-sh` goes straight in.

- BoxD prints its startup status, then opens Bash from `/data/adb/still-linux/root/bin/bash` when present, with Android's shell as a fallback. Run `sl-sh` to enter a distro. `sl-ctl distro-tty-auto-enter on` starts the default distro directly instead (off by default); if it cannot start, the TTY falls back to Android's shell. In the TTY, press Power to open its menu; it includes screenshot capture and copying available Bash/SL logs into `/sdcard/Download/sl-logs/`.
- Pinch two fingers on the screen to change TTY font size. Spreading increases the font; pinching in decreases it. The terminal dimensions update with the font, and the size stays between 0.75x and 3x. The onscreen keyboard keeps its own fixed size.
- A status strip at the top shows Wi-Fi link, default route, reachability of `9.9.9.9`, SL-Net guardian state, and whether `/sdcard/Download` is writable. It distinguishes mounted-but-locked storage from a lost mount. Reachability is checked asynchronously about every ten seconds.
- Each running distro has its own mount namespace, shared by all its shells. `stop` kills everything in it.
- The TTY starts BoxD in userland mode before opening its shell. BoxD loads `*.serv` definitions from the module's `services/` directory, `/data/adb/still-linux/services/`, and `/sdcard/SL/services/` in that order; later definitions override earlier ones with the same name. Enabled services start before the shell, autorestarting services are relaunched, and services stop when the shell exits. BoxD does not run as PID 1 or mount filesystems.
- Shared storage is at `/sdcard`. Deleting files there deletes your real files.
- Processes and network are shared with Android. There is no systemd.
- Alpine is bundled, with its signature checked at build time. Debian (trixie) and Arch come from images.linuxcontainers.org over HTTPS with a checksum, not a signature.
- DNS is taken from Android when a distro starts. To override it, put addresses in `/data/adb/still-linux/dns`.
- Distros live in `/data/adb/still-linux/distros/` and survive uninstall.

## Screen (experimental)

**This can freeze or reboot the phone.** Save your work first. It never runs at boot.

`sl-drm` is the system shortcut for `sl-ctl drm`, and means `take` if given no argument. In Termux, use `sl-ctl drm`.

| Command | What it does |
|---|---|
| `probe` | Lists connectors and modes. Changes nothing. |
| `take [seconds]` | Stops Android's display stack, fills the screen teal, restarts Android's display. |
| `steal [seconds]` | Borrows the composer's display handle, freezes the composer, fills the screen, unfreezes it. |
| `tty take\|steal INPUT [seconds]` | A shell on the phone's screen. See [TTY](#tty). |
| `test touch [seconds] [steal\|take]` | Green screen, blue with one finger, red with more. Power exits. 30 seconds by default, 60 at most; uses `steal` unless told otherwise. |
| `log` | Prints the latest log. |

For `take` and `steal`, duration is 1 to 60 seconds, default 10. If a run's script dies, a backup timer restores the display (`take`) or unfreezes the composer (`steal`).

### TTY

    sl-ctl drm tty take ssh 120    # type here, see it on the phone too

| Input | Typing comes from |
|---|---|
| `ssh` | The terminal running the command, which also mirrors the output. |
| `keys` | A keyboard attached to the phone (US layout). |
| `both` | Both of the above. |
| `buttons` | Nothing but the [button menu](#button-menu). |

#### Button menu

In every input mode, press Power for the menu. Volume keys move and Power selects. It has a few shell commands, **Enable onscreen keyboard**, **Bail out of TTY**, **Reboot** and **Power off**; the last three ask for a second press. If a compositor has the screen, it is paused while the menu is up, and the shell commands are replaced by **Kill compositor**.

The onscreen keyboard types into the tty by touch in any input mode. It has Esc, Tab, Ctrl, Alt, arrows and a symbols page. Shift applies to one letter; tap it twice to lock it. The terminal shrinks while it is showing.

- The time limit is optional. Without one the tty runs until you type `exit`.
- **Holding both volume keys for 2 seconds always quits.**
- The TTY temporarily disables Android's screen timeout and restores the prior setting when it exits. If Android reboots during a session, the Magisk service restores it after boot.
- With `take`, quitting soft reboots the phone. Bluetooth keyboards are unlikely to work there, since Android's Bluetooth stops with it; use USB.
- With `steal`, Android is left frozen behind the tty and may soft reboot itself on long runs. The tty then quits.
- The screen is 50 columns by 57 rows. A larger SSH window will not match full-screen programs.

### Wayland compositors

In a `tty take`, sl-drm speaks the `seatd` protocol, so a compositor that uses `libseat` can ask for the screen. The tty lets go, and takes the screen back when the compositor exits or crashes. Holding both volume keys for 2 seconds kills the compositor; hold them again to quit the tty. `tty steal` never lends the screen.

The Power menu pauses a compositor the way a VT switch would.

Untested on hardware. To try Weston in Debian, start `sl-ctl drm tty take keys 300`, then:

    sl-sh debian
    apt install weston udev
    export SYSTEMD_IGNORE_CHROOT=1    # otherwise udev does nothing in a chroot
    /usr/lib/systemd/systemd-udevd --daemon && udevadm trigger --action=add && udevadm settle
    mkdir -p -m 700 /run/user/0
    XDG_RUNTIME_DIR=/run/user/0 weston --backend=drm --renderer=pixman

Install the packages before starting the tty, since the network may drop with Android stopped.

### Wi-Fi (SL-Net)

Run `sl-ctl net setup` or `sl-ctl net on` to enable the Android Wi-Fi guardian. It does not store Wi-Fi credentials or replace Android's network stack. When the TTY opens, BoxD starts SL-Net, which leaves Android's supplicant and routing in control and asks Android to re-enable Wi-Fi if the `wlan0` route disappears. Run `sl-ctl net status` for guardian state, Android service state, routes, and the service log. The phone's IP address may change.

### Logs

SL utility output is logged under `/sdcard/Download/sl-logs/`:

- `latest-log.txt`: the most recent command or screen takeover
- `YYYYMMDD-HHMMSS-log.txt`: timestamped command and takeover logs

Screen takeover logs are kept under `/data/adb/still-linux/drm-logs/` as a backup and copied to shared storage after a run, or at the next boot if the phone rebooted. In that case the log also gets the boot reason and, where the kernel provides it, the end of the previous kernel log. Copy failures are noted in `drm-logs/publish-error.txt`.

## Build

Needs [tapepack](https://github.com/toxichemicals/tape-utils).

    tapepack                    # on this machine -> artifacts/still-linux.zip
    tapepack -d user@raye-host  # on a remote builder; the zip is sent back

The build fetches the newest signed OpenSSH release and cross-compiles it with zig and musl, no NDK.

## Uninstall

Remove the module in Magisk. Keys and settings stay in `/data/adb/still-linux/`, and logs stay in shared storage.

## License

GPL-3.0. See [LICENSE](LICENSE). The tty uses [libvterm](https://github.com/neovim/libvterm) (MIT) and FreeBSD's Gallant font (BSD); their notices are included in the zip.
