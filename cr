#!/usr/bin/env python3
import argparse
import os
import re
import shutil
import sqlite3
import subprocess
import sys
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Iterable


CODEX_DIR = Path.home() / ".codex"
STATE_DB = CODEX_DIR / "state_5.sqlite"
UUID_RE = re.compile(r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$")
UUID_PREFIX_RE = re.compile(r"^[0-9a-f]{6,}$")


@dataclass
class SessionRow:
    session_id: str
    provider: str
    cwd: str
    title: str
    created_at: int
    cli_version: str
    archived: int

    @property
    def created_label(self) -> str:
        return datetime.fromtimestamp(self.created_at).strftime("%Y-%m-%d %H:%M")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Cross-provider Codex resume helper.",
        epilog=(
            "Examples:\n"
            "  cr\n"
            "  cr --all\n"
            "  cr FlowCache\n"
            "  cr --provider gmn --list\n"
            "  cr --cwd /mnt/f/work/codexwork --list\n"
            "  cr last\n"
            "  cr 019d3cc2-73d5-7153-82e2-28725767c5ef\n"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "terms",
        nargs="*",
        help="Search terms, 'last', or a session id / session id prefix.",
    )
    parser.add_argument("--provider", help="Filter by model_provider substring.")
    parser.add_argument(
        "--cwd",
        help="Filter by cwd. Paths use project-prefix matching; plain text uses substring matching.",
    )
    parser.add_argument(
        "--all",
        dest="search_all",
        action="store_true",
        help="Show sessions from all projects instead of the current directory.",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=30,
        help="Maximum number of sessions to show. Default: 30.",
    )
    parser.add_argument(
        "--list",
        action="store_true",
        help="List matching sessions and exit.",
    )
    parser.add_argument(
        "--include-archived",
        action="store_true",
        help="Include archived sessions.",
    )
    parser.add_argument(
        "--include-non-interactive",
        action="store_true",
        help="Pass through to `codex resume`.",
    )
    parser.add_argument(
        "--prompt",
        help="Prompt to pass to `codex resume` after the session is selected.",
    )
    return parser.parse_args()


def require_db() -> None:
    if not STATE_DB.exists():
        print(f"Codex state DB not found: {STATE_DB}", file=sys.stderr)
        sys.exit(1)


def connect_db() -> sqlite3.Connection:
    require_db()
    conn = sqlite3.connect(str(STATE_DB))
    conn.row_factory = sqlite3.Row
    return conn


def looks_like_path(value: str) -> bool:
    if not value:
        return False
    if value.startswith(("~", ".", "/")):
        return True
    if "/" in value or "\\" in value:
        return True
    if re.match(r"^[A-Za-z]:[\\/]", value):
        return True
    return Path(value).expanduser().exists()


def normalize_cwd_path(value: str) -> str:
    path = Path(value).expanduser()
    if not path.is_absolute():
        path = Path.cwd() / path
    return str(path.resolve()).rstrip("/") or "/"


def resolve_cwd_filter(raw_cwd: str | None, search_all: bool) -> tuple[str | None, bool]:
    if raw_cwd:
        if looks_like_path(raw_cwd):
            return normalize_cwd_path(raw_cwd), True
        return raw_cwd, False
    if search_all:
        return None, False
    return normalize_cwd_path(str(Path.cwd())), True


def fetch_sessions(
    query: str | None,
    provider: str | None,
    cwd: str | None,
    cwd_prefix: bool,
    limit: int,
    include_archived: bool,
) -> list[SessionRow]:
    sql = """
    SELECT
      id,
      COALESCE(model_provider, '<null>') AS provider,
      COALESCE(cwd, '') AS cwd,
      COALESCE(title, first_user_message, '') AS title,
      created_at,
      COALESCE(cli_version, '') AS cli_version,
      COALESCE(archived, 0) AS archived
    FROM threads
    """
    where: list[str] = []
    params: list[object] = []

    if not include_archived:
        where.append("COALESCE(archived, 0) = 0")
    if provider:
        where.append("LOWER(COALESCE(model_provider, '')) LIKE ?")
        params.append(f"%{provider.lower()}%")
    if cwd:
        if cwd_prefix:
            normalized_cwd = cwd.lower().rstrip("/") or "/"
            where.append(
                "("
                "LOWER(COALESCE(cwd, '')) = ? OR "
                "LOWER(COALESCE(cwd, '')) LIKE ?"
                ")"
            )
            params.extend([normalized_cwd, normalized_cwd + "/%"])
        else:
            where.append("LOWER(COALESCE(cwd, '')) LIKE ?")
            params.append(f"%{cwd.lower()}%")
    if query:
        where.append(
            "("
            "LOWER(id) LIKE ? OR "
            "LOWER(COALESCE(model_provider, '')) LIKE ? OR "
            "LOWER(COALESCE(cwd, '')) LIKE ? OR "
            "LOWER(COALESCE(title, first_user_message, '')) LIKE ?"
            ")"
        )
        q = f"%{query.lower()}%"
        params.extend([q, q, q, q])

    if where:
        sql += " WHERE " + " AND ".join(where)
    sql += " ORDER BY created_at DESC LIMIT ?"
    params.append(max(1, limit))

    with connect_db() as conn:
        rows = conn.execute(sql, params).fetchall()

    return [
        SessionRow(
            session_id=row["id"],
            provider=row["provider"],
            cwd=row["cwd"],
            title=row["title"],
            created_at=row["created_at"],
            cli_version=row["cli_version"],
            archived=row["archived"],
        )
        for row in rows
    ]


def resolve_session_prefix(prefix: str) -> list[SessionRow]:
    return resolve_session_prefix_filtered(
        prefix=prefix,
        provider=None,
        cwd=None,
        cwd_prefix=False,
        include_archived=True,
    )


def resolve_session_prefix_filtered(
    prefix: str,
    provider: str | None,
    cwd: str | None,
    cwd_prefix: bool,
    include_archived: bool,
) -> list[SessionRow]:
    sql = """
    SELECT
      id,
      COALESCE(model_provider, '<null>') AS provider,
      COALESCE(cwd, '') AS cwd,
      COALESCE(title, first_user_message, '') AS title,
      created_at,
      COALESCE(cli_version, '') AS cli_version,
      COALESCE(archived, 0) AS archived
    FROM threads
    """
    where = ["LOWER(id) LIKE ?"]
    params: list[object] = [prefix.lower() + "%"]

    if not include_archived:
        where.append("COALESCE(archived, 0) = 0")
    if provider:
        where.append("LOWER(COALESCE(model_provider, '')) LIKE ?")
        params.append(f"%{provider.lower()}%")
    if cwd:
        if cwd_prefix:
            normalized_cwd = cwd.lower().rstrip("/") or "/"
            where.append(
                "("
                "LOWER(COALESCE(cwd, '')) = ? OR "
                "LOWER(COALESCE(cwd, '')) LIKE ?"
                ")"
            )
            params.extend([normalized_cwd, normalized_cwd + "/%"])
        else:
            where.append("LOWER(COALESCE(cwd, '')) LIKE ?")
            params.append(f"%{cwd.lower()}%")

    sql += " WHERE " + " AND ".join(where)
    sql += " ORDER BY created_at DESC"

    with connect_db() as conn:
        rows = conn.execute(sql, params).fetchall()
    return [
        SessionRow(
            session_id=row["id"],
            provider=row["provider"],
            cwd=row["cwd"],
            title=row["title"],
            created_at=row["created_at"],
            cli_version=row["cli_version"],
            archived=row["archived"],
        )
        for row in rows
    ]


def truncate(text: str, width: int) -> str:
    if width <= 0:
        return ""
    if len(text) <= width:
        return text
    if width <= 3:
        return text[:width]
    return text[: width - 3] + "..."


def format_rows(rows: Iterable[SessionRow]) -> list[str]:
    width = shutil.get_terminal_size((140, 40)).columns
    lines: list[str] = []
    for idx, row in enumerate(rows, start=1):
        provider = truncate(row.provider, 12)
        cwd = truncate(row.cwd, 42 if width >= 120 else 28)
        title_width = max(20, width - 95)
        title = truncate(row.title or "<no title>", title_width)
        lines.append(
            f"{idx:>2}. {row.created_label}  "
            f"{provider:<12}  "
            f"{truncate(row.session_id, 12):<12}  "
            f"{cwd:<42}  "
            f"{title}"
        )
    return lines


def print_rows(rows: list[SessionRow]) -> None:
    if not rows:
        print("No matching sessions.")
        return
    print(" #  Created           Provider      Session ID    CWD                                         Title")
    for line in format_rows(rows):
        print(line)


def choose_interactively(
    initial_rows: list[SessionRow],
    provider: str | None,
    cwd: str | None,
    cwd_prefix: bool,
    limit: int,
    include_archived: bool,
) -> str:
    rows = initial_rows
    while True:
        print_rows(rows)
        answer = input(
            "\nSelect number / session id / /search / Enter=latest / q=quit: "
        ).strip()
        if not answer:
            if rows:
                return rows[0].session_id
            answer = "/"
        if answer.lower() in {"q", "quit", "exit"}:
            sys.exit(0)
        if answer.startswith("/"):
            query = answer[1:].strip() or None
            rows = fetch_sessions(query, provider, cwd, cwd_prefix, limit, include_archived)
            continue
        if answer.isdigit():
            idx = int(answer) - 1
            if 0 <= idx < len(rows):
                return rows[idx].session_id
            print("Invalid number.", file=sys.stderr)
            continue
        matches = resolve_session_prefix_filtered(
            prefix=answer,
            provider=provider,
            cwd=cwd,
            cwd_prefix=cwd_prefix,
            include_archived=include_archived,
        )
        if len(matches) == 1:
            return matches[0].session_id
        if len(matches) > 1:
            print("Multiple sessions match that prefix. Refine it or choose a number.", file=sys.stderr)
            rows = matches[:limit]
            continue
        print("No session matched that value.", file=sys.stderr)


def build_resume_command(
    session_id: str | None,
    prompt: str | None,
    include_non_interactive: bool,
    last: bool,
) -> list[str]:
    cmd = ["codex", "resume", "--all"]
    if include_non_interactive:
        cmd.append("--include-non-interactive")
    if last:
        cmd.append("--last")
    elif session_id:
        cmd.append(session_id)
    if prompt:
        cmd.append(prompt)
    return cmd


def main() -> int:
    args = parse_args()

    if args.limit <= 0:
        print("--limit must be >= 1", file=sys.stderr)
        return 2

    terms = list(args.terms)
    prompt = args.prompt
    cwd_filter, cwd_prefix = resolve_cwd_filter(args.cwd, args.search_all)

    if terms and terms[0].lower() == "last":
        if prompt is None and len(terms) > 1:
            prompt = " ".join(terms[1:])
        os.execvp(
            "codex",
            build_resume_command(
                session_id=None,
                prompt=prompt,
                include_non_interactive=args.include_non_interactive,
                last=True,
            ),
        )

    if terms and (UUID_RE.fullmatch(terms[0]) or UUID_PREFIX_RE.fullmatch(terms[0])):
        matches = resolve_session_prefix_filtered(
            prefix=terms[0],
            provider=args.provider,
            cwd=cwd_filter,
            cwd_prefix=cwd_prefix,
            include_archived=args.include_archived,
        )
        if len(matches) == 1:
            if prompt is None and len(terms) > 1:
                prompt = " ".join(terms[1:])
            os.execvp(
                "codex",
                build_resume_command(
                    session_id=matches[0].session_id,
                    prompt=prompt,
                    include_non_interactive=args.include_non_interactive,
                    last=False,
                ),
            )
        elif len(matches) > 1:
            print("Multiple sessions match that prefix. Use a longer prefix.", file=sys.stderr)
            print_rows(matches[: args.limit])
            return 1

    query = " ".join(terms).strip() or None
    rows = fetch_sessions(
        query=query,
        provider=args.provider,
        cwd=cwd_filter,
        cwd_prefix=cwd_prefix,
        limit=args.limit,
        include_archived=args.include_archived,
    )

    if args.list:
        print_rows(rows)
        return 0 if rows else 1

    session_id = choose_interactively(
        initial_rows=rows,
        provider=args.provider,
        cwd=cwd_filter,
        cwd_prefix=cwd_prefix,
        limit=args.limit,
        include_archived=args.include_archived,
    )

    os.execvp(
        "codex",
        build_resume_command(
            session_id=session_id,
            prompt=prompt,
            include_non_interactive=args.include_non_interactive,
            last=False,
        ),
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
