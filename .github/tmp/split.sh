. .github/tmp/lib.sh
files; export SPLIT=$D/invoices; fresh $WS $D/photo-1.jpg $D/photo-2.jpg; size 980 600; snap e01-split
$M click $((X+330)) $((Y+400)); snap e02-left-active; $M click $CX $CY; sleep 1; snap e03-open-left-active; $M click $CP; sleep 3; snap e04-copied; ls $WS $D/invoices
ok "left pane active: copies go left" '[ -f $WS/photo-1.jpg ] && [ ! -f $D/invoices/photo-1.jpg ]'
$M click $(cls 2); sleep 1; $M click $((X+W-250)) $((Y+300)); sleep 1; $M click $CX $CY; sleep 1; snap e05-open-right-active; $M click $MV; sleep 3; snap e06-moved; ls $WS $D/invoices
ok "right pane active: files move right" '[ -f $D/invoices/photo-1.jpg ] && [ ! -f $D/photo-1.jpg ]'
unset SPLIT; export PREVIEW=true; files; fresh $D $D/photo-1.jpg $D/photo-2.jpg $D/note-1.txt; size 980 600; $M click $(f 5); sleep 3; snap e07-preview
PX=$((X+W-20)); for d in 250 260 270 280 290 300 310 320; do :; done
