#!/bin/bash
# Pass the directory of isolated, already installed HDGet engines.
set -euo pipefail
engines="${1:?请指定测试引擎目录}"
work=$(mktemp -d)
export CFFIXED_USER_HOME="$work"
mkdir "$work/output" "$work/web"
ln -s "$engines" "$work/Engines"
swiftc -module-cache-path "$work/modules" Sources/{Models,AppSettings,LinkParser,ProcessUtil,Diagnostics,EngineManager,DouyinPageParser,DouyinWebResolver,DouKService,XHSPageParser,XHSService,DriveShare,DownloadCoordinator}.swift Tests/DownloadCheck.swift -o "$work/check"
ffmpeg -v error -f lavfi -i testsrc2=size=1280x720:rate=24 -f lavfi -i sine \
  -t 4 -map 0:v -map 0:v -map 1:a -c:v libx264 -pix_fmt yuv420p -filter:v:0 scale=320:180 \
  -b:v:0 200k -b:v:1 2M -c:a aac -f dash -seg_duration 8 "$work/web/check.mpd"
python3 - "$work" <<'PY' &
import os, sys
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
root = sys.argv[1]
os.chdir(root + '/web')
server = ThreadingHTTPServer(('127.0.0.1', 0), SimpleHTTPRequestHandler)
with open(root + '/port', 'w') as port:
    print(server.server_port, file=port)
server.serve_forever()
PY
server=$!
trap 'kill "$server" 2>/dev/null || true' EXIT
while [ ! -s "$work/port" ]; do kill -0 "$server"; sleep .1; done
file=$("$work/check" "$work" "http://127.0.0.1:$(cat "$work/port")/check.mpd" -downloadDirectory "$work/output")
for id in 1 2; do
  cat "$work/web/init-stream$id.m4s" "$work/web/chunk-stream$id"-*.m4s > "$work/$id.mp4"
done
hash_stream() {
  "$engines/ffmpeg/bin/ffmpeg" -v error -i "$1" -map "0:$2:0" -c copy -f streamhash -
}
test "$(hash_stream "$work/1.mp4" v)" = "$(hash_stream "$file" v)"
test "$(hash_stream "$work/2.mp4" a)" = "$(hash_stream "$file" a)"
echo "取消、重试、最高分辨率与音视频流哈希校验通过。测试目录 $work"
