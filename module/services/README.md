# BoxD userland services

Put one `<name>.serv` file per service in this directory. The same format is
read from `/data/adb/still-linux/services/` and `/sdcard/SL/services/` on the
phone. Later directories override earlier files with the same name, so SD
definitions take precedence over internal and module definitions.

```ini
enabled=y
autorestart=y
shell=/system/bin/sh
exec=/path/to/daemon --foreground
```

Services start when the SL TTY opens and stop when its shell exits. Keep
services in the foreground so BoxD can track and restart them.
