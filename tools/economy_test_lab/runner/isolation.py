"""Isolated project export (via local git archive), XDG isolation, and class cache preparation."""

from __future__ import annotations

import hashlib
import io
import os
import shutil
import subprocess
import tarfile
from pathlib import Path
from typing import Any

from ..output import OutputSafetyError


class SourceMissingError(RuntimeError):
    """Raised when the target Git commit object is not present locally (exit code 3)."""


def validate_runner_output_root(out_dir: Path, repo_root: Path) -> None:
    """Refuse outputs inside the repository working tree, symlinks, or unsafe paths."""
    if any(ord(ch) < 32 or ord(ch) == 127 for ch in str(out_dir)):
        raise OutputSafetyError("出力先パスに制御文字が含まれています")

    if out_dir.is_absolute():
        cur = Path(out_dir.anchor)
        parts = out_dir.parts[1:]
    else:
        cur = Path.cwd()
        parts = out_dir.parts
    for part in parts:
        cur = cur / part
        if cur.is_symlink():
            raise OutputSafetyError(f"出力先経路にシンボリックリンクが含まれています: {cur}")

    if out_dir.exists() and not out_dir.is_dir():
        raise OutputSafetyError("出力先がディレクトリではありません")

    # Check managed subdirectories for symlinks without following them
    for name in ("conditions", "work", ".et1_lock", "plan.json", "ledger.json", "manifest.json", "checks.json", "summary.txt"):
        sub = out_dir / name
        if sub.is_symlink():
            raise OutputSafetyError(f"出力先管理下に危険なシンボリックリンクが含まれています: {sub}")

    for managed in (out_dir / "conditions", out_dir / "work"):
        if managed.exists() and managed.is_dir():
            stack = [managed]
            while stack:
                d = stack.pop()
                try:
                    with os.scandir(d) as it:
                        for entry in it:
                            if entry.is_symlink():
                                raise OutputSafetyError(f"出力先管理下に危険なシンボリックリンクが含まれています: {entry.path}")
                            if entry.is_dir(follow_symlinks=False):
                                stack.append(Path(entry.path))
                except OSError as exc:
                    raise OutputSafetyError(f"出力先管理領域の検査に失敗しました: {d}: {exc}") from exc

    resolved_out = out_dir.resolve()
    resolved_repo = repo_root.resolve()
    if resolved_out == resolved_repo:
        raise OutputSafetyError("リポジトリ直下への出力は禁止されています")
    try:
        resolved_out.relative_to(resolved_repo)
        raise OutputSafetyError("リポジトリ配下への出力は禁止されています（専用のリポジトリ外領域を指定してください）")
    except ValueError:
        pass
    try:
        resolved_repo.relative_to(resolved_out)
        raise OutputSafetyError("出力先配下にリポジトリが含まれるため拒否しました")
    except ValueError:
        pass


def check_local_commit_exists(repo_root: Path, commit_sha: str) -> bool:
    """Return True if commit_sha exists as a local git commit object (never fetches)."""
    try:
        cp = subprocess.run(
            ["git", "cat-file", "-t", commit_sha],
            cwd=str(repo_root),
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=15,
            check=False,
        )
        return cp.returncode == 0 and cp.stdout.strip() == "commit"
    except (OSError, subprocess.SubprocessError):
        return False


def export_commit_to_isolated_dir(repo_root: Path, commit_sha: str, target_dir: Path) -> dict[str, Any]:
    """Extract tracked files of commit_sha into empty target_dir using local git archive only."""
    if not check_local_commit_exists(repo_root, commit_sha):
        raise SourceMissingError(
            f"対象コミット {commit_sha} がローカルGitに存在しません。"
            "暗黙fetchは行わないため、必要に応じて `git fetch origin` で取得してください。"
        )
    if target_dir.exists():
        raise OutputSafetyError(f"展開先が既に存在します（上書き防止）: {target_dir}")
    target_dir.mkdir(parents=True, exist_ok=False)

    try:
        cp = subprocess.run(
            ["git", "archive", "--format=tar", commit_sha],
            cwd=str(repo_root),
            capture_output=True,
            timeout=120,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise RuntimeError(f"git archive の実行に失敗しました: {exc}") from exc

    if cp.returncode != 0:
        err = cp.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(f"git archive が失敗しました (exit={cp.returncode}): {err}")

    resolved_target = target_dir.resolve()
    file_count = 0
    with tarfile.open(fileobj=io.BytesIO(cp.stdout), mode="r:") as tf:
        for member in tf.getmembers():
            dest = (target_dir / member.name).resolve()
            try:
                dest.relative_to(resolved_target)
            except ValueError as exc:
                raise OutputSafetyError(f"アーカイブ内に不正なパスを検出しました: {member.name}") from exc
            if member.issym() or member.islnk():
                raise OutputSafetyError(f"アーカイブ内にリンクを検出しました: {member.name}")
            if member.isdir():
                dest.mkdir(parents=True, exist_ok=True)
            elif member.isfile():
                dest.parent.mkdir(parents=True, exist_ok=True)
                src = tf.extractfile(member)
                if src is not None:
                    dest.write_bytes(src.read())
                    file_count += 1

    return {"commit_sha": commit_sha, "exported_files": file_count}


def prepare_isolated_class_cache(repo_root: Path, project_dir: Path) -> dict[str, Any]:
    """Copy verified global_script_class_cache.cfg into isolated project/.godot if available."""
    src_cache = repo_root / ".godot" / "global_script_class_cache.cfg"
    if not src_cache.is_file() or src_cache.is_symlink():
        return {"status": "missing", "source": "none", "sha256": None}

    raw = src_cache.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    dst_dir = project_dir / ".godot"
    dst_dir.mkdir(parents=True, exist_ok=True)
    dst_file = dst_dir / "global_script_class_cache.cfg"
    dst_file.write_bytes(raw)
    return {
        "status": "copied_from_verified_cache",
        "source": ".godot/global_script_class_cache.cfg",
        "bytes": len(raw),
        "sha256": sha,
    }


def make_isolated_xdg_env(attempt_dir: Path, base_env: dict[str, str] | None = None) -> tuple[dict[str, str], dict[str, Path]]:
    """Create isolated XDG_DATA_HOME, XDG_CONFIG_HOME, XDG_CACHE_HOME under attempt_dir."""
    xdg_dirs = {
        "XDG_DATA_HOME": attempt_dir / "xdg_data",
        "XDG_CONFIG_HOME": attempt_dir / "xdg_config",
        "XDG_CACHE_HOME": attempt_dir / "xdg_cache",
    }
    for d in xdg_dirs.values():
        d.mkdir(parents=True, exist_ok=True)

    env = dict(os.environ if base_env is None else base_env)
    for k, d in xdg_dirs.items():
        env[k] = str(d)
    return env, xdg_dirs


def cleanup_dir_safely(target: Path, allowed_parent: Path) -> None:
    """Remove temporary exported project dir only if strictly contained under allowed_parent."""
    if not target.exists() or target.is_symlink():
        return
    try:
        target.resolve().relative_to(allowed_parent.resolve())
    except ValueError:
        return
    shutil.rmtree(target, ignore_errors=True)
