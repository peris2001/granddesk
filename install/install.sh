#!/bin/bash
# install/install.sh
# Εγκατάσταση ή ενημέρωση του GrandDesk στο Mac.
#   Από το ίντερνετ:   curl -fsSL https://github.com/peris2001/granddesk/releases/latest/download/install.sh -o /tmp/gd.sh && bash /tmp/gd.sh
#   Από στικάκι USB:   bash install.sh --from /Volumes/ΣΤΙΚΑΚΙ/granddesk
set -euo pipefail
REL=${GRANDDESK_RELEASE:-https://github.com/peris2001/granddesk/releases/latest/download}
SRC=""; [ "${1:-}" = "--from" ] && SRC=$(cd "${2:?φάκελος}" && pwd)
APP=/Applications/GrandDesk.app; LIB="/Library/Application Support/GrandDesk"; ID=gr.grandsystems.granddesk
D=/Library/LaunchDaemons/$ID.input.plist; A="$HOME/Library/LaunchAgents/$ID.plist"
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
die() { printf '\n\033[31mΣταμάτησα: %s\033[0m\n' "$*" >&2; exit 1; }

[ "$(id -u)" != 0 ] || die "Τρέξτε το χωρίς sudo. Θα ζητήσει μόνο του τον κωδικό."
[ "$(uname -s)" = Darwin ] || die "Θέλει Mac."
V=$(sw_vers -productVersion); [ "${V%%.*}" -ge 14 ] || die "Θέλει macOS 14 ή νεότερο, εδώ είναι $V. Κάντε πρώτα ενημέρωση."
[ "$(uname -m)" = arm64 ] && ARCH=arm64 || ARCH=amd64
FREE=$(df -g / | awk 'NR==2{print $4}'); [ "$FREE" -ge 40 ] || [ -f "$LIB/linux.img" ] || die "Χρειάζονται 40 GB ελεύθερα, υπάρχουν $FREE."
say "GrandDesk σε macOS $V, $ARCH, $(($(sysctl -n hw.memsize) >> 30)) GB μνήμη, $FREE GB ελεύθερα"
echo "Ο κωδικός του Mac ζητείται μία φορά:"; sudo -v
while true; do sudo -n true 2>/dev/null; sleep 50; kill -0 $$ 2>/dev/null || exit; done & KEEP=$!; disown $KEEP
T=$(mktemp -d /tmp/granddesk.XXXXXX); trap 'kill $KEEP 2>/dev/null; rm -rf "${T:?}"' EXIT
get() { if [ -n "$SRC" ]; then cp "$SRC/$1" "$T/$1"; else curl -fL --retry 5 -C - --progress-bar -o "$T/$1" "$REL/$1"; fi || die "Δεν βρέθηκε το $1"; }

say "1/5  Λήψη εφαρμογής"
get SHA256SUMS; get GrandDesk.zip
(cd "$T" && grep ' GrandDesk.zip$' SHA256SUMS | shasum -a 256 -c -) || die "Το αρχείο της εφαρμογής δεν είναι σωστό."

WANT=$(grep " granddesk-$ARCH.tar.xz" "$T/SHA256SUMS" | awk '{print $1}' | tr '\n' ' ')
if [ -f "$LIB/linux.img" ] && [ "$(cat "$LIB/linux.version" 2>/dev/null)" = "$WANT" ]; then say "2/5  Το Linux υπάρχει ήδη"
else
  say "2/5  Λήψη του Linux (περίπου 1,5 GB)"
  P=$(grep " granddesk-$ARCH.tar.xz" "$T/SHA256SUMS" | awk '{print $2}'); [ -n "$P" ] || die "Δεν υπάρχει εικόνα Linux για $ARCH."
  for f in $P; do get "$f"; (cd "$T" && grep " $f\$" SHA256SUMS | shasum -a 256 -c -) || die "Η λήψη του $f χάλασε. Τρέξτε το ξανά."; done
  echo "Αποσυμπίεση, 1 με 3 λεπτά…"
  sudo mkdir -p "$LIB"; mkdir "$T/x"
  (cd "$T" && cat $P) | tar -xSJf - -C "$T/x"
  sudo mv -f "$T/x/granddesk-$ARCH.img" "$LIB/linux.img"; echo "$WANT" | sudo tee "$LIB/linux.version" >/dev/null
  sudo tmutil addexclusion -p "$LIB" 2>/dev/null || true
fi

say "3/5  Τοποθέτηση"
if pgrep -xq GrandDesk; then
  echo "Κλείνουν οι ανοιχτές θέσεις…"; "$APP/Contents/MacOS/GrandDesk" quit >/dev/null 2>&1 || true
  for _ in $(seq 90); do pgrep -xu "$(id -u)" GrandDesk >/dev/null || break; sleep 1; done
fi
launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null || true; sudo launchctl bootout "system/$ID.input" 2>/dev/null || true
ditto -x -k "$T/GrandDesk.zip" "$T/app"; codesign --verify --strict "$T/app/GrandDesk.app" || die "Η υπογραφή της εφαρμογής δεν ισχύει."
if [ -d "$APP" ]; then sudo mv "$APP" "$T/old.app"; fi
sudo ditto "$T/app/GrandDesk.app" "$APP"
sudo xattr -cr "$APP"; sudo chown -R root:wheel "$APP" "$LIB"; sudo chmod -R go-w "$APP" "$LIB"; sudo chmod 644 "$LIB/linux.img"
sudo rm -rf "$T/old.app"
sudo mkdir -p /usr/local/bin; sudo ln -sf "$APP/Contents/MacOS/GrandDesk" /usr/local/bin/granddesk

say "4/5  Αυτόματη εκκίνηση"
plist() { printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>%s</dict></plist>\n' "$1"; }
mkdir -p "$HOME/Library/Logs" "$HOME/Library/LaunchAgents"
plist "<key>Label</key><string>$ID.input</string><key>ProgramArguments</key><array><string>$APP/Contents/MacOS/GrandDesk</string><string>daemon</string><string>$(id -u)</string></array><key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>3</integer><key>ProcessType</key><string>Interactive</string><key>AssociatedBundleIdentifiers</key><string>$ID</string><key>StandardErrorPath</key><string>/Library/Logs/granddesk-input.log</string>" | sudo tee "$D" >/dev/null
plist "<key>Label</key><string>$ID</string><key>ProgramArguments</key><array><string>$APP/Contents/MacOS/GrandDesk</string></array><key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict><key>ThrottleInterval</key><integer>3</integer><key>ProcessType</key><string>Interactive</string><key>LimitLoadToSessionType</key><string>Aqua</string><key>AssociatedBundleIdentifiers</key><string>$ID</string><key>StandardErrorPath</key><string>$HOME/Library/Logs/GrandDesk.log</string>" > "$A"
sudo chown root:wheel "$D"; sudo chmod 644 "$D"; chmod 644 "$A"; plutil -lint "$D" "$A" >/dev/null || die "Λάθος στα αρχεία εκκίνησης."
sudo pmset -a sleep 0 autorestart 1 >/dev/null 2>&1 || sudo pmset -a sleep 0 >/dev/null 2>&1 || true
sudo launchctl bootstrap system "$D"
launchctl bootstrap "gui/$(id -u)" "$A"

say "5/5  Έτοιμο"
cat <<X
Το εικονίδιο του GrandDesk είναι πάνω δεξιά, στη γραμμή μενού.
1. Στο παράθυρο που ανοίγει, δώστε άδεια «Παρακολούθηση εισόδου» στο GrandDesk.
2. Ορίστε όνομα και κωδικό για τη θέση 2 και τη θέση 3.
3. Στα «Πληκτρολόγια και ποντίκια» πατήστε ένα πλήκτρο σε κάθε θέση.
X
