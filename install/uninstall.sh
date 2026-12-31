#!/bin/bash
# install/uninstall.sh
# Αφαιρεί το GrandDesk. Ο κοινός φάκελος και τα έγγραφα των θέσεων (φάκελος GrandDesk του χρήστη) μένουν.
set -uo pipefail
ID=gr.grandsystems.granddesk; APP=/Applications/GrandDesk.app
read -r -p "Να αφαιρεθεί το GrandDesk και οι δύο θέσεις Linux; Τα έγγραφα μένουν. Γράψτε ΝΑΙ: " a; [ "$a" = "ΝΑΙ" ] || exit 1
sudo -v
"$APP/Contents/MacOS/GrandDesk" quit >/dev/null 2>&1; for _ in $(seq 90); do pgrep -xu "$(id -u)" GrandDesk >/dev/null || break; sleep 1; done
launchctl bootout "gui/$(id -u)/$ID" 2>/dev/null; sudo launchctl bootout "system/$ID.input" 2>/dev/null
sudo rm -f /Library/LaunchDaemons/$ID.input.plist /usr/local/bin/granddesk
rm -f "$HOME/Library/LaunchAgents/$ID.plist"
sudo rm -rf /Applications/GrandDesk.app "/Library/Application Support/GrandDesk"
[ -n "$HOME" ] && rm -rf "${HOME:?}/Library/Application Support/GrandDesk"
tccutil reset ListenEvent $ID >/dev/null 2>&1
echo "Έγινε. Τα έγγραφα βρίσκονται στον φάκελο GrandDesk του χρήστη σας."
