#!/bin/bash
# TEMPORARY (see dialog-probe.yml)
sw_vers
mkdir -p /tmp/shots "/tmp/target 設計"
T="/private/tmp/target 設計"
export SF_STATE_DIR=/tmp/state
mkdir -p /tmp/state; echo '{"schemaVersion":1,"favoriteFolders":["/private/tmp/target 設計","/Users/runner/Downloads"]}' > /tmp/state/state.json
mkdir -p /tmp/www; echo '<title>probepage</title><body>hello<input type=file autofocus id=f>' > /tmp/www/probepage.html
t() { perl -e 'alarm shift; exec @ARGV' "$@"; }
shot() { t 10 screencapture -x /tmp/s.png; sips -Z 900 -s format jpeg -s formatOptions 35 /tmp/s.png --out /tmp/s.jpg >/dev/null; echo "SHOT $1 $(base64 -i /tmp/s.jpg | tr -d "\n")"; }
keys() { t 15 osascript -e "tell application \"System Events\" to $1" 2>&1; }
round() { # name, app, saves?
  echo "=== $1"
  sleep 2
  echo "front: $(t 15 osascript -e 'tell application "System Events" to name of first process whose frontmost is true' 2>&1)"
  rm -f "$T"/*; [[ $3 == open ]] && echo x > "$T/marker.txt"
  SF_DIALOGTEST=1 SF_DIALOGTEST_HOLD=4 .build/debug/Perspace > "/tmp/$1.log" 2>&1 &
  local p=$!
  for i in $(seq 40); do grep -q 'PASSED\|FAILED' "/tmp/$1.log" && break; sleep 1; done
  shot "$1"
  wait $p; cat "/tmp/$1.log"
  if [[ $3 == save ]]; then
    keys 'key code 36'; sleep 3
    echo "saved into target:"; ls "$T"
    [[ -n "$(ls "$T")" ]] && echo "RESULT $1 OK" || echo "RESULT $1 NOT SAVED THERE"
  fi
  pkill -9 -x "$2"; pkill -9 -f "$2.app" ; sleep 1
}
xattr -dr com.apple.quarantine '/Applications/Google Chrome.app' '/Applications/Visual Studio Code.app'
defaults write com.apple.TextEdit NSShowAppCentricOpenPanelInsteadOfUntitledFile -bool false
t 25 open -a TextEdit; sleep 5; keys 'keystroke "n" using command down'; sleep 1; keys 'keystroke "hello"'
keys 'keystroke "s" using command down'; round textedit-save TextEdit save
t 25 open -a TextEdit; sleep 4; keys 'keystroke "o" using command down'; round textedit-open TextEdit open
t 25 open -a Safari /tmp/www/probepage.html; sleep 20; keys 'keystroke "s" using command down'; sleep 3; round safari-save Safari save
t 25 open -a Safari /tmp/www/probepage.html; sleep 12; keys 'key code 49'; round safari-upload Safari open
t 25 open -a "Google Chrome" --args --no-first-run --no-default-browser-check --password-store=basic --use-mock-keychain file:///tmp/www/probepage.html
sleep 10; keys 'keystroke "s" using command down'; round chrome-save "Google Chrome" save
t 25 open -a "Google Chrome" --args --no-first-run --no-default-browser-check --use-mock-keychain file:///tmp/www/probepage.html
sleep 8; keys 'key code 49'; round chrome-upload "Google Chrome" open
echo hi > /tmp/www/code.txt
t 25 open -a "Visual Studio Code" --args --disable-workspace-trust --skip-welcome --skip-release-notes /tmp/www/code.txt
sleep 15; keys 'keystroke "s" using {command down, shift down}'; round vscode-saveas "Visual Studio Code" save
exit 0
