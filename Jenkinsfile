// Jenkins Multibranch Pipeline for vibeblox-game
// Jenkins: https://jenkins.waritdev.com
// GitHub Webhook: https://jenkins.waritdev.com/github-webhook/

pipeline {
    agent any

    options {
        buildDiscarder(logRotator(numToKeepStr: '30'))
        disableConcurrentBuilds(abortPrevious: true)
        timeout(time: 10, unit: 'MINUTES')
        timestamps()
    }

    environment {
        CI_BIN = "${WORKSPACE}@tmp/vibeblox-ci-bin"
        PATH = "${WORKSPACE}@tmp/vibeblox-ci-bin:${env.PATH}"
    }

    stages {
        stage('Install Tools') {
            steps {
                sh '''#!/usr/bin/env bash
set -euo pipefail

echo "Branch: ${BRANCH_NAME:-unknown} | PR: ${CHANGE_ID:-none} | Target: ${CHANGE_TARGET:-none}"

ver() {
    sed -nE "s/^[[:space:]]*$1[[:space:]]*=.*@([^\\"[:space:]]+)\\".*/\\1/p" rokit.toml | tr -d '\\r' | head -n1
}

ROJO=$(ver rojo)
SELENE=$(ver selene)
STYLUA=$(ver stylua)

if [ -z "$ROJO" ] || [ -z "$SELENE" ] || [ -z "$STYLUA" ]; then
    echo "Failed to parse tool versions from rokit.toml" >&2
    exit 1
fi

OS=$(uname -s)
ARCH=$(uname -m)

case "$OS:$ARCH" in
    Linux:x86_64)
        ROJO_ASSET="rojo-${ROJO}-linux-x86_64.zip"
        SELENE_ASSET="selene-${SELENE}-linux.zip"
        STYLUA_ASSET="stylua-linux-x86_64.zip"
        ;;
    Linux:aarch64|Linux:arm64)
        ROJO_ASSET="rojo-${ROJO}-linux-aarch64.zip"
        SELENE_ASSET="selene-${SELENE}-linux.zip"
        STYLUA_ASSET="stylua-linux-aarch64.zip"
        ;;
    Darwin:x86_64)
        ROJO_ASSET="rojo-${ROJO}-macos-x86_64.zip"
        SELENE_ASSET="selene-${SELENE}-macos.zip"
        STYLUA_ASSET="stylua-macos-x86_64.zip"
        ;;
    Darwin:arm64|Darwin:aarch64)
        ROJO_ASSET="rojo-${ROJO}-macos-aarch64.zip"
        SELENE_ASSET="selene-${SELENE}-macos.zip"
        STYLUA_ASSET="stylua-macos-aarch64.zip"
        ;;
    *)
        echo "Unsupported platform: ${OS} ${ARCH}" >&2
        exit 1
        ;;
esac

CACHE_ROOT="${HOME:-/tmp}/.cache/vibeblox-ci"
if ! mkdir -p "$CACHE_ROOT" 2>/dev/null || [ ! -w "$CACHE_ROOT" ]; then
    CACHE_ROOT="/tmp/vibeblox-ci-cache-$(id -u)"
    mkdir -p "$CACHE_ROOT"
fi

mkdir -p "$CI_BIN"

extract_zip() {
    local zip_file="$1"
    local dest_dir="$2"
    if command -v unzip >/dev/null 2>&1; then
        unzip -o -q "$zip_file" -d "$dest_dir"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -m zipfile -e "$zip_file" "$dest_dir"
    else
        echo "Neither unzip nor python3 is available to extract ${zip_file}" >&2
        exit 1
    fi
}

install_tool() {
    local name="$1"
    local version="$2"
    local url="$3"
    local tool_cache="${CACHE_ROOT}/${name}/${version}"
    local cached_bin="${tool_cache}/${name}"

    if [ ! -x "$cached_bin" ]; then
        echo "Downloading ${name} ${version} from ${url}"
        local tmp_dir
        tmp_dir=$(mktemp -d "${CACHE_ROOT}/tmp.${name}.XXXXXX")
        curl -fsSL -o "${tmp_dir}/archive.zip" "$url"
        extract_zip "${tmp_dir}/archive.zip" "${tmp_dir}/out"
        local found_bin
        found_bin=$(find "${tmp_dir}/out" -type f -name "$name" | head -n1)
        if [ -z "$found_bin" ]; then
            rm -rf "$tmp_dir"
            echo "Could not find ${name} binary inside ${url}" >&2
            exit 1
        fi
        chmod +x "$found_bin"
        mkdir -p "$tool_cache"
        mv -f "$found_bin" "$cached_bin"
        rm -rf "$tmp_dir"
    else
        echo "Using cached ${name} ${version}"
    fi

    cp -f "$cached_bin" "${CI_BIN}/${name}"
    chmod +x "${CI_BIN}/${name}"
}

install_tool "rojo" "$ROJO" "https://github.com/rojo-rbx/rojo/releases/download/v${ROJO}/${ROJO_ASSET}"
install_tool "selene" "$SELENE" "https://github.com/Kampfkarren/selene/releases/download/${SELENE}/${SELENE_ASSET}"
install_tool "stylua" "$STYLUA" "https://github.com/JohnnyMorganz/StyLua/releases/download/v${STYLUA}/${STYLUA_ASSET}"

rojo --version
selene --version
stylua --version
'''
            }
        }

        stage('Format Check (StyLua)') {
            steps {
                sh 'stylua --check src'
            }
        }

        stage('Lint (Selene)') {
            steps {
                sh 'selene src'
            }
        }

        stage('Build (Rojo)') {
            steps {
                sh '''
                    rojo build -o build.rbxlx
                    test -s build.rbxlx
                '''
            }
        }
    }

    post {
        always {
            sh 'rm -rf "${CI_BIN}" build.rbxlx'
        }
    }
}
