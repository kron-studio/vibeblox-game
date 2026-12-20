#!/usr/bin/env bash
set -euo pipefail

# Fetch open GitHub PRs, summarize reviewer load, and optionally post to Discord.
# Uses only bash, curl, and jq (no Python required on the Jenkins agent).

REPO="${GITHUB_REPO:-kron-studio/vibeblox-game}"
TEAM_MEMBERS="${TEAM_MEMBERS:-}"
DRY_RUN=false
SKIP_IF_EMPTY=false
INPUT_JSON=""

while [ $# -gt 0 ]; do
    case "$1" in
        --repo)
            REPO="$2"
            shift 2
            ;;
        --team)
            TEAM_MEMBERS="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=true
            shift
            ;;
        --skip-if-empty)
            SKIP_IF_EMPTY=true
            shift
            ;;
        --input-json)
            INPUT_JSON="$2"
            shift 2
            ;;
        *)
            echo "Unknown argument: $1" >&2
            exit 1
            ;;
    esac
done

ensure_jq() {
    if command -v jq >/dev/null 2>&1; then
        JQ_BIN="$(command -v jq)"
        return
    fi

    local jq_ver="1.7.1"
    local os arch asset
    os="$(uname -s)"
    arch="$(uname -m)"
    case "${os}:${arch}" in
        Linux:x86_64) asset="jq-linux-amd64" ;;
        Linux:aarch64|Linux:arm64) asset="jq-linux-arm64" ;;
        Darwin:x86_64) asset="jq-macos-amd64" ;;
        Darwin:arm64|Darwin:aarch64) asset="jq-macos-arm64" ;;
        *)
            echo "Unsupported platform for automatic jq download: ${os} ${arch}" >&2
            exit 1
            ;;
    esac

    local cache_root="${HOME:-/tmp}/.cache/vibeblox-ci"
    if ! mkdir -p "$cache_root" 2>/dev/null || [ ! -w "$cache_root" ]; then
        cache_root="/tmp/vibeblox-ci-cache-$(id -u)"
        mkdir -p "$cache_root"
    fi

    local cached_jq="${cache_root}/jq/${jq_ver}/jq"
    if [ ! -x "$cached_jq" ]; then
        echo "Downloading jq ${jq_ver} (${asset})..." >&2
        local tmp_file
        tmp_file="$(mktemp "${cache_root}/jq.XXXXXX")"
        curl -fsSL -o "$tmp_file" "https://github.com/jqlang/jq/releases/download/jq-${jq_ver}/${asset}"
        chmod +x "$tmp_file"
        mkdir -p "$(dirname "$cached_jq")"
        mv -f "$tmp_file" "$cached_jq"
    fi

    JQ_BIN="$cached_jq"
}

fetch_open_prs() {
    local out_file="$1"
    local tmp_dir
    tmp_dir="$(mktemp -d)"

    local page=1
    local combined="${tmp_dir}/combined.json"
    echo "[]" > "$combined"

    local -a auth_headers=(
        -H "Accept: application/vnd.github+json"
        -H "X-GitHub-Api-Version: 2022-11-28"
        -H "User-Agent: vibeblox-jenkins-pr-review-load"
    )
    if [ -n "${GITHUB_TOKEN:-}" ]; then
        auth_headers+=(-H "Authorization: Bearer ${GITHUB_TOKEN}")
    fi

    while true; do
        local page_file="${tmp_dir}/page_${page}.json"
        local headers_file="${tmp_dir}/headers_${page}.txt"
        local http_code
        http_code="$(curl -sS -D "$headers_file" -o "$page_file" -w "%{http_code}" \
            "${auth_headers[@]}" \
            "https://api.github.com/repos/${REPO}/pulls?state=open&per_page=100&page=${page}")"

        if [ "$http_code" -lt 200 ] || [ "$http_code" -ge 300 ]; then
            echo "GitHub API error ${http_code}:" >&2
            cat "$page_file" >&2
            rm -rf "$tmp_dir"
            exit 1
        fi

        "$JQ_BIN" -s '.[0] + .[1]' "$combined" "$page_file" > "${combined}.next"
        mv -f "${combined}.next" "$combined"

        if ! grep -iq '^link:.*rel="next"' "$headers_file"; then
            break
        fi
        page=$((page + 1))
    done

    mv -f "$combined" "$out_file"
    rm -rf "$tmp_dir"
}

ensure_jq

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

PRS_FILE="${WORK_DIR}/prs.json"
if [ -n "$INPUT_JSON" ]; then
    cp -f "$INPUT_JSON" "$PRS_FILE"
else
    fetch_open_prs "$PRS_FILE"
fi

REPORT_FILE="${WORK_DIR}/report.txt"
PAYLOAD_FILE="${WORK_DIR}/payload.json"

"$JQ_BIN" -r \
    --arg repo "$REPO" \
    --arg team "$TEAM_MEMBERS" \
    '
    def format_age($created_at; $now_ts):
        (($now_ts - ($created_at | fromdateiso8601)) | floor) as $secs
        | (if $secs < 0 then 0 else ($secs / 3600 | floor) end) as $hours
        | if $hours < 24 then "\($hours)h"
          else
            (($hours / 24) | floor) as $d
            | ($hours % 24) as $r
            | if $r == 0 then "\($d)d" else "\($d)d \($r)h" end
          end;

    def trunc($s; $lim):
        if ($s | length) <= $lim then $s else $s[0:($lim - 3)] + "..." end;

    now as $now_ts
    | ($team | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))) as $members
    | ([.[] | select((.draft // false) | not)]) as $ready
    | ([.[] | select(.draft // false)]) as $drafts
    | ($ready | map(
        . + {
            _assigned: (
                ([(.requested_reviewers // [])[].login]) +
                ([(.requested_teams // [])[] | "team:" + .slug])
            )
        }
      )) as $ready_a
    | ([$ready_a[] | select((._assigned | length) == 0)]) as $unassigned
    | (
        reduce ($members[]) as $m ({}; .[$m] = (.[$m] // []))
        | reduce ($ready_a[]) as $pr (.;
            reduce ($pr._assigned[]) as $name (.;
                .[$name] = ((.[$name] // []) + [$pr])
            )
          )
      ) as $by_reviewer
    | ($by_reviewer | to_entries | sort_by(-(.value | length), (.key | ascii_downcase))) as $sorted
    | (
        [
            "PR Review Load Summary - \($repo)",
            "Open (ready): \($ready | length) | Draft: \($drafts | length) | Unassigned: \($unassigned | length)",
            "",
            "Reviewer load:"
        ]
        + (if ($sorted | length) > 0 then
            [$sorted[] | "  - \(.key): \(.value | length) (" + (if (.value | length) > 0 then ([.value[] | "#\(.number)"] | join(", ")) else "-" end) + ")"]
           else ["  - (no reviewers requested)"] end)
        + (if ($unassigned | length) > 0 then
            ["", "PRs waiting for reviewer:"]
            + [$unassigned[] | "  - #\(.number) \(.title) (by \(.user.login), \(format_age(.created_at; $now_ts)))"]
           else [] end)
        + (if ($drafts | length) > 0 then
            ["", "Draft PRs (excluded from load):"]
            + [$drafts[] | "  - #\(.number) \(.title) (by \(.user.login))"]
           else [] end)
      ) | join("\n")
    ' "$PRS_FILE" > "$REPORT_FILE"

"$JQ_BIN" \
    --arg repo "$REPO" \
    --arg team "$TEAM_MEMBERS" \
    '
    def format_age($created_at; $now_ts):
        (($now_ts - ($created_at | fromdateiso8601)) | floor) as $secs
        | (if $secs < 0 then 0 else ($secs / 3600 | floor) end) as $hours
        | if $hours < 24 then "\($hours)h"
          else
            (($hours / 24) | floor) as $d
            | ($hours % 24) as $r
            | if $r == 0 then "\($d)d" else "\($d)d \($r)h" end
          end;

    def trunc($s; $lim):
        if ($s | length) <= $lim then $s else $s[0:($lim - 3)] + "..." end;

    now as $now_ts
    | ($team | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))) as $members
    | ([.[] | select((.draft // false) | not)]) as $ready
    | ([.[] | select(.draft // false)]) as $drafts
    | ($ready | map(
        . + {
            _assigned: (
                ([(.requested_reviewers // [])[].login]) +
                ([(.requested_teams // [])[] | "team:" + .slug])
            )
        }
      )) as $ready_a
    | ([$ready_a[] | select((._assigned | length) == 0)]) as $unassigned
    | (
        reduce ($members[]) as $m ({}; .[$m] = (.[$m] // []))
        | reduce ($ready_a[]) as $pr (.;
            reduce ($pr._assigned[]) as $name (.;
                .[$name] = ((.[$name] // []) + [$pr])
            )
          )
      ) as $by_reviewer
    | ($by_reviewer | to_entries | sort_by(-(.value | length), (.key | ascii_downcase))) as $sorted
    | (if ($sorted | length) > 0 then
        ([$sorted[] | "**\(.key)**: `\(.value | length)` PR(s) — " + (if (.value | length) > 0 then ([.value[] | "[#\(.number)](\(.html_url))"] | join(", ")) else "-" end)] | join("\n"))
       else "No reviewers currently requested." end) as $load_val
    | ([{name: "Reviewer Load", value: trunc($load_val; 1024), inline: false}]
        + (if ($unassigned | length) > 0 then
            [{
                name: "Unassigned PRs (\($unassigned | length))",
                value: trunc(([$unassigned[] | "[#\(.number)](\(.html_url)) \(.title) *(by \(.user.login), \(format_age(.created_at; $now_ts)))*"] | join("\n")); 1024),
                inline: false
            }]
           else [] end)
        + (if ($drafts | length) > 0 then
            [{
                name: "Draft PRs (\($drafts | length))",
                value: trunc(([$drafts[] | "[#\(.number)](\(.html_url)) \(.title)"] | join("\n")); 1024),
                inline: false
            }]
           else [] end)
        + ([$sorted[] | select(.key | startswith("team:") | not) | {name: .key, count: (.value | length)}] as $indiv
            | if ($unassigned | length) > 0 and ($indiv | length) > 0 then
                ($indiv | map(.count) | min) as $min_load
                | ($indiv | map(select(.count == $min_load) | "**\(.name)**") | join(", ")) as $cands
                | [{
                    name: "Suggested Next Reviewer(s)",
                    value: trunc("\($cands) (`\($min_load)` pending)"; 1024),
                    inline: false
                  }]
              else [] end)
      ) as $fields
    | (if ($unassigned | length) == 0 and ($ready | length) == 0 then 3066993
       elif ($unassigned | length) > 0 then 15965202
       else 5793266 end) as $color
    | {
        username: "Jenkins PR Review Load",
        embeds: [{
            title: "PR Review Load — \($repo)",
            url: "https://github.com/\($repo)/pulls",
            description: "Ready: **\($ready | length)** · Unassigned: **\($unassigned | length)** · Draft: **\($drafts | length)**",
            color: $color,
            fields: $fields,
            timestamp: ($now_ts | floor | todateiso8601)
        }]
      }
    ' "$PRS_FILE" > "$PAYLOAD_FILE"

READY_COUNT="$("$JQ_BIN" '[.[] | select((.draft // false) | not)] | length' "$PRS_FILE")"

cat "$REPORT_FILE"

if [ "$DRY_RUN" = "true" ]; then
    echo ""
    echo "[dry-run] Skipped sending to Discord."
    exit 0
fi

if [ "$SKIP_IF_EMPTY" = "true" ] && [ "$READY_COUNT" -eq 0 ]; then
    echo ""
    echo "[skip-if-empty] No ready-for-review open PRs; skipped Discord."
    exit 0
fi

WEBHOOK_URL="${DISCORD_WEBHOOK_URL:-}"
if [ -z "$WEBHOOK_URL" ]; then
    echo ""
    echo "[info] DISCORD_WEBHOOK_URL is not set; printed report only."
    exit 0
fi

case "${WEBHOOK_URL%/}" in
    */github)
        echo "ERROR: DISCORD_WEBHOOK_URL must be the standard Discord webhook URL (without '/github' suffix)." >&2
        exit 1
        ;;
esac

DISCORD_RESP="${WORK_DIR}/discord_response.txt"
DISCORD_CODE="$(curl -sS -o "$DISCORD_RESP" -w "%{http_code}" \
    -H "Content-Type: application/json" \
    -H "User-Agent: vibeblox-jenkins-pr-review-load" \
    -d @"$PAYLOAD_FILE" \
    "$WEBHOOK_URL")"

if [ "$DISCORD_CODE" -lt 200 ] || [ "$DISCORD_CODE" -ge 300 ]; then
    echo "Discord webhook error ${DISCORD_CODE}:" >&2
    cat "$DISCORD_RESP" >&2
    exit 1
fi

echo ""
echo "Sent PR review load summary to Discord."
