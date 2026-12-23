#!/bin/bash
set -euo pipefail

main() {
    cd "$(dirname "${BASH_SOURCE[0]}")"
    if [[ "$(uname -s)" != Darwin ]] || (( $(sw_vers -productVersion | cut -d. -f1) < 26 )); then
        printf '%s\n' '需要 macOS 26 或更高版本及可交互的图形桌面。' >&2
        exit 1
    fi
    local swiftc_path sdk
    if ! swiftc_path="$(xcrun --find swiftc 2>/dev/null)"; then
        printf '%s\n' '需要 Swift 6。请先运行 xcode-select --install 并完成安装。' >&2
        exit 1
    fi
    # A parent process may export an SDKROOT for a different Swift toolchain.
    sdk="$(xcode-select -p)/SDKs/MacOSX.sdk"
    if [[ ! -d "$sdk" ]]; then
        sdk="$(xcrun --sdk macosx --show-sdk-path)"
    fi
    local -a compiler=("$swiftc_path" -sdk "$sdk" -swift-version 6 -warnings-as-errors -parse-as-library)
    local -a sources=()
    local path
    for path in Sources/*.swift; do
        if [[ "$path" != Sources/SkydiveContext.swift ]]; then
            sources+=("$path")
        fi
    done
    mkdir -p ../build
    "${compiler[@]}" "${sources[@]}" Tests/*.swift -o ../build/tests
    ../build/tests
    "${compiler[@]}" -O Sources/*.swift -o ../build/skydivectx
    ../build/skydivectx --doctor
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
