# still-linux

It's a phone, but it's still Linux. A Magisk module, starting with SSH at boot.

**Status:** skeleton. The OpenSSH binaries are not bundled yet.

## Build

Needs [tapepack](https://github.com/toxichemicals/tape-utils).

    tapepack                    # on this machine -> artifacts/still-linux.zip
    tapepack -d user@raye-host  # on a remote builder; the zip is sent back

Install the zip from the Magisk app.
