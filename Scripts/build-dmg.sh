#!/bin/bash
# 仅打包已构建的 Release，不签名或上传。输出目录可用临时目录做验收。
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

fail() { echo "$*" >&2; exit 1; }
[[ $# == 2 && -n $1 && -n $2 ]] || fail "用法：$0 <Ingest.app 路径> <输出目录>"
project="$(dirname "$0")/../HDGet.xcodeproj/project.pbxproj"
app=$(cd "$1" && pwd -P)

# 两套配置共用版本号，若不一致则停止打包。
project_value() {
    awk -v key="$1" '$1 == key { sub(/;$/, "", $3); print $3 }' "$project" | sort -u
}
version=$(project_value MARKETING_VERSION)
build=$(project_value CURRENT_PROJECT_VERSION)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && $build =~ ^[0-9]+$ ]] || fail "请检查工程版本与 Build"
check_app() {
    local info="$1/Contents/Info.plist"
    [[ -x "$1/Contents/MacOS/Ingest" &&
       $(plutil -extract CFBundleExecutable raw "$info") == Ingest &&
       $(plutil -extract CFBundleIdentifier raw "$info") == dev.rickyo.HDGet &&
       $(plutil -extract CFBundleShortVersionString raw "$info") == "$version" &&
       $(plutil -extract CFBundleVersion raw "$info") == "$build" ]] ||
        fail "$1 不符合 Ingest $version ($build) 的打包要求"
}
check_app "$app"

mkdir -p "$2"
out=$(cd "$2" && pwd -P)
[[ "$out/" != "$app/"* ]] || fail "输出目录不能位于应用内"
image="Ingest-$version.dmg"
for name in "$image" SHA256SUMS.txt; do
    [[ ! -e "$out/$name" && ! -L "$out/$name" ]] || fail "文件已存在：$out/$name"
done

work=$(mktemp -d "$out/.ingest-dmg.XXXXXXXX")
volume="$work/volume"
mounted=false
cleanup() {
    if $mounted; then
        hdiutil detach "$volume" || fail "卸载失败，保留临时目录 $work"
    fi
    rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

mkdir "$work/content" "$volume"
ditto "$app" "$work/content/Ingest.app"
ln -s /Applications "$work/content/Applications"
hdiutil create -fs HFS+ -format UDZO -volname Ingest -srcfolder "$work/content" "$work/$image"
hdiutil verify "$work/$image" >/dev/null
hdiutil attach -readonly -nobrowse -mountpoint "$volume" "$work/$image" >/dev/null
mounted=true
check_app "$volume/Ingest.app"
[[ $(readlink "$volume/Applications") == /Applications ]] || fail "Applications 快捷方式异常"
cmp "$app/Contents/MacOS/Ingest" "$volume/Ingest.app/Contents/MacOS/Ingest"
hdiutil detach "$volume"
mounted=false

(cd "$work" && shasum -a 256 "$image" > SHA256SUMS.txt)
# 同卷硬链接确保即使并发打包也不会覆盖已有产物。
link "$work/$image" "$out/$image"
if ! link "$work/SHA256SUMS.txt" "$out/SHA256SUMS.txt"; then
    if [[ "$work/$image" -ef "$out/$image" ]]; then unlink "$out/$image"; fi
    fail "写入校验文件失败"
fi
echo "已打包 Ingest $version ($build) 至 $out"
cat "$out/SHA256SUMS.txt"
