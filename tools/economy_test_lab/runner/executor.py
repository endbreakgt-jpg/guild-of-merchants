"""Injectable subprocess executor with monotonic timeout, disk byte monitoring, and process-group cleanup."""

from __future__ import annotations

import os
import signal
import subprocess
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Protocol

from .constants import RUNNER_KILL_GRACE_SECONDS, RUNNER_POLL_INTERVAL_SECONDS


@dataclass(frozen=True)
class ExecutionRequest:
    argv: tuple[str, ...]
    cwd: Path
    env: dict[str, str]
    log_path: Path
    monitored_files: tuple[Path, ...]
    timeout_seconds: float
    max_output_bytes: int
    poll_interval_seconds: float = RUNNER_POLL_INTERVAL_SECONDS
    kill_grace_seconds: float = RUNNER_KILL_GRACE_SECONDS


@dataclass(frozen=True)
class ExecutionResult:
    exit_code: int | None
    terminated_reason: str  # "completed" | "nonzero_exit" | "timeout" | "output_limit" | "interrupted" | "launch_error"
    elapsed_seconds: float
    output_bytes: int
    error_message: str = ""
    pid: int | None = None


class Executor(Protocol):
    def run(
        self,
        req: ExecutionRequest,
        on_start: Callable[[int], None] | None = None,
    ) -> ExecutionResult: ...


def _total_monitored_bytes(paths: tuple[Path, ...]) -> int:
    total = 0
    for p in paths:
        try:
            if p.is_file():
                total += p.stat().st_size
        except OSError:
            pass
    return total


def _terminate_process_group(proc: subprocess.Popen[bytes], grace_seconds: float) -> None:
    """Terminate the entire process group safely and reap the child process."""
    if proc.poll() is not None:
        return
    try:
        pgid = os.getpgid(proc.pid)
    except OSError:
        pgid = None

    try:
        if pgid is not None and hasattr(os, "killpg"):
            os.killpg(pgid, signal.SIGTERM)
        else:
            proc.terminate()
    except OSError:
        pass

    deadline = time.monotonic() + max(0.05, grace_seconds)
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            return
        time.sleep(0.05)

    try:
        if pgid is not None and hasattr(os, "killpg"):
            os.killpg(pgid, signal.SIGKILL)
        else:
            proc.kill()
    except OSError:
        pass

    try:
        proc.wait(timeout=5.0)
    except subprocess.TimeoutExpired:
        pass


class SubprocessExecutor:
    """Real subprocess executor with process-group isolation (no shell=True)."""

    def __init__(self, clock: Callable[[], float] = time.monotonic) -> None:
        self._clock = clock

    def run(
        self,
        req: ExecutionRequest,
        on_start: Callable[[int], None] | None = None,
    ) -> ExecutionResult:
        start = self._clock()
        req.log_path.parent.mkdir(parents=True, exist_ok=True)
        prev_sigterm = None
        interrupted = False

        def _handle_sigterm(_signum: int, _frame: object) -> None:
            nonlocal interrupted
            interrupted = True
            raise KeyboardInterrupt("SIGTERM received")

        use_sigterm = hasattr(signal, "SIGTERM") and hasattr(signal, "getsignal")
        if use_sigterm:
            try:
                prev_sigterm = signal.getsignal(signal.SIGTERM)
                signal.signal(signal.SIGTERM, _handle_sigterm)
            except (ValueError, OSError):
                prev_sigterm = None

        proc: subprocess.Popen[bytes] | None = None
        log_fp = None
        try:
            log_fp = req.log_path.open("wb")
            try:
                proc = subprocess.Popen(
                    list(req.argv),
                    cwd=str(req.cwd),
                    env=req.env,
                    stdout=log_fp,
                    stderr=subprocess.STDOUT,
                    start_new_session=True,
                )
            except OSError as exc:
                elapsed = max(0.0, self._clock() - start)
                return ExecutionResult(
                    exit_code=None,
                    terminated_reason="launch_error",
                    elapsed_seconds=round(elapsed, 4),
                    output_bytes=_total_monitored_bytes(req.monitored_files),
                    error_message=f"プロセス起動失敗: {exc}",
                    pid=None,
                )

            if on_start is not None:
                on_start(proc.pid)

            poll_step = max(0.01, req.poll_interval_seconds)
            while True:
                rc = proc.poll()
                elapsed = max(0.0, self._clock() - start)
                out_bytes = _total_monitored_bytes(req.monitored_files)

                if out_bytes > req.max_output_bytes:
                    _terminate_process_group(proc, req.kill_grace_seconds)
                    elapsed_end = max(0.0, self._clock() - start)
                    bytes_end = _total_monitored_bytes(req.monitored_files)
                    return ExecutionResult(
                        exit_code=proc.returncode,
                        terminated_reason="output_limit",
                        elapsed_seconds=round(elapsed_end, 4),
                        output_bytes=bytes_end,
                        error_message=f"出力容量上限超過: actual={bytes_end} > limit={req.max_output_bytes}",
                        pid=proc.pid,
                    )

                if rc is not None:
                    reason = "completed" if rc == 0 else "nonzero_exit"
                    return ExecutionResult(
                        exit_code=rc,
                        terminated_reason=reason,
                        elapsed_seconds=round(elapsed, 4),
                        output_bytes=out_bytes,
                        error_message="" if rc == 0 else f"異常終了: exit={rc}",
                        pid=proc.pid,
                    )

                if elapsed >= req.timeout_seconds:
                    _terminate_process_group(proc, req.kill_grace_seconds)
                    elapsed_end = max(0.0, self._clock() - start)
                    bytes_end = _total_monitored_bytes(req.monitored_files)
                    return ExecutionResult(
                        exit_code=proc.returncode,
                        terminated_reason="timeout",
                        elapsed_seconds=round(elapsed_end, 4),
                        output_bytes=bytes_end,
                        error_message=f"タイムアウト打切り: elapsed={elapsed_end:.3f}s >= limit={req.timeout_seconds}s",
                        pid=proc.pid,
                    )

                time.sleep(poll_step)
        except KeyboardInterrupt:
            if proc is not None:
                _terminate_process_group(proc, req.kill_grace_seconds)
            elapsed_end = max(0.0, self._clock() - start)
            bytes_end = _total_monitored_bytes(req.monitored_files)
            return ExecutionResult(
                exit_code=proc.returncode if proc is not None else None,
                terminated_reason="interrupted",
                elapsed_seconds=round(elapsed_end, 4),
                output_bytes=bytes_end,
                error_message="割込み(SIGTERM/SIGINT)により停止・証拠保全",
                pid=proc.pid if proc is not None else None,
            )
        finally:
            if log_fp is not None:
                try:
                    log_fp.close()
                except OSError:
                    pass
            if use_sigterm and prev_sigterm is not None:
                try:
                    signal.signal(signal.SIGTERM, prev_sigterm)
                except (ValueError, OSError):
                    pass
