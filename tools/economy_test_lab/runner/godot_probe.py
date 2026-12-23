"""Official Godot 4.3 resolver check and binary fingerprinting for ET-2 (Linux x86_64 only)."""

from __future__ import annotations

import hashlib
import os
import platform
import subprocess
from dataclasses import dataclass
from pathlib import Path

from .constants import RUNNER_EXPECTED_GODOT_VERSION


class GodotProbeError(RuntimeError):
    """Raised when Godot 4.3 is unavailable, unsupported, or wrong version (exit code 2)."""


@dataclass(frozen=True)
class GodotInfo:
    path: str
    version: str
    binary_sha256: str
    platform_system: str
    platform_machine: str

    def to_sanitized_dict(self) -> dict[str, str]:
        return {
            "binary_name": Path(self.path).name,
            "version": self.version,
            "binary_sha256": self.binary_sha256,
            "platform_system": self.platform_system,
            "platform_machine": self.platform_machine,
        }


def check_supported_runtime_platform(
    *,
    system_override: str | None = None,
    machine_override: str | None = None,
) -> tuple[str, str]:
    sys_name = system_override if system_override is not None else platform.system()
    mach = machine_override if machine_override is not None else platform.machine()
    if sys_name != "Linux" or mach not in ("x86_64", "amd64"):
        raise GodotProbeError(
            f"ET-2の実走は Linux x86_64 限定です（検出: {sys_name} / {mach}）。"
            "非実走のET-1機能は利用可能です。"
        )
    return sys_name, mach


def file_sha256_streaming(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def probe_godot43(
    repo_root: Path,
    *,
    godot_bin_override: str | None = None,
    system_override: str | None = None,
    machine_override: str | None = None,
) -> GodotInfo:
    """Resolve and verify exact Godot 4.3.stable.official.77dcf97d8 without downloading."""
    sys_name, mach = check_supported_runtime_platform(
        system_override=system_override,
        machine_override=machine_override,
    )

    candidate = godot_bin_override if godot_bin_override is not None else os.environ.get("GODOT_BIN", "").strip()
    if candidate:
        bin_path = Path(candidate)
        if not bin_path.is_file():
            raise GodotProbeError(f"指定されたGODOT_BINが存在しません: {bin_path.name}")
    else:
        resolver = repo_root / "tools" / "godot" / "resolve_godot43.sh"
        if not resolver.is_file():
            raise GodotProbeError("tools/godot/resolve_godot43.sh が見つかりません")
        try:
            cp = subprocess.run(
                ["bash", str(resolver), "--check"],
                cwd=str(repo_root),
                capture_output=True,
                text=True,
                encoding="utf-8",
                timeout=30,
                check=False,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            raise GodotProbeError(f"Godot 4.3解決スクリプトの実行に失敗しました: {exc}") from exc
        if cp.returncode != 0:
            detail = (cp.stderr or cp.stdout or "").strip().splitlines()
            msg = detail[-1] if detail else "適合するGodot 4.3が見つかりません"
            raise GodotProbeError(f"Godot 4.3 (--check) 未確認: {msg}（tools/godot/README.md に従い事前準備してください）")
        lines = [ln.strip() for ln in cp.stdout.splitlines() if ln.strip()]
        if len(lines) != 1:
            raise GodotProbeError("resolve_godot43.sh --check の出力形式が不正です")
        bin_path = Path(lines[0])
        if not bin_path.is_file():
            raise GodotProbeError(f"解決されたGodotバイナリが存在しません: {bin_path.name}")

    try:
        vcp = subprocess.run(
            [str(bin_path), "--version"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=20,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise GodotProbeError(f"Godot --version の実行に失敗しました: {exc}") from exc
    if vcp.returncode != 0:
        raise GodotProbeError(f"Godot --version が異常終了しました: exit={vcp.returncode}")

    version = (vcp.stdout or "").strip().splitlines()[0].strip() if (vcp.stdout or "").strip() else ""
    if version != RUNNER_EXPECTED_GODOT_VERSION:
        raise GodotProbeError(
            f"Godotバージョン不一致: actual={version!r} expected={RUNNER_EXPECTED_GODOT_VERSION!r}"
        )

    sha = file_sha256_streaming(bin_path)
    return GodotInfo(
        path=str(bin_path.resolve()),
        version=version,
        binary_sha256=sha,
        platform_system=sys_name,
        platform_machine=mach,
    )
