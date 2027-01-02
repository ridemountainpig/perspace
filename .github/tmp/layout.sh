. .github/tmp/lib.sh
files; for i in $(seq -w 1 40); do echo $i > $D/z-$i.txt; done
fresh $D $D/photo-1.jpg $D/photo-2.jpg $D/note-1.txt
$M click $(f 1); snap c01-list; osascript -e 'tell application "System Events" to key code 125 using {option down}'; sleep 1; snap c02-list-bottom
key 18 "$CMD"; sleep 1; snap c03-icons; $M click $((X+260)) $((Y+130)); for i in $(seq 30); do osascript -e 'tell application "System Events" to key code 125'; done; sleep 1; snap c04-icons-bottom
$M click $CX $CY; sleep 1; snap c05-icons-open; $M click $(cls 3); key 19 "$CMD"
size 600 340; snap c06-small; $M click $CX $CY; sleep 1; snap c07-small-open; $M click $(cls 3); size 860 600
key 49 "$LITTLE"; sleep 1; osascript -e 'tell application "System Events" to tell process "Perspace" to set size of window 1 to {480, 280}'; sleep 1; win; snap c08-little-small
$M click $CX $CY; sleep 1; snap c09-little-small-open; key 53; snap c10-little-esc; $M click $CX $CY; sleep 1; $M click $CP; sleep 3; snap c10b-little-copied; ok "small list: copy button" "[ -f ~/Downloads/photo-1.jpg ]"; key 53; key 53
files; fresh $D $D/note-1.txt $D/photo-1.jpg $D/photo-2.jpg $D/photo-3.jpg; $M move $CX $CY; sleep 1; snap d01-hover
$M click $CX $CY; sleep 0.1; screencapture -x /tmp/live/d02-growing.png; sleep 1; $M move $(row 1); sleep 1; snap d03-open; $M click $(hdr 4); sleep 1; $M move 500 300; sleep 1; snap d04-closed
$M click $CX $CY; $M click $CX $CY; sleep 2; ok "double-click copies nothing" '[ $(ls $D | grep -c photo-1) = 1 ]'; snap d05-double
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 3; snap d06-dark-open; $M click $(cls 4); sleep 1; snap d07-dark
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'; sleep 2
files; fresh $D $D/photo-1.jpg; snap d08-one; files; fresh $D $D/invoices $D/photo-2.jpg; snap d09-two; files; fresh $D $D/photo-1.jpg /Applications/Safari.app $D/invoices; snap d10-icons
files; cp $D/*.* ~/Downloads/; fresh $WS; key 49 "$LITTLE"; sleep 1; osascript -e 'tell application "System Events" to tell process "Perspace" to set size of window 1 to {680, 440}'; sleep 1; win; ( sleep 2.2; screencapture -x /tmp/live/c11-little-drop.png ) & $M drag $((X+80)) $((Y+99+28)) $CX $CY 1; sleep 2; st littledrop; ok "drop in little" '[ $(count) = 1 ]'
$M click $CX $CY; sleep 1; snap c12-little-open; key 53; key 53
for l in en ja zh-Hans; do files; L=$l; fresh $D $D/photo-1.jpg $D/photo-2.jpg $D/note-1.txt $D/invoices; $M click $CX $CY; sleep 1; snap c2-$l; done
