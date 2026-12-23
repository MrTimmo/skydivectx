#!/bin/bash
set -euo pipefail

same_skill() {
    local item
    for item in SKILL.md agents scripts; do
        diff -qr "$1/$item" "$2/$item" >/dev/null || return 1
    done
}

install_skill() {
    local -r source_dir="$1" destination="$2" mode="$3"
    local -r base="${CODEX_HOME:-$HOME/.codex}"
    local stage backup
    if [[ -L "$destination" ]]; then
        printf 'Skill 路径是符号链接，未覆盖 %s\n' "$destination" >&2
        exit 1
    fi
    if [[ "$source_dir" -ef "$destination" ]] || { [[ -d "$destination" ]] && same_skill "$source_dir" "$destination"; }; then
        bash "$destination/scripts/build.sh"
        return
    fi
    if [[ -e "$destination" && ( "$mode" != --upgrade || ! -f "$destination/SKILL.md" ) ]]; then
        printf '已有不同内容，未覆盖。请先核对 %s，确认升级时使用 --upgrade。\n' "$destination" >&2
        exit 1
    fi
    mkdir -p "$base/skills"
    stage="$(mktemp -d "$base/.skydivectx-build.XXXXXX")"
    cp -R "$source_dir/SKILL.md" "$source_dir/agents" "$source_dir/scripts" "$stage/"
    bash "$stage/scripts/build.sh"
    if [[ -e "$destination" ]]; then
        mkdir -p "$base/backups"
        backup="$(mktemp -d "$base/backups/skydivectx.XXXXXX")/skydivectx"
        mv "$destination" "$backup"
        printf '旧版备份 %s\n' "$backup"
    fi
    if ! mv "$stage" "$destination"; then
        if [[ -n "${backup:-}" ]]; then mv "$backup" "$destination"; fi
        exit 1
    fi
}

main() {
    if (( $# > 1 )) || [[ $# == 1 && "$1" != --upgrade ]]; then
        printf '用法  bash scripts/install.sh [--upgrade]\n' >&2
        exit 2
    fi
    local source_dir
    source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
    local -r destination="${CODEX_HOME:-$HOME/.codex}/skills/skydivectx"
    local -r command_path="$HOME/.local/bin/skydivectx"
    local -r binary="$destination/build/skydivectx"

    if [[ -L "$command_path" ]]; then
        local linked
        linked="$(readlink "$command_path")"
        if [[ "$linked" != "$binary" && "$linked" != "$source_dir/build/skydivectx" ]]; then
            printf '已有其他链接，未覆盖。请核对 %s\n' "$command_path" >&2
            exit 1
        fi
    elif [[ -e "$command_path" ]]; then
        printf '已有同名文件，未覆盖。请核对 %s\n' "$command_path" >&2
        exit 1
    fi
    install_skill "$source_dir" "$destination" "${1:-}"
    mkdir -p "$HOME/.local/bin"
    ln -sfn "$binary" "$command_path"
    printf 'Skill 已安装到 %s\n命令入口 %s\n' "$destination" "$command_path"
    if [[ "$(command -v skydivectx || true)" != "$command_path" ]]; then
        printf '%s\n' '要在当前终端直接使用 skydivectx，请运行 export PATH="$HOME/.local/bin:$PATH"'
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
