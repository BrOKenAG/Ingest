#!/bin/bash
# Optional argument: a locally built Ingest-<version>.dmg for the mount and update checks.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export HOME="$work" CFFIXED_USER_HOME="$work"
core=(Sources/{Models,AppSettings,LinkParser,ProcessUtil,Diagnostics,EngineManager,DouyinPageParser,DouyinWebResolver,DouKService,XHSPageParser,XHSService,DriveShare,DownloadCoordinator}.swift)
compile() {
    local check=$1
    shift
    swiftc -module-cache-path "$work/modules" "$@" "Tests/$check.swift" -o "$work/$check"
}
compile DiagnosticsCheck Sources/{Models,Diagnostics}.swift
"$work/DiagnosticsCheck"
compile LinkParserCheck Sources/{Models,LinkParser}.swift
"$work/LinkParserCheck"
compile CookieCheck Sources/{Models,AppSettings}.swift
"$work/CookieCheck"
compile RateLimitCheck Sources/{Models,ProcessUtil,Diagnostics,EngineManager}.swift
"$work/RateLimitCheck"
compile DriveShareCheck Sources/{Models,LinkParser,ProcessUtil,Diagnostics,EngineManager,DriveShare}.swift
"$work/DriveShareCheck"
compile XHSParserCheck "${core[@]}"
"$work/XHSParserCheck"
compile VideoDownloadCheck "${core[@]}"
"$work/VideoDownloadCheck"
compile AppUpdateCheck "${core[@]}" Sources/AppUpdate.swift
"$work/AppUpdateCheck" "$@"
