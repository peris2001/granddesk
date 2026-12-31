#!/bin/bash
# guest/build-image.sh
# Φτιάχνει την έτοιμη εικόνα Linux (Debian 13, XFCE, ελληνικά, εφαρμογές γραφείου).
# Τρέχει ως root σε Linux ίδιας αρχιτεκτονικής:  sudo guest/build-image.sh arm64 out/
set -euo pipefail
ARCH=${1:?arm64 ή amd64}; OUT=${2:?φάκελος}; HERE=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd); IMG=$OUT/granddesk-$ARCH.img
readonly R=/mnt/granddesk
BASE=https://cloud.debian.org/images/cloud/trixie/latest; F=debian-13-generic-$ARCH.raw
[ "$(dpkg --print-architecture)" = "$ARCH" ] || { echo "Χρειάζεται μηχάνημα $ARCH"; exit 1; }

cd "$OUT"
curl -fsSL --retry 4 -o "$F" "$BASE/$F"
curl -fsSL --retry 4 -o SHA512SUMS "$BASE/SHA512SUMS"
grep " $F\$" SHA512SUMS | sha512sum -c -
mv "$F" "$IMG"; truncate -s 12G "$IMG"

LOOP=$(losetup -fP --show "$IMG")
cleanup() { set +e; for m in dev/pts dev proc sys run boot/efi; do mountpoint -q "$R/$m" && umount -l "$R/$m"; done; mountpoint -q "$R" && umount "$R"; losetup -d "$LOOP" 2>/dev/null; set -e; }
trap cleanup EXIT
growpart "$LOOP" 1 || true
partprobe "$LOOP"; udevadm settle
e2fsck -fy "${LOOP}p1" || [ $? -le 2 ]
resize2fs "${LOOP}p1"
mkdir -p $R; mount "${LOOP}p1" $R; mount "${LOOP}p15" $R/boot/efi
for m in dev dev/pts proc sys; do mount --bind /$m $R/$m; done
mount -t tmpfs tmpfs $R/run
rm -f /mnt/granddesk/etc/resolv.conf; cp -L /etc/resolv.conf $R/etc/resolv.conf
printf '#!/bin/sh\nexit 101\n' > $R/usr/sbin/policy-rc.d; chmod +x $R/usr/sbin/policy-rc.d
in_() { chroot $R /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root DEBIAN_FRONTEND=noninteractive LC_ALL=C.UTF-8 "$@"; }

cp "$HERE/gd-input.c" $R/root/gd-input.c
in_ apt-get -q update
in_ apt-get -qy purge cloud-init openssh-server || true
in_ apt-get -qy full-upgrade
in_ apt-get -qy install --no-install-recommends \
  xserver-xorg-core xserver-xorg-input-libinput xinit x11-xserver-utils x11-utils xauth dbus-x11 \
  xfce4 xfce4-terminal xfce4-whiskermenu-plugin xfce4-xkb-plugin xfce4-screensaver xfce4-screenshooter xfce4-notifyd xfce4-pulseaudio-plugin \
  thunar-archive-plugin engrampa zip unzip 7zip mousepad galculator ristretto evince gvfs gvfs-backends xdg-user-dirs xdg-utils libglib2.0-bin \
  lightdm lightdm-gtk-greeter accountsservice mate-polkit \
  arc-theme papirus-icon-theme librsvg2-common fonts-noto-core fonts-noto-mono fonts-liberation fonts-crosextra-carlito fonts-crosextra-caladea fonts-dejavu \
  locales console-setup keyboard-configuration hunspell-el hunspell-en-us \
  chromium chromium-l10n chromium-sandbox firefox-esr firefox-esr-l10n-el thunderbird thunderbird-l10n-el \
  libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-gtk3 libreoffice-l10n-el \
  cups cups-client cups-filters cups-ipp-utils system-config-printer simple-scan sane-airscan \
  pipewire pipewire-pulse pipewire-alsa wireplumber pavucontrol \
  python3 socat ufw unattended-upgrades earlyoom systemd-zram-generator systemd-timesyncd systemd-resolved cloud-guest-utils \
  curl ca-certificates less nano gcc libc6-dev xdotool scrot
in_ gcc -O2 -Wall -o /usr/local/sbin/gd-input /root/gd-input.c
in_ apt-get -qy purge gcc libc6-dev; in_ apt-get -qy autoremove --purge
rm -f /mnt/granddesk/root/gd-input.c
cp -r "$HERE/files/." $R/
install -m 755 "$HERE/gd-agent.py" $R/usr/local/sbin/gd-agent
chown -R root:root $R/etc/granddesk $R/etc/xdg $R/etc/systemd $R/etc/lightdm $R/etc/X11 $R/etc/chromium.d $R/etc/sysctl.d $R/usr/local $R/usr/share/backgrounds $R/usr/lib/libreoffice/share/registry/granddesk.xcd
chmod 755 $R/usr/local/sbin/* $R/usr/local/bin/*

# Γλώσσα, ώρα, όνομα
sed -i 's/^# *\(el_GR.UTF-8\|en_US.UTF-8\)/\1/' $R/etc/locale.gen; in_ locale-gen
printf 'LANG=el_GR.UTF-8\nLANGUAGE=el:en\n' > $R/etc/default/locale
ln -sf /usr/share/zoneinfo/Europe/Athens $R/etc/localtime; echo Europe/Athens > $R/etc/timezone
printf 'XKBMODEL="pc105"\nXKBLAYOUT="us,gr"\nXKBVARIANT=","\nXKBOPTIONS="grp:alt_shift_toggle"\nBACKSPACE="guess"\n' > $R/etc/default/keyboard
echo granddesk > $R/etc/hostname; printf '127.0.0.1 localhost\n127.0.1.1 granddesk\n::1 localhost\n' > $R/etc/hosts

# Κοινοί φάκελοι του Mac
mkdir -p $R/srv/koinos $R/srv/prosopika
cat >> $R/etc/fstab <<'P'
koinos /srv/koinos virtiofs nofail,x-systemd.device-timeout=5 0 0
prosopika /srv/prosopika virtiofs nofail,x-systemd.device-timeout=5 0 0
P

# Ασφάλεια: τείχος προστασίας, αυτόματες ενημερώσεις, κλειδωμένος root
sed -i 's/^ENABLED=.*/ENABLED=yes/' $R/etc/ufw/ufw.conf
sed -i 's/^DEFAULT_INPUT_POLICY=.*/DEFAULT_INPUT_POLICY="DROP"/' $R/etc/default/ufw
printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\nAPT::Periodic::AutocleanInterval "7";\n' > $R/etc/apt/apt.conf.d/20auto-upgrades
in_ passwd -l root
echo 'EARLYOOM_ARGS="-r 0 -m 4 -s 15 --prefer ^(chromium|firefox-esr|Web.Content|Isolated.Web.Co)$ --avoid ^(Xorg|lightdm|xfce4-session|xfwm4|systemd|gd-agent|gd-input)$"' > $R/etc/default/earlyoom

# Δίκτυο: DHCP σε όποια κάρτα υπάρχει
rm -f /mnt/granddesk/etc/netplan/* /mnt/granddesk/etc/network/interfaces.d/*
mkdir -p $R/etc/systemd/network
printf '[Match]\nName=en* eth*\n\n[Network]\nDHCP=yes\n' > $R/etc/systemd/network/10-dhcp.network
mkdir -p $R/etc/systemd/resolved.conf.d
printf '[Resolve]\nLLMNR=no\nMulticastDNS=no\n' > $R/etc/systemd/resolved.conf.d/10-granddesk.conf
in_ systemctl enable systemd-networkd systemd-resolved systemd-timesyncd
in_ systemctl mask systemd-networkd-wait-online.service
in_ systemctl enable gd-input gd-agent gd-grow gd-print.socket lightdm cups earlyoom ufw
in_ systemctl set-default graphical.target

# Το Virtualization του macOS δεν παίρνει πίσω τη μνήμη που ελευθερώνει το Linux όσο αυτό τρέχει.
# Γι' αυτό το gd-agent μηδενίζει ό,τι επιστρέφεται, και το macOS το συμπιέζει σχεδόν στο τίποτα.
# Χωρίς init_on_alloc το μπαλόνι δεν αγγίζει μνήμη που δεν χρησιμοποιήθηκε ποτέ.
# Εκκίνηση χωρίς αναμονή, με κονσόλα στο αρχείο καταγραφής του Mac
sed -i 's/^GRUB_TIMEOUT=.*/GRUB_TIMEOUT=0/; s/^GRUB_CMDLINE_LINUX=.*/GRUB_CMDLINE_LINUX="init_on_alloc=0 console=tty0 console=hvc0 loglevel=4 vt.global_cursor_default=0"/' $R/etc/default/grub
rm -f /mnt/granddesk/etc/default/grub.d/*cloud*
in_ update-grub
printf 'virtio_gpu\nvirtiofs\nuinput\nvmw_vsock_virtio_transport\nvirtio_balloon\n' > $R/etc/modules-load.d/granddesk.conf
in_ update-initramfs -u

in_ apt-get clean
chroot $R dpkg-query -W -f '${Package} ${Version}\n' > "$OUT/packages-$ARCH.txt"
rm -f /mnt/granddesk/var/lib/apt/lists/*Packages* /mnt/granddesk/usr/sbin/policy-rc.d /mnt/granddesk/var/log/*.log /mnt/granddesk/etc/resolv.conf
ln -s /run/systemd/resolve/stub-resolv.conf $R/etc/resolv.conf
: > $R/etc/machine-id; rm -f /mnt/granddesk/var/lib/dbus/machine-id /mnt/granddesk/etc/ssh/ssh_host_*
fstrim -v $R || true
df -h $R | tail -1
cleanup; trap - EXIT
echo "Έτοιμη: $IMG ($(du -h "$IMG" | cut -f1))"
