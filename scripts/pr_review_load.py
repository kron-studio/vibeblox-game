#!/usr/bin/env python3
"""Fetch open GitHub PRs, summarize reviewer load, and optionally post to Discord.

Uses Python 3 standard library only (no extra dependencies required on Jenkins agent).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request
from collections import defaultdict
from datetime import datetime, timezone


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Summarize GitHub PR review load.")
    parser.add_argument(
        "--repo",
        default=os.environ.get("GITHUB_REPO", "kron-studio/vibeblox-game"),
        help="GitHub repository in owner/name format.",
    )
    parser.add_argument(
        "--team",
        default=os.environ.get("TEAM_MEMBERS", ""),
        help="Optional comma-separated GitHub usernames to include (even with 0 pending reviews).",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print report to stdout without sending to Discord.",
    )
    parser.add_argument(
        "--skip-if-empty",
        action="store_true",
        help="Do not send Discord notification when there are no ready-for-review open PRs.",
    )
    return parser.parse_args()


def github_get_open_prs(repo: str, token: str) -> list[dict]:
    prs: list[dict] = []
    url: str | None = f"https://api.github.com/repos/{repo}/pulls?state=open&per_page=100"

    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "vibeblox-jenkins-pr-review-load",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"

    while url:
        req = urllib.request.Request(url, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                data = json.loads(resp.read().decode("utf-8"))
                prs.extend(data)
                link = resp.headers.get("Link", "")
                match = re.search(r'<([^>]+)>;\s*rel="next"', link)
                url = match.group(1) if match else None
        except urllib.error.HTTPError as exc:
            body = exc.read().decode("utf-8", errors="replace")
            raise RuntimeError(f"GitHub API error {exc.code}: {body}") from exc

    return prs


def format_age(created_at: str, now: datetime) -> str:
    created = datetime.fromisoformat(created_at.replace("Z", "+00:00"))
    hours = max(0, int((now - created).total_seconds() // 3600))
    if hours < 24:
        return f"{hours}h"
    days, rem_hours = divmod(hours, 24)
    return f"{days}d {rem_hours}h" if rem_hours else f"{days}d"


def truncate(text: str, limit: int = 1024) -> str:
    if len(text) <= limit:
        return text
    return text[: limit - 3] + "..."


def build_report(
    repo: str, prs: list[dict], team_members: list[str]
) -> tuple[str, dict, int]:
    now = datetime.now(timezone.utc)
    ready_prs = [pr for pr in prs if not pr.get("draft", False)]
    draft_prs = [pr for pr in prs if pr.get("draft", False)]

    reviewer_prs: dict[str, list[dict]] = defaultdict(list)
    unassigned_prs: list[dict] = []

    for member in team_members:
        reviewer_prs.setdefault(member, [])

    for pr in ready_prs:
        reviewers: list[str] = [u["login"] for u in pr.get("requested_reviewers", [])]
        teams: list[str] = [f"team:{t['slug']}" for t in pr.get("requested_teams", [])]
        assigned = reviewers + teams
        if not assigned:
            unassigned_prs.append(pr)
        else:
            for name in assigned:
                reviewer_prs[name].append(pr)

    sorted_reviewers = sorted(
        reviewer_prs.items(),
        key=lambda item: (-len(item[1]), item[0].lower()),
    )

    lines: list[str] = [
        f"PR Review Load Summary - {repo}",
        f"Open (ready): {len(ready_prs)} | Draft: {len(draft_prs)} | Unassigned: {len(unassigned_prs)}",
        "",
        "Reviewer load:",
    ]

    if sorted_reviewers:
        for name, held in sorted_reviewers:
            pr_list = ", ".join(f"#{pr['number']}" for pr in held) if held else "-"
            lines.append(f"  - {name}: {len(held)} ({pr_list})")
    else:
        lines.append("  - (no reviewers requested)")

    if unassigned_prs:
        lines.append("")
        lines.append("PRs waiting for reviewer:")
        for pr in unassigned_prs:
            age = format_age(pr["created_at"], now)
            author = pr["user"]["login"]
            lines.append(f"  - #{pr['number']} {pr['title']} (by {author}, {age})")

    if draft_prs:
        lines.append("")
        lines.append("Draft PRs (excluded from load):")
        for pr in draft_prs:
            lines.append(f"  - #{pr['number']} {pr['title']} (by {pr['user']['login']})")

    report_text = "\n".join(lines)

    # Build Discord embed payload
    if sorted_reviewers:
        load_lines = []
        for name, held in sorted_reviewers:
            refs = (
                ", ".join(f"[#{pr['number']}]({pr['html_url']})" for pr in held)
                if held
                else "-"
            )
            load_lines.append(f"**{name}**: `{len(held)}` PR(s) — {refs}")
        load_value = "\n".join(load_lines)
    else:
        load_value = "No reviewers currently requested."

    fields: list[dict] = [
        {
            "name": "Reviewer Load",
            "value": truncate(load_value),
            "inline": False,
        }
    ]

    if unassigned_prs:
        unassigned_lines = [
            f"[#{pr['number']}]({pr['html_url']}) {pr['title']} "
            f"*(by {pr['user']['login']}, {format_age(pr['created_at'], now)})*"
            for pr in unassigned_prs
        ]
        fields.append(
            {
                "name": f"Unassigned PRs ({len(unassigned_prs)})",
                "value": truncate("\n".join(unassigned_lines)),
                "inline": False,
            }
        )

    if draft_prs:
        draft_lines = [
            f"[#{pr['number']}]({pr['html_url']}) {pr['title']}" for pr in draft_prs
        ]
        fields.append(
            {
                "name": f"Draft PRs ({len(draft_prs)})",
                "value": truncate("\n".join(draft_lines)),
                "inline": False,
            }
        )

    # Suggest who can take the next PR (exclude team: placeholders)
    individual_load = [
        (name, len(held))
        for name, held in sorted_reviewers
        if not name.startswith("team:")
    ]
    if unassigned_prs and individual_load:
        min_load = min(count for _, count in individual_load)
        candidates = [name for name, count in individual_load if count == min_load]
        fields.append(
            {
                "name": "Suggested Next Reviewer(s)",
                "value": truncate(", ".join(f"**{c}**" for c in candidates) + f" (`{min_load}` pending)"),
                "inline": False,
            }
        )

    color = 0x2ECC71 if not unassigned_prs and len(ready_prs) == 0 else (
        0xF39C12 if unassigned_prs else 0x5865F2
    )

    payload = {
        "username": "Jenkins PR Review Load",
        "embeds": [
            {
                "title": f"PR Review Load — {repo}",
                "url": f"https://github.com/{repo}/pulls",
                "description": (
                    f"Ready: **{len(ready_prs)}** · "
                    f"Unassigned: **{len(unassigned_prs)}** · "
                    f"Draft: **{len(draft_prs)}**"
                ),
                "color": color,
                "fields": fields,
                "timestamp": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
            }
        ],
    }

    return report_text, payload, len(ready_prs)


def post_discord(webhook_url: str, payload: dict) -> None:
    if webhook_url.rstrip("/").endswith("/github"):
        raise ValueError(
            "DISCORD_WEBHOOK_URL must be the standard Discord webhook URL (without '/github' suffix)."
        )
    data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        webhook_url,
        data=data,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "vibeblox-jenkins-pr-review-load",
        },
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            if resp.status not in (200, 204):
                raise RuntimeError(f"Unexpected Discord response status: {resp.status}")
    except urllib.error.HTTPError as exc:
        body = exc.read().decode("utf-8", errors="replace")
        raise RuntimeError(f"Discord webhook error {exc.code}: {body}") from exc


def main() -> int:
    args = parse_args()
    token = os.environ.get("GITHUB_TOKEN", "").strip()
    webhook_url = os.environ.get("DISCORD_WEBHOOK_URL", "").strip()
    team_members = [m.strip() for m in args.team.split(",") if m.strip()]

    prs = github_get_open_prs(args.repo, token)
    report_text, payload, ready_count = build_report(args.repo, prs, team_members)

    print(report_text)

    if args.dry_run:
        print("\n[dry-run] Skipped sending to Discord.")
        return 0

    if args.skip_if_empty and ready_count == 0:
        print("\n[skip-if-empty] No ready-for-review open PRs; skipped Discord.")
        return 0

    if not webhook_url:
        print("\n[info] DISCORD_WEBHOOK_URL is not set; printed report only.")
        return 0

    post_discord(webhook_url, payload)
    print("\nSent PR review load summary to Discord.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
