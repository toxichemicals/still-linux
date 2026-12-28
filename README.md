# still-linux

It's a phone, but it's still Linux. A Magisk module, starting with SSH at boot.

**Status:** SSH (static OpenSSH for aarch64, port 22, ed25519 keys, optional password login. Controls on the Magisk Action button). Untested on real hardware.

The build fetches the newest signed OpenSSH release and cross-compiles it with zig and musl, no NDK. RSA keys are not supported (built without OpenSSL).

## Build

Needs [tapepack](https://github.com/toxichemicals/tape-utils).

    tapepack                    # on this machine -> artifacts/still-linux.zip
    tapepack -d user@raye-host  # on a remote builder; the zip is sent back

Install the zip from the Magisk app.
