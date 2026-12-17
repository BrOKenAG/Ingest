#!/bin/bash
# Optional argument: a locally built Ingest-<version>.dmg for the mount and update checks.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" CFFIXED_USER_HOME="$work"
core=(Sources/{Models,AppSettings,LinkParser,ProcessUtil,EngineManager,DouyinPageParser,DouyinWebResolver,DouKService,XHSPageParser,XHSService,DownloadCoordinator}.swift)
compile() {
    local check=$1
    shift
    swiftc -module-cache-path "$work/modules" "$@" "Tests/$check.swift" -o "$work/$check"
}
compile LinkParserCheck Sources/{Models,LinkParser}.swift
"$work/LinkParserCheck"
compile CookieCheck Sources/{Models,AppSettings}.swift
"$work/CookieCheck"
compile RateLimitCheck Sources/{Models,ProcessUtil,EngineManager}.swift
"$work/RateLimitCheck"
compile XHSParserCheck "${core[@]}"
"$work/XHSParserCheck"
compile VideoDownloadCheck "${core[@]}"
"$work/VideoDownloadCheck"
compile AppUpdateCheck "${core[@]}" Sources/AppUpdate.swift
"$work/AppUpdateCheck" "$@"
