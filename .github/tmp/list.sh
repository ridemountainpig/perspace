. .github/tmp/lib.sh
files; fresh $WS $D/note-1.txt $D/photo-1.jpg $D/photo-2.jpg
$M click $CX $CY; sleep 1; snap a01-open
$M click $CP; sleep 3; snap a02-copied; st copied
ok "copy: files arrive" '[ -f $WS/note-1.txt ] && [ -f $WS/photo-1.jpg ] && [ -f $WS/photo-2.jpg ]'
ok "copy: originals stay" '[ -f $D/note-1.txt ] && [ -f $D/photo-2.jpg ]'
ok "copy: shelf unchanged" '[ $(count) = 3 ] && on $D/note-1.txt'
$M click $(row 2); sleep 1; key 51 "$CMD"; sleep 1; snap a03-cmd-delete
ok "cmd-delete with a shelf row selected trashes nothing" '[ -f $WS/note-1.txt ] && [ -f $WS/photo-1.jpg ] && [ -f $D/note-1.txt ]'
$M click $CP; sleep 3; snap a04-copy-conflict; key 53; sleep 1; snap a05-conflict-esc; st conflict
ok "conflict cancelled: no duplicates" '[ $(ls $WS | wc -l) = 5 ]'
$M drag $(row 0) 950 200 1; sleep 3; snap a06-one-dragged; st one
ok "drag one row to the desktop" '[ -f $DT/photo-2.jpg ] && [ ! -f $DT/photo-1.jpg ]'
ok "dragged row follows" 'on $DT/photo-2.jpg && [ $(count) = 3 ]'
$M move $(row 0); sleep 1; $M click $(xrow 0); sleep 1; snap a07-x; st x
ok "x removes one, file stays" '[ $(count) = 2 ] && [ -f $DT/photo-2.jpg ]'
$M rclick $(row 0); sleep 1; snap a08-row-menu; key 53
$M rclick $(hdr 2); sleep 1; snap a09-pile-menu; key 53
$M click $(row 0); sleep 1; key 51; sleep 1; st delete; snap a10-delete-key
ok "delete key takes it off, file stays" '[ $(count) = 1 ] && [ -f $D/photo-1.jpg ]'
$M click $(clr 1); sleep 2; st cleared; snap a11-cleared
ok "clear empties, file stays" '[ $(count) = 0 ] && [ -f $D/note-1.txt ]'
key 125; key 1 "$ADD"; st keyboard; ok "keyboard back with the files after clear" '[ $(count) = 1 ]'; snap a12-after-clear
