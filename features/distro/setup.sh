# Runs once inside a new distro, to make its package manager work on Android.
set -e
# Android may only give sockets to group 3003
grep -q '^aid_inet:' /etc/group || echo 'aid_inet:x:3003:root' >> /etc/group
# apt downloads as _apt and keeps only its primary group
if grep -q '^_apt:' /etc/passwd; then
  sed -i 's/^\(_apt:[^:]*:[^:]*:\)[^:]*:/\13003:/' /etc/passwd
fi
if [ -f /etc/pacman.conf ]; then
  # Android kernels may lack what pacman's sandbox and space check need
  sed -i -e 's/^DownloadUser/#DownloadUser/' -e 's/^CheckSpace/#CheckSpace/' /etc/pacman.conf
  grep -q '^DisableSandbox$' /etc/pacman.conf || sed -i 's/^\[options\]$/[options]\nDisableSandbox/' /etc/pacman.conf
  echo "==> Setting up pacman keys (slow)"
  pacman-key --init
  pacman-key --populate
fi
