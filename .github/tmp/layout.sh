. .github/tmp/lib.sh
files; for i in $(seq -w 1 40); do echo $i > $D/z-$i.txt; done
fresh $D $D/photo-1.jpg $D/photo-2.jpg $D/note-1.txt
$M click $(f 1); snap c01-list; osascript -e 'tell application "System Events" to key code 125 using {option down}'; sleep 1; snap c02-list-bottom
key 18 "$CMD"; sleep 1; snap c03-icons; $M click $((X+260)) $((Y+130)); for i in $(seq 30); do osascript -e 'tell application "System Events" to key code 125'; done; sleep 1; snap c04-icons-bottom
$M click $CX $CY; sleep 1; snap c05-icons-open; $M click $CX $CY; key 19 "$CMD"
size 600 340; snap c06-small; $M click $CX $CY; sleep 1; snap c07-small-open; $M click $CX $CY; size 860 600
key 49 "$LITTLE"; sleep 1; osascript -e 'tell application "System Events" to tell process "Perspace" to set size of window 1 to {480, 280}'; sleep 1; win; snap c08-little-small
$M click $CX $CY; sleep 1; snap c09-little-small-open; key 53; snap c10-little-esc; $M click $CX $CY; sleep 1; $M click $((CX-46-8-78)) $((CY+42-26)); sleep 3; snap c10b-little-copied; ok "side list: copy button" "[ -f ~/Downloads/photo-1.jpg ]"; key 53; key 53
files; cp $D/*.* ~/Downloads/; fresh $WS; key 49 "$LITTLE"; sleep 1; osascript -e 'tell application "System Events" to tell process "Perspace" to set size of window 1 to {680, 440}'; sleep 1; win; ( sleep 2.2; screencapture -x /tmp/live/c11-little-drop.png ) & $M drag $((X+80)) $((Y+99+28)) $CX $CY 1; sleep 2; st littledrop; ok "drop in little" '[ $(count) = 1 ]'
$M click $CX $CY; sleep 1; snap c12-little-open; key 53; key 53
for l in en ja zh-Hans; do files; L=$l; fresh $D $D/photo-1.jpg $D/photo-2.jpg $D/note-1.txt $D/invoices; $M click $CX $CY; sleep 1; snap c2-$l; done
