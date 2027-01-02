. .github/tmp/lib.sh
files; fresh $WS $D/invoices $D/invoices/inner.txt $D/note-2.txt
$M drag $CX $CY $((X+450)) $((Y+350)) 1; sleep 3; st folder; snap b01-folder-and-child
ok "pile into folder moves folder with its content" '[ -f $WS/invoices/inner.txt ] && [ ! -f $WS/inner.txt ] && [ -f $WS/note-2.txt ] && [ ! -e $D/invoices ]'
ok "shelf follows all three" 'on $WS/invoices && on $WS/invoices/inner.txt && on $WS/note-2.txt'
files; fresh $D $D/photo-1.jpg
$M drag $(f 2) $CX $CY 1; sleep 2; st droponpile; snap b02-drop-on-pile
ok "drop on a pile adds" '[ $(count) = 2 ]'
$M drag $(f 2) $CX $CY 1; sleep 2; ok "same file twice is added once" '[ $(count) = 2 ]'
$M click $CX $CY; sleep 1; mv $D/photo-1.jpg $D/renamed.jpg; sleep 3; st renamed; snap b03-renamed
ok "rename followed" 'on $D/renamed.jpg'
cp Resources/Wallpapers/wallpaper-2.jpg $D/renamed.jpg; sleep 3; $M click $(cls 2); sleep 1; $M click $CX $CY; sleep 2; snap b04-new-content
osascript -e 'quit app "Perspace"'; sleep 3; pgrep -x Perspace; launch; $M click $CX $CY; sleep 1; snap b05-reopened; ok "kept after reopening" '[ $(count) = 2 ]'
hdiutil create -quiet -size 20m -fs HFS+ -volname Stick /tmp/stick.dmg; hdiutil attach -quiet /tmp/stick.dmg; cp $D/photo-3.jpg /Volumes/Stick/disk.jpg
pkill -x Perspace; sleep 1; fresh $WS /Volumes/Stick/disk.jpg $D/note-3.txt; $M click $CX $CY; sleep 1; snap b06-disk
hdiutil detach /Volumes/Stick; R1=$?; ok "disk can be ejected" '[ $R1 = 0 ]'; sleep 3; snap b07-ejected; st ejected
$M click $MV; sleep 3; st movedwithmissing; snap b08-moved-without-disk
ok "missing one stays, other moves" '[ -f $WS/note-3.txt ] && [ $(count) = 1 ] && on /Volumes/Stick/disk.jpg'
hdiutil attach -quiet /tmp/stick.dmg; sleep 4; snap b09-disk-back; $M click $CP; sleep 3; ok "disk back: usable again" '[ -f $WS/disk.jpg ]'
files; for i in $(seq -w 1 12); do echo $i > $D/many-$i.txt; done; fresh $WS $D/many-*.txt
$M click $CX $CY; sleep 1; snap b10-many; $M click $(row 3); for i in $(seq 11); do osascript -e 'tell application "System Events" to key code 125'; done; sleep 1; snap b11-many-last
$M click $MV; sleep 3; st manymoved; ok "move here: all 12" '[ $(ls $WS/many-* | wc -l) = 12 ] && [ $(count) = 0 ] && [ -z "$(ls $D | grep many)" ]'; snap b12-moved
files; mkdir $D/full; for i in $(seq 100); do echo $i > $D/full/$i.txt; done; fresh $D $D/full/*.txt; $M click $(f 2); key 1 "$ADD"; snap b13-full; ok "limit 100" '[ $(count) = 100 ]'
