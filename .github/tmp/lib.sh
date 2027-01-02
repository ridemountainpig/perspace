set +e
DT=~/Desktop; A=build/Perspace.app/Contents/MacOS/Perspace; N=0
ADD='using {command down, shift down}'; CMD='using {command down}'; LITTLE='using {control down, shift down}'
mkdir -p /tmp/live /tmp/state
swiftc -O .github/tmp/mouse.swift -o /tmp/mouse
M=/tmp/mouse
n=0; while read p; do sips -s format jpeg -Z 1600 "$p" --out /tmp/pic-$((n+1)).jpg >/dev/null 2>&1 && n=$((n+1)); [ $n = 4 ] && break; done < <(find "/System/Library/Desktop Pictures" -maxdepth 1 \( -name '*.heic' -o -name '*.jpg' \))
echo "pics $n"; for i in 1 2 3 4; do [ -f /tmp/pic-$i.jpg ] || cp Resources/Wallpapers/wallpaper-$i.jpg /tmp/pic-$i.jpg; done
key() { osascript -e "tell application \"System Events\" to key code $1 ${2:-}"; sleep 1.2; }
snap() { screencapture -x /tmp/live/$1.png; }
st() { sleep 1; python3 -c "import json;print('   $1 shelf:',[i['path'].replace('/Users/runner/','~/') for i in json.load(open('/tmp/state/state.json')).get('shelf',[])])"; }
ok() { if eval "$2"; then echo "PASS $1"; else echo "FAIL $1   [$2]"; fi; }
on() { python3 -c "import json,sys;sys.exit(sys.argv[1] not in [i['path'] for i in json.load(open('/tmp/state/state.json')).get('shelf',[])])" "$1"; }
count() { python3 -c "import json;print(len(json.load(open('/tmp/state/state.json')).get('shelf',[])))"; }
geo() { CX=$((X+W-68)); CY=$((Y+H-63)); R=$((X+W-24)); B=$((Y+H-74)); MV="$((R-223)) $((B+25))"; CP="$((R-77)) $((B+25))"; }
row() { echo "$((R-150)) $((B-20-40*$1))"; }   # from the bottom
xrow() { echo "$((R-24)) $((B-20-40*$1))"; }
clr() { echo "$((R-62)) $((B-40*$1-28))"; }
cls() { echo "$((R-28)) $((B-40*$1-28))"; }
hdr() { echo "$((R-240)) $((B-40*$1-28))"; }
f() { echo "$((X+260)) $((Y+99+28*$1))"; }
win() { read X Y W H < <($M win); echo "   win $X $Y $W $H"; geo; }
size() { osascript -e "tell application \"System Events\" to tell process \"Perspace\"
  set position of window 1 to {20, 40}
  set size of window 1 to {$1, $2}
end tell"; sleep 1; win; }
# A new set of folders each time
files() {
  pkill -x Perspace; sleep 1; N=$((N+1)); D=~/set$N/Downloads; WS=~/set$N/website
  mkdir -p $WS/docs $D/invoices; echo inner > $D/invoices/inner.txt; echo hi > $WS/README.md
  for n in 1 2 3 4; do for i in $(seq 40); do echo "$n.$i  Meeting notes: ship the shelf, check the corner, and follow up with the team"; done > $D/note-$n.txt; cp /tmp/pic-$n.jpg $D/photo-$n.jpg; done; }
# fresh <active folder> <shelf paths…>
fresh() {
  python3 - "$@" <<'PY'
import json,os,sys,uuid
h=os.path.expanduser('~'); u=lambda:str(uuid.uuid4()).upper()
t=lambda p:dict(id=u(),rootPath=p,currentPath=p,backStack=[],forwardStack=[],selection=[],lastUsed='2027-01-01T10:00:00Z')
a=dict(id=u(),name='Development',symbol='terminal.fill',tabs=[t(sys.argv[1])]); a['activeTabID']=a['tabs'][0]['id']
if os.environ.get('SPLIT'): a['tabs'].append(t(os.environ['SPLIT'])); a['splitTabID']=a['tabs'][1]['id']
json.dump(dict(schemaVersion=1,workspaces=[a],favoriteFolders=[h],onboardingVersion=99,askOnUnboundDesktop=False,shelf=[dict(path=p) for p in sys.argv[2:]]),open('/tmp/state/state.json','w'))
PY
  launch; }
launch() {
  SF_STATE_DIR=/tmp/state $A -AppleLanguages "(${L:-zh-Hant})" -showPreviewPanel "<${PREVIEW:-false}/>" >> /tmp/live/log.txt 2>&1 &
  sleep 5; key 49 "using {control down, option down}"; key 18; sleep 1; size 860 600; }
