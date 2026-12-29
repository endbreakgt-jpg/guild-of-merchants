"""ET-2 orchestrator for v2 commands: plan, run, resume (isolated execution, budget, reuse, recovery)."""

from __future__ import annotations

import hashlib
import json
import os
import platform
import time
from pathlib import Path
from typing import Any, Callable

from .. import TOOL_NAME, TOOL_VERSION, repo_root
from .adapters import get_adapter
from ..checks import make_check
from .executor import ExecutionRequest, Executor, SubprocessExecutor
from .godot_probe import GodotInfo, GodotProbeError, file_sha256_streaming, probe_godot43
from .isolation import (
    SourceMissingError,
    check_local_commit_exists,
    cleanup_dir_safely,
    export_commit_to_isolated_dir,
    make_isolated_xdg_env,
    prepare_isolated_class_cache,
    validate_runner_output_root,
)
from .ledger import (
    LedgerCorruptedError,
    compute_audit_key,
    compute_execution_key,
    empty_ledger,
    file_sha256,
    has_existing_run_evidence,
    has_unreconciled_evidence,
    load_ledger,
    read_strict_json_file,
    save_ledger,
    utc_now,
    verify_audit_complete,
    verify_run_complete,
    write_atomic_json,
)
from ..output import OutputSafetyError, acquire_output_lock
from ..plan import PlanError
from .constants import (
    RUNNER_AUDIT_DEF_VERSION,
    RUNNER_EXPECTED_GODOT_VERSION,
    RUNNER_OUTPUT_SCHEMA_VERSION,
    S4_ESTIMATED_RAW_BYTES,
)
from .plan import RunnerCondition, ValidatedRunnerPlan, load_and_validate_runner_plan

EXIT_PRIORITY = (2, 1, 3, 0)


def _resolve_exit_code(breakdown: dict[str, list[str]]) -> int:
    for code in EXIT_PRIORITY:
        if breakdown.get(str(code)):
            return code
    return 0


def _status_label(exit_code: int) -> str:
    return {
        0: "OK",
        1: "CHECK_NG",
        2: "PLAN_OR_ENV_ERROR",
        3: "INCOMPLETE_OR_HELD",
    }.get(exit_code, "UNKNOWN")


def _safe_out_label(out_dir: Path) -> str:
    return f"<isolated_output>/{out_dir.name}"


def _class_cache_fingerprint_only(root: Path) -> str | None:
    src = root / ".godot" / "global_script_class_cache.cfg"
    if not src.is_file() or src.is_symlink():
        return None
    return hashlib.sha256(src.read_bytes()).hexdigest()


def _find_verified_matching_attempt(
    out_dir: Path,
    ledger: dict[str, Any],
    *,
    plan: ValidatedRunnerPlan,
    cond: RunnerCondition,
    adapter: Any,
    platform_system: str,
    platform_machine: str,
    class_cache_sha256: str | None,
    explicit_godot_bin: str | None = None,
) -> tuple[dict[str, Any] | None, dict[str, Any] | None, str]:
    """Find a completed attempt reusable WITHOUT invoking Godot (even --version)."""
    explicit_sha: str | None = None
    if explicit_godot_bin:
        bp = Path(explicit_godot_bin)
        if bp.is_file():
            explicit_sha = file_sha256_streaming(bp)

    for att in reversed(ledger.get("attempts", [])):
        if att.get("condition_id") != cond.id:
            continue
        if att.get("state") not in ("run_completed", "audit_ok", "audit_ng", "reaudit_needed"):
            continue
        rel_dir = att.get("attempt_rel_dir")
        exec_key = att.get("execution_key")
        eng_sha = att.get("engine_binary_sha256")
        eng_ver = att.get("engine_version")
        if not isinstance(rel_dir, str) or not isinstance(exec_key, str) or not isinstance(eng_sha, str) or not isinstance(eng_ver, str):
            continue
        if eng_ver != RUNNER_EXPECTED_GODOT_VERSION:
            continue
        if explicit_sha is not None and eng_sha != explicit_sha:
            continue

        expected_key = compute_execution_key(
            profile=plan.profile,
            source_sha=plan.source_sha,
            condition=cond,
            adapter_id=adapter.adapter_id,
            runner_script=adapter.runner_script,
            argv_template=adapter.argv_template(cond),
            observation_schema=adapter.observation_schema,
            engine_version=eng_ver,
            engine_binary_sha256=eng_sha,
            platform_system=platform_system,
            platform_machine=platform_machine,
            class_cache_sha256=class_cache_sha256,
        )
        if exec_key != expected_key:
            continue

        # Also check binary fingerprint on disk when stored path still exists (NO subprocess!)
        stored_bin_path = att.get("engine_binary_path_local")
        if isinstance(stored_bin_path, str) and stored_bin_path:
            sbp = Path(stored_bin_path)
            if sbp.is_file() and file_sha256_streaming(sbp) != eng_sha:
                continue

        attempt_dir = out_dir / rel_dir
        rc, rc_reason = verify_run_complete(attempt_dir, exec_key)
        if rc is None:
            return att, None, rc_reason
        return att, rc, "verified_run"
    return None, None, "no_matching_attempt"


def _render_et2_summary(
    *,
    command: str,
    exit_code: int,
    status_label: str,
    plan: ValidatedRunnerPlan,
    ledger: dict[str, Any],
    condition_results: list[dict[str, Any]],
    godot_runs: int,
    godot_version_probes: int,
    reused_count: int,
    reaudited_count: int,
    updates_launched: int,
    out_label: str,
) -> str:
    lines: list[str] = []
    lines.append(f"ET-2 Economy Test Lab 実行管理要約 ({TOOL_VERSION} / {RUNNER_OUTPUT_SCHEMA_VERSION})")
    lines.append(f"コマンド: {command} / 終了値: {exit_code} ({status_label})")
    lines.append(f"対象SHA: {plan.source_sha[:12]} / profile: {plan.profile} / 計画指紋: {plan.fingerprint[:12]}")
    b = ledger.get("budget", {})
    lines.append(
        f"今回起動: Godot={godot_runs} (版確認={godot_version_probes}) / 新規更新予約={updates_launched} "
        f"/ 再利用={reused_count} / 再検算={reaudited_count}"
    )
    lines.append(
        f"累計予算: runs={b.get('runs_reserved', 0)}/{plan.max_runs} "
        f"updates_reserved={b.get('updates_reserved', 0)}/{plan.max_updates} "
        f"updates_actual={b.get('updates_actual', 0)}"
    )
    lines.append("")
    lines.append("1. 条件別結果")
    for cr in condition_results:
        obs = cr.get("observed", {}) or {}
        lines.append(
            f"- {cr['condition_id']} ({cr['mode']}, seed={cr['seed']}): "
            f"action={cr['action']} status={cr['status']} "
            f"attempt={cr.get('attempt_id') or '-'} reason={cr.get('reason', '')}"
        )
        if obs.get("final_day") is not None or obs.get("final_digest"):
            lines.append(
                f"  観測: day={obs.get('final_day')} rng={obs.get('final_rng')} "
                f"digest={str(obs.get('final_digest') or '-')[:16]}... "
                f"queue={obs.get('observed_queue')}"
            )
        for chk in cr.get("checks", []):
            if chk["status"] in ("NG", "未実施"):
                lines.append(f"  [{chk['status']}] {chk['check_id']}: {chk['actual']}")
    lines.append("")
    lines.append("2. 制約・注記")
    lines.append("- 本要約は実行基盤の証跡であり、全経済保証(T1-T4)の代替ではありません。")
    lines.append("- 原本JSONL・ログは出力先の条件/試行別領域に保持され、Git非登録です。")
    lines.append("- 容量・時間監視は100ms間隔のため、打切り時に微小な超過が起こり得ます。")
    lines.append(f"- 出力先ラベル: {out_label} / 成果物: plan.json, ledger.json, checks.json, manifest.json, summary.txt")
    lines.append("- 再現: python3 -B -m tools.economy_test_lab plan/run/resume --plan tools/economy_test_lab/examples/infra_s4.json --out <専用外> --json")
    if len(lines) > 80:
        lines = lines[:78] + ["...（要約上限80行により省略。詳細は checks.json / manifest.json 参照）", lines[-1]]
    return "\n".join(lines) + "\n"


def _allocate_attempt_dir(out_dir: Path, cond_id: str, ledger: dict[str, Any]) -> tuple[str, str, Path]:
    existing_nums = [
        int(a.get("attempt_num", 0))
        for a in ledger.get("attempts", [])
        if a.get("condition_id") == cond_id
    ]
    next_num = max(existing_nums, default=0) + 1
    while True:
        attempt_id = f"attempt_{next_num:04d}"
        rel_dir = f"conditions/{cond_id}/attempts/{attempt_id}"
        abs_dir = out_dir / rel_dir
        if not abs_dir.exists():
            abs_dir.mkdir(parents=True, exist_ok=False)
            return attempt_id, rel_dir, abs_dir
        next_num += 1


def _open_readonly_reuse_source(
    reuse_from: Path,
    out_dir: Path,
    root: Path,
) -> tuple[dict[str, Any] | None, int | None, str | None]:
    """Validate and strictly read an external output dir without writing or locking it."""
    try:
        validate_runner_output_root(reuse_from, root)
    except OutputSafetyError as exc:
        return None, 2, f"参照元(--reuse-from)が安全条件を満たしません: {exc}"

    res_src = reuse_from.resolve()
    res_out = out_dir.resolve()
    if res_src == res_out:
        return None, 2, "--reuse-from には --out と別の既存出力先を指定してください。"
    try:
        res_src.relative_to(res_out)
        return None, 2, "--reuse-from を --out 配下に置くことはできません。"
    except ValueError:
        pass
    try:
        res_out.relative_to(res_src)
        return None, 2, "--out を --reuse-from 配下に置くことはできません。"
    except ValueError:
        pass

    if not reuse_from.exists() or not reuse_from.is_dir():
        return None, 3, f"参照元(--reuse-from)が存在しません: {_safe_out_label(reuse_from)}"

    src_ledger_file = reuse_from / "ledger.json"
    if not src_ledger_file.exists():
        return None, 3, "参照元(--reuse-from)に ledger.json が存在しません。証拠不完全のため保留しました。"
    try:
        src_ledger = load_ledger(src_ledger_file)
    except LedgerCorruptedError as exc:
        return None, 2, f"参照元(--reuse-from)の台帳が破損しています: {exc}"

    unrec, unrec_reason = has_unreconciled_evidence(reuse_from, src_ledger)
    if unrec:
        return None, 3, f"参照元(--reuse-from)の台帳と試行証跡が一致しません ({unrec_reason})。保留しました。"
    return src_ledger, None, None


def execute_runner_command(
    command: str,
    plan_path: Path,
    out_dir: Path,
    *,
    base_root: Path | None = None,
    plan_override: ValidatedRunnerPlan | None = None,
    reuse_from: Path | None = None,
    executor: Executor | None = None,
    godot_probe_fn: Callable[[], GodotInfo] | None = None,
    audit_def_version: str | None = None,
    audit_code_fp: str | None = None,
    run_external_5d_audit: bool = True,
    platform_system_override: str | None = None,
    platform_machine_override: str | None = None,
    poll_interval_seconds: float | None = None,
    kill_grace_seconds: float | None = None,
    export_commit_fn: Callable[[Path, str, Path], dict[str, Any]] | None = None,
    class_cache_fn: Callable[[Path, Path], dict[str, Any]] | None = None,
    skip_assert_check: bool = False,
) -> dict[str, Any]:
    """Execute ET-2 v2 command: plan / run / resume."""
    started = time.perf_counter()
    started_utc = utc_now()
    root = base_root if base_root is not None else repo_root()
    eff_audit_ver = audit_def_version if audit_def_version is not None else RUNNER_AUDIT_DEF_VERSION
    eff_sys = platform_system_override if platform_system_override is not None else platform.system()
    eff_mach = platform_machine_override if platform_machine_override is not None else platform.machine()

    exit_breakdown: dict[str, list[str]] = {"2": [], "1": [], "3": []}
    diagnostics: list[str] = []

    def _fail_early(code: int, msg: str) -> dict[str, Any]:
        exit_breakdown[str(code)].append(msg)
        diagnostics.append(msg)
        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "exit_code": code,
            "status": _status_label(code),
            "exit_breakdown": exit_breakdown,
            "godot_runs": 0,
            "godot_version_probes": 0,
            "new_updates_reserved": 0,
            "new_updates_actual": 0,
            "reused_conditions": 0,
            "reaudited_conditions": 0,
            "conditions": [],
            "errors": exit_breakdown["2"] + exit_breakdown["1"],
            "diagnostics": diagnostics,
            "output_label": _safe_out_label(out_dir),
        }

    # Check unsupported ET-1 operations on v2 plan
    if command in ("analyze", "compare", "export"):
        return _fail_early(2, f"実走用v2計画ではET-1専用コマンド '{command}' は実行できません（plan/run/resume を使用）")
    if command not in ("plan", "run", "resume"):
        return _fail_early(2, f"未知のET-2コマンドです: {command}")

    # Enforce assert enabled for run/resume (5d audit.read relies on Python assert)
    if command in ("run", "resume") and not skip_assert_check and not __debug__:
        return _fail_early(2, "Python assert が無効 (-O) のため ET-2 run/resume を拒否しました")

    # 1. Load & validate Plan v2
    if plan_override is not None:
        plan = plan_override
    else:
        try:
            plan = load_and_validate_runner_plan(plan_path)
        except PlanError as exc:
            return _fail_early(2, str(exc))

    try:
        adapter = get_adapter(plan.profile)
    except KeyError as exc:
        return _fail_early(2, str(exc))

    # 2. Validate isolated output root and read-only reuse_from BEFORE mkdir / lock acquisition
    try:
        validate_runner_output_root(out_dir, root)
    except OutputSafetyError as exc:
        return _fail_early(2, str(exc))

    reuse_from_label = _safe_out_label(reuse_from) if reuse_from is not None else None
    src_ledger: dict[str, Any] | None = None
    if reuse_from is not None:
        src_ledger, src_code, src_msg = _open_readonly_reuse_source(reuse_from, out_dir, root)
        if src_code is not None:
            return _fail_early(src_code, src_msg or "参照元(--reuse-from)の検証に失敗しました。")

    # 3. Acquire exclusive lock (never auto-removes stale locks)
    try:
        lock_cm = acquire_output_lock(out_dir)
        lock_cm.__enter__()
    except OutputSafetyError as exc:
        return _fail_early(2, str(exc))

    try:
        plan_file = out_dir / "plan.json"
        ledger_file = out_dir / "ledger.json"
        out_label = _safe_out_label(out_dir)
        plan_dict = plan.to_dict()
        class_cache_sha = _class_cache_fingerprint_only(root)

        if command == "plan":
            # Never overwrite an existing different plan!
            if plan_file.exists():
                try:
                    existing_plan = read_strict_json_file(plan_file)
                except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
                    return _fail_early(2, "既存 plan.json が破損しているため上書きせず停止しました")
                if isinstance(existing_plan, dict) and existing_plan.get("plan_fingerprint") != plan.fingerprint:
                    return _fail_early(2, "既存の確定計画と異なる計画が指定されました（上書き禁止。別の出力先を使用してください）")

            local_commit_ok = check_local_commit_exists(root, plan.source_sha)
            if not local_commit_ok:
                exit_breakdown["3"].append(f"対象コミット {plan.source_sha} がローカルに未取得です（暗黙fetchなし）")
                diagnostics.append(exit_breakdown["3"][-1])

            existing_ledger: dict[str, Any] | None = None
            if ledger_file.exists():
                try:
                    existing_ledger = load_ledger(ledger_file)
                except LedgerCorruptedError as exc:
                    return _fail_early(2, str(exc))
                if existing_ledger["plan_fingerprint"] != plan.fingerprint:
                    return _fail_early(
                        2,
                        "既存 ledger.json の計画指紋と異なる計画が指定されました（上書き禁止。別の出力先を使用してください）。",
                    )
                unrec, unrec_reason = has_unreconciled_evidence(out_dir, existing_ledger)
                if unrec:
                    return _fail_early(
                        3,
                        f"台帳と既存試行証跡が一致しません ({unrec_reason})。古い台帳への巻き戻し等で残予算不明のため保留しました（既存証跡保持・plan非変更）。",
                    )
            elif has_existing_run_evidence(out_dir):
                return _fail_early(
                    3,
                    "台帳(ledger.json)が欠落していますが既存試行証跡が存在します。残予算不明のため保留しました（再planでも予算は復活しません）。",
                )

            cond_plans: list[dict[str, Any]] = []
            max_new_runs = 0
            max_new_updates = 0
            for cond in plan.conditions:
                reuse_status = "none"
                if existing_ledger is not None:
                    _, rc_hit, reason = _find_verified_matching_attempt(
                        out_dir,
                        existing_ledger,
                        plan=plan,
                        cond=cond,
                        adapter=adapter,
                        platform_system=eff_sys,
                        platform_machine=eff_mach,
                        class_cache_sha256=class_cache_sha,
                    )
                    if rc_hit is not None:
                        reuse_status = f"reusable_run ({reason})"
                if reuse_status == "none" and src_ledger is not None and reuse_from is not None:
                    _, ext_rc_hit, ext_reason = _find_verified_matching_attempt(
                        reuse_from,
                        src_ledger,
                        plan=plan,
                        cond=cond,
                        adapter=adapter,
                        platform_system=eff_sys,
                        platform_machine=eff_mach,
                        class_cache_sha256=class_cache_sha,
                    )
                    if ext_rc_hit is not None:
                        reuse_status = f"reusable_external ({ext_reason})"
                if reuse_status == "none":
                    max_new_runs += 1
                    max_new_updates += cond.updates
                cond_plans.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "initial_day": cond.initial_day,
                    "updates": cond.updates,
                    "existing_candidate": reuse_status,
                    "estimated_raw_bytes": S4_ESTIMATED_RAW_BYTES,
                    "engine_check": "pending_before_run (planではGodot未起動)",
                })

            runs_already = existing_ledger["budget"]["runs_reserved"] if existing_ledger is not None else 0
            upd_already = existing_ledger["budget"]["updates_reserved"] if existing_ledger is not None else 0
            rem_runs = max(0, plan.max_runs - runs_already)
            rem_updates = max(0, plan.max_updates - upd_already)

            if not plan_file.exists():
                write_atomic_json(plan_file, {
                    "output_schema_version": RUNNER_OUTPUT_SCHEMA_VERSION,
                    "tool": TOOL_NAME,
                    "tool_version": TOOL_VERSION,
                    "created_utc": started_utc,
                    "plan_fingerprint": plan.fingerprint,
                    "plan": plan_dict,
                    "source_commit_local_available": local_commit_ok,
                    "godot_check_status": "未確認（planではGodot起動・importなし）",
                    "estimated_raw_bytes_per_condition": S4_ESTIMATED_RAW_BYTES,
                    "reuse_from_label": reuse_from_label,
                    "conditions_preview": cond_plans,
                })

            exit_code = _resolve_exit_code(exit_breakdown)
            return {
                "tool": TOOL_NAME,
                "tool_version": TOOL_VERSION,
                "command": "plan",
                "exit_code": exit_code,
                "status": _status_label(exit_code),
                "exit_breakdown": exit_breakdown,
                "plan_fingerprint": plan.fingerprint,
                "source_sha": plan.source_sha,
                "source_commit_local_available": local_commit_ok,
                "godot_runs": 0,
                "godot_version_probes": 0,
                "new_updates_reserved": 0,
                "new_updates_actual": 0,
                "max_additional_runs": min(max_new_runs, rem_runs),
                "max_additional_updates": min(max_new_updates, rem_updates),
                "estimated_raw_bytes": S4_ESTIMATED_RAW_BYTES * len(plan.conditions),
                "reused_conditions": 0,
                "reaudited_conditions": 0,
                "reuse_from_label": reuse_from_label,
                "conditions": cond_plans,
                "output_label": out_label,
                "diagnostics": diagnostics,
                "errors": exit_breakdown["2"] + exit_breakdown["1"],
                "elapsed_ms": round((time.perf_counter() - started) * 1000.0, 2),
            }

        # --- run / resume ---
        if not plan_file.exists():
            return _fail_early(3, "確定済みの plan.json がありません。先に plan コマンドを実行してください。")
        try:
            saved_plan = read_strict_json_file(plan_file)
        except (OSError, UnicodeDecodeError, json.JSONDecodeError, ValueError):
            return _fail_early(2, "plan.json が破損しています。再計画してください。")
        if not isinstance(saved_plan, dict) or saved_plan.get("plan_fingerprint") != plan.fingerprint:
            return _fail_early(3, "確定計画(plan.json)と現在の計画が一致しません。再計画してください。")

        if command == "resume":
            if not ledger_file.exists():
                return _fail_early(3, "resume に必要な ledger.json が存在しません。残予算不明のため保留しました。")
            try:
                ledger = load_ledger(ledger_file)
            except LedgerCorruptedError as exc:
                return _fail_early(2, str(exc))
            if ledger.get("plan_fingerprint") != plan.fingerprint:
                return _fail_early(3, "ledger.json の計画指紋が現在の計画と一致しません。再計画してください。")
            unrec, unrec_reason = has_unreconciled_evidence(out_dir, ledger)
            if unrec:
                return _fail_early(
                    3,
                    f"台帳と既存試行証跡が一致しません ({unrec_reason})。古い台帳への巻き戻し等で残予算不明のため新規起動・版確認を保留しました。",
                )
        else:
            if ledger_file.exists():
                try:
                    ledger = load_ledger(ledger_file)
                except LedgerCorruptedError as exc:
                    return _fail_early(2, str(exc))
                if ledger.get("plan_fingerprint") != plan.fingerprint:
                    return _fail_early(3, "ledger.json の計画指紋が現在の計画と一致しません。再計画してください。")
                unrec, unrec_reason = has_unreconciled_evidence(out_dir, ledger)
                if unrec:
                    return _fail_early(
                        3,
                        f"台帳と既存試行証跡が一致しません ({unrec_reason})。古い台帳への巻き戻し等で残予算不明のため新規起動・版確認を保留しました。",
                    )
            elif has_existing_run_evidence(out_dir):
                return _fail_early(
                    3,
                    "台帳(ledger.json)が欠落していますが既存試行証跡が存在します。残予算不明のため新規起動・版確認を保留しました。",
                )
            else:
                ledger = empty_ledger(plan.fingerprint, plan.source_sha)
                save_ledger(ledger_file, ledger)

        # Track per-invocation counts
        godot_runs = 0
        godot_version_probes = 0
        reused_count = 0
        reaudited_count = 0
        updates_launched = 0
        updates_actual_new = 0
        condition_results: list[dict[str, Any]] = []
        all_checks: list[dict[str, Any]] = []
        probed_godot: GodotInfo | None = None
        eff_executor: Executor = executor if executor is not None else SubprocessExecutor()
        eff_export = export_commit_fn if export_commit_fn is not None else export_commit_to_isolated_dir
        eff_cache_prep = class_cache_fn if class_cache_fn is not None else prepare_isolated_class_cache

        explicit_godot_bin = os.environ.get("GODOT_BIN", "").strip() or None

        for cond in plan.conditions:
            # 1) Check if an already-verified attempt exists (ZERO Godot invocations, not even --version!)
            matched_att, matched_rc, match_reason = _find_verified_matching_attempt(
                out_dir,
                ledger,
                plan=plan,
                cond=cond,
                adapter=adapter,
                platform_system=eff_sys,
                platform_machine=eff_mach,
                class_cache_sha256=class_cache_sha,
                explicit_godot_bin=explicit_godot_bin,
            )

            if matched_att is not None and matched_rc is not None:
                attempt_dir = out_dir / matched_att["attempt_rel_dir"]
                jsonl_path = attempt_dir / matched_rc["jsonl_file"]
                log_path = attempt_dir / matched_rc["log_file"]
                a_key = compute_audit_key(
                    execution_key=matched_att["execution_key"],
                    jsonl_sha256=matched_rc["jsonl_sha256"],
                    log_sha256=matched_rc["log_sha256"],
                    exec_exit_code=matched_rc["exit_code"],
                    terminated_reason=matched_rc["terminated_reason"],
                    audit_def_version=eff_audit_ver,
                    audit_code_fp=audit_code_fp,
                )
                ac, ac_reason = verify_audit_complete(
                    attempt_dir,
                    a_key,
                    expected_exec_key=matched_att["execution_key"],
                    expected_audit_def_version=eff_audit_ver,
                    expected_file_sha256=matched_att.get("audit_complete_sha256"),
                    required_check_ids=getattr(adapter, "required_check_ids", ()),
                    require_external_audit_ok=run_external_5d_audit,
                )
                if ac is not None:
                    reused_count += 1
                    st = ac["status"]
                    if st == "NG":
                        exit_breakdown["1"].append(f"{cond.id}: existing audit NG preserved")
                    chks = list(ac.get("checks", []))
                    all_checks.extend(chks)
                    condition_results.append({
                        "condition_id": cond.id,
                        "mode": cond.mode,
                        "seed": cond.seed,
                        "action": "reused",
                        "status": st,
                        "attempt_id": matched_att["attempt_id"],
                        "reason": f"verified_hit ({match_reason}, {ac_reason})",
                        "execution_key": matched_att["execution_key"],
                        "audit_key": a_key,
                        "observed": ac.get("observed", {}),
                        "checks": chks,
                        "attempt_rel_dir": matched_att["attempt_rel_dir"],
                    })
                    continue

                # Run complete evidence exists & raw intact, but audit missing/corrupted/version changed -> RE-AUDIT ONLY (0 Godot runs!)
                reaudited_count += 1
                temp_proj: Path | None = None
                try:
                    if run_external_5d_audit:
                        temp_proj = attempt_dir / "_reaudit_project"
                        if temp_proj.exists():
                            cleanup_dir_safely(temp_proj, attempt_dir)
                        eff_export(root, plan.source_sha, temp_proj)
                    audit_res = adapter.audit_attempt(
                        attempt_dir=attempt_dir,
                        condition=cond,
                        jsonl_path=jsonl_path,
                        log_path=log_path,
                        exec_exit_code=matched_rc["exit_code"],
                        terminated_reason=matched_rc["terminated_reason"],
                        expected_godot_version=matched_rc.get("engine_version", RUNNER_EXPECTED_GODOT_VERSION),
                        project_dir=temp_proj,
                        run_external_5d_audit=run_external_5d_audit,
                    )
                except SourceMissingError as exc:
                    exit_breakdown["3"].append(str(exc))
                    diagnostics.append(str(exc))
                    condition_results.append({
                        "condition_id": cond.id,
                        "mode": cond.mode,
                        "seed": cond.seed,
                        "action": "reaudit_held",
                        "status": "未実施",
                        "attempt_id": matched_att["attempt_id"],
                        "reason": str(exc),
                        "observed": {},
                        "checks": [],
                    })
                    continue
                finally:
                    if temp_proj is not None:
                        cleanup_dir_safely(temp_proj, attempt_dir)

                audit_status = "NG" if audit_res["has_ng"] else ("未実施" if audit_res["has_incomplete"] else "OK")
                if audit_status == "NG":
                    exit_breakdown["1"].append(f"{cond.id}: re-audit NG")
                elif audit_status == "未実施":
                    exit_breakdown["3"].append(f"{cond.id}: re-audit incomplete")
                ac_path = attempt_dir / "audit_complete.json"
                ac_doc = {
                    "schema": "et2-audit-complete-v1",
                    "audit_key": a_key,
                    "execution_key": matched_att["execution_key"],
                    "audit_def_version": eff_audit_ver,
                    "status": audit_status,
                    "finished_utc": utc_now(),
                    "observed": audit_res["observed"],
                    "checks": audit_res["checks"],
                }
                write_atomic_json(ac_path, ac_doc)
                ac_sha = file_sha256(ac_path)
                matched_att["state"] = "audit_ok" if audit_status == "OK" else ("audit_ng" if audit_status == "NG" else "incomplete")
                matched_att["audit_key"] = a_key
                matched_att["audit_status"] = audit_status
                matched_att["audit_complete_sha256"] = ac_sha
                ledger["conditions"][cond.id] = {
                    "latest_attempt_id": matched_att["attempt_id"],
                    "status": audit_status,
                    "execution_key": matched_att["execution_key"],
                    "audit_key": a_key,
                    "audit_complete_sha256": ac_sha,
                }
                save_ledger(ledger_file, ledger)
                all_checks.extend(audit_res["checks"])
                condition_results.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "action": "reaudited",
                    "status": audit_status,
                    "attempt_id": matched_att["attempt_id"],
                    "reason": f"run_reused_audit_recomputed ({ac_reason})",
                    "execution_key": matched_att["execution_key"],
                    "audit_key": a_key,
                    "observed": audit_res["observed"],
                    "checks": audit_res["checks"],
                    "attempt_rel_dir": matched_att["attempt_rel_dir"],
                })
                continue

            # 1b) If no local attempt matched, check read-only --reuse-from source (NEVER writes to reuse_from)
            if matched_att is None and src_ledger is not None and reuse_from is not None:
                ext_att, ext_rc, ext_reason = _find_verified_matching_attempt(
                    reuse_from,
                    src_ledger,
                    plan=plan,
                    cond=cond,
                    adapter=adapter,
                    platform_system=eff_sys,
                    platform_machine=eff_mach,
                    class_cache_sha256=class_cache_sha,
                    explicit_godot_bin=explicit_godot_bin,
                )
                if ext_att is not None and ext_rc is not None:
                    ext_attempt_dir = reuse_from / ext_att["attempt_rel_dir"]
                    ext_jsonl_path = ext_attempt_dir / ext_rc["jsonl_file"]
                    ext_log_path = ext_attempt_dir / ext_rc["log_file"]
                    ext_a_key = compute_audit_key(
                        execution_key=ext_att["execution_key"],
                        jsonl_sha256=ext_rc["jsonl_sha256"],
                        log_sha256=ext_rc["log_sha256"],
                        exec_exit_code=ext_rc["exit_code"],
                        terminated_reason=ext_rc["terminated_reason"],
                        audit_def_version=eff_audit_ver,
                        audit_code_fp=audit_code_fp,
                    )
                    ext_ac, ext_ac_reason = verify_audit_complete(
                        ext_attempt_dir,
                        ext_a_key,
                        expected_exec_key=ext_att["execution_key"],
                        expected_audit_def_version=eff_audit_ver,
                        expected_file_sha256=ext_att.get("audit_complete_sha256"),
                        required_check_ids=getattr(adapter, "required_check_ids", ()),
                        require_external_audit_ok=run_external_5d_audit,
                    )
                    if ext_ac is not None:
                        reused_count += 1
                        st = ext_ac["status"]
                        if st == "NG":
                            exit_breakdown["1"].append(f"{cond.id}: existing external audit NG preserved")
                        chks = list(ext_ac.get("checks", []))
                        all_checks.extend(chks)
                        ledger["conditions"][cond.id] = {
                            "latest_attempt_id": ext_att["attempt_id"],
                            "status": st,
                            "execution_key": ext_att["execution_key"],
                            "audit_key": ext_a_key,
                            "audit_complete_sha256": ext_att.get("audit_complete_sha256"),
                            "reused_from_external": True,
                            "source_output_label": reuse_from_label,
                            "source_attempt_rel_dir": ext_att["attempt_rel_dir"],
                        }
                        save_ledger(ledger_file, ledger)
                        condition_results.append({
                            "condition_id": cond.id,
                            "mode": cond.mode,
                            "seed": cond.seed,
                            "action": "reused",
                            "status": st,
                            "attempt_id": ext_att["attempt_id"],
                            "reason": f"verified_external_hit ({ext_reason}, {ext_ac_reason})",
                            "execution_key": ext_att["execution_key"],
                            "audit_key": ext_a_key,
                            "observed": ext_ac.get("observed", {}),
                            "checks": chks,
                            "attempt_rel_dir": ext_att["attempt_rel_dir"],
                            "reuse_source_label": reuse_from_label,
                        })
                        continue

                    # Read-only re-audit using reuse_from raw files (temp export lives inside out_dir, never reuse_from)
                    reaudited_count += 1
                    temp_proj = None
                    try:
                        if run_external_5d_audit:
                            temp_proj = out_dir / "_reaudit_project"
                            if temp_proj.exists():
                                cleanup_dir_safely(temp_proj, out_dir)
                            eff_export(root, plan.source_sha, temp_proj)
                        audit_res = adapter.audit_attempt(
                            attempt_dir=ext_attempt_dir,
                            condition=cond,
                            jsonl_path=ext_jsonl_path,
                            log_path=ext_log_path,
                            exec_exit_code=ext_rc["exit_code"],
                            terminated_reason=ext_rc["terminated_reason"],
                            expected_godot_version=ext_rc.get("engine_version", RUNNER_EXPECTED_GODOT_VERSION),
                            project_dir=temp_proj,
                            run_external_5d_audit=run_external_5d_audit,
                        )
                    except SourceMissingError as exc:
                        exit_breakdown["3"].append(str(exc))
                        diagnostics.append(str(exc))
                        condition_results.append({
                            "condition_id": cond.id,
                            "mode": cond.mode,
                            "seed": cond.seed,
                            "action": "reaudit_held",
                            "status": "未実施",
                            "attempt_id": ext_att["attempt_id"],
                            "reason": str(exc),
                            "observed": {},
                            "checks": [],
                            "reuse_source_label": reuse_from_label,
                        })
                        continue
                    finally:
                        if temp_proj is not None:
                            cleanup_dir_safely(temp_proj, out_dir)

                    audit_status = "NG" if audit_res["has_ng"] else ("未実施" if audit_res["has_incomplete"] else "OK")
                    if audit_status == "NG":
                        exit_breakdown["1"].append(f"{cond.id}: external re-audit NG")
                    elif audit_status == "未実施":
                        exit_breakdown["3"].append(f"{cond.id}: external re-audit incomplete")
                    ledger["conditions"][cond.id] = {
                        "latest_attempt_id": ext_att["attempt_id"],
                        "status": audit_status,
                        "execution_key": ext_att["execution_key"],
                        "audit_key": ext_a_key,
                        "audit_complete_sha256": None,
                        "reused_from_external": True,
                        "reaudited_from_external": True,
                        "source_output_label": reuse_from_label,
                        "source_attempt_rel_dir": ext_att["attempt_rel_dir"],
                    }
                    save_ledger(ledger_file, ledger)
                    all_checks.extend(audit_res["checks"])
                    condition_results.append({
                        "condition_id": cond.id,
                        "mode": cond.mode,
                        "seed": cond.seed,
                        "action": "reaudited",
                        "status": audit_status,
                        "attempt_id": ext_att["attempt_id"],
                        "reason": f"external_run_reused_audit_recomputed ({ext_ac_reason})",
                        "execution_key": ext_att["execution_key"],
                        "audit_key": ext_a_key,
                        "observed": audit_res["observed"],
                        "checks": audit_res["checks"],
                        "attempt_rel_dir": ext_att["attempt_rel_dir"],
                        "reuse_source_label": reuse_from_label,
                    })
                    continue

                if ext_att is not None and ext_rc is None:
                    diagnostics.append(f"{cond.id}: external reuse candidate rejected ({ext_reason})")

            # 2) If previous attempt for this condition had a completed audit NG, do NOT silently re-run and erase it
            prev_cond_state = ledger.get("conditions", {}).get(cond.id, {})
            src_prev_cond_state = (src_ledger.get("conditions", {}).get(cond.id, {}) if src_ledger is not None else {})
            if prev_cond_state.get("status") == "NG" and matched_att is None:
                exit_breakdown["1"].append(f"{cond.id}: previous attempt audit NG preserved (no auto-rerun)")
                condition_results.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "action": "held_previous_ng",
                    "status": "NG",
                    "attempt_id": prev_cond_state.get("latest_attempt_id"),
                    "reason": "previous_audit_ng_preserved",
                    "observed": {},
                    "checks": [],
                })
                continue
            if src_prev_cond_state.get("status") == "NG" and matched_att is None:
                exit_breakdown["1"].append(f"{cond.id}: previous external attempt audit NG preserved (no auto-rerun)")
                condition_results.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "action": "held_previous_ng",
                    "status": "NG",
                    "attempt_id": src_prev_cond_state.get("latest_attempt_id"),
                    "reason": "previous_external_audit_ng_preserved",
                    "observed": {},
                    "checks": [],
                    "reuse_source_label": reuse_from_label,
                })
                continue

            # 3) Need a new execution -> check budget BEFORE launching Godot or probing!
            b = ledger["budget"]
            runs_used = b["runs_reserved"]
            upd_used = b["updates_reserved"]
            if runs_used + 1 > plan.max_runs or upd_used + cond.updates > plan.max_updates:
                reason = (
                    f"budget_exceeded: runs {runs_used}+1>{plan.max_runs} or updates {upd_used}+{cond.updates}>{plan.max_updates}"
                )
                if cond.id not in ledger["conditions"]:
                    ledger["conditions"][cond.id] = {
                        "latest_attempt_id": None,
                        "status": "held_budget",
                        "execution_key": None,
                        "audit_key": None,
                        "audit_complete_sha256": None,
                        "no_launch_hold": True,
                    }
                    save_ledger(ledger_file, ledger)
                exit_breakdown["3"].append(f"{cond.id}: {reason}")
                diagnostics.append(f"{cond.id}: {reason}")
                condition_results.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "action": "held_budget",
                    "status": "未実施",
                    "attempt_id": None,
                    "reason": reason,
                    "observed": {},
                    "checks": [],
                })
                continue

            # 4) Probe Godot 4.3 (only now, when we truly need to launch!)
            if probed_godot is None:
                try:
                    godot_version_probes += 1
                    if godot_probe_fn is not None:
                        probed_godot = godot_probe_fn()
                    else:
                        probed_godot = probe_godot43(
                            root,
                            godot_bin_override=explicit_godot_bin,
                            system_override=platform_system_override,
                            machine_override=platform_machine_override,
                        )
                except GodotProbeError as exc:
                    return _fail_early(2, str(exc))

            # 5) Check local target commit exists (no implicit fetch)
            if export_commit_fn is None and not check_local_commit_exists(root, plan.source_sha):
                msg = f"対象コミット {plan.source_sha} がローカルGitに未取得です（暗黙fetchなし）。"
                exit_breakdown["3"].append(msg)
                diagnostics.append(msg)
                condition_results.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "action": "held_source_missing",
                    "status": "未実施",
                    "attempt_id": None,
                    "reason": msg,
                    "observed": {},
                    "checks": [],
                })
                continue

            # 6) Compute execution key & allocate isolated attempt directory
            exec_key = compute_execution_key(
                profile=plan.profile,
                source_sha=plan.source_sha,
                condition=cond,
                adapter_id=adapter.adapter_id,
                runner_script=adapter.runner_script,
                argv_template=adapter.argv_template(cond),
                observation_schema=adapter.observation_schema,
                engine_version=probed_godot.version,
                engine_binary_sha256=probed_godot.binary_sha256,
                platform_system=probed_godot.platform_system,
                platform_machine=probed_godot.platform_machine,
                class_cache_sha256=class_cache_sha,
            )
            attempt_id, attempt_rel_dir, attempt_dir = _allocate_attempt_dir(out_dir, cond.id, ledger)
            project_dir = attempt_dir / "project"
            jsonl_path = attempt_dir / f"{cond.id}.jsonl"
            log_path = attempt_dir / f"{cond.id}.log"

            # 7) Export commit & prepare class cache BEFORE reserving/running?
            #    Wait: export errors shouldn't burn Godot run budget!
            try:
                export_info = eff_export(root, plan.source_sha, project_dir)
                cache_info = eff_cache_prep(root, project_dir)
            except SourceMissingError as exc:
                cleanup_dir_safely(project_dir, attempt_dir)
                try:
                    attempt_dir.rmdir()
                except OSError:
                    pass
                exit_breakdown["3"].append(str(exc))
                diagnostics.append(str(exc))
                continue
            except Exception as exc:
                cleanup_dir_safely(project_dir, attempt_dir)
                try:
                    attempt_dir.rmdir()
                except OSError:
                    pass
                exit_breakdown["2"].append(f"隔離展開に失敗しました: {exc}")
                diagnostics.append(str(exc))
                continue

            # 8) Reserve budget atomically in ledger BEFORE launching subprocess!
            iso_env, _xdg_dirs = make_isolated_xdg_env(attempt_dir)
            argv = adapter.build_argv(probed_godot.path, jsonl_path, cond)
            b["runs_reserved"] = int(b.get("runs_reserved", 0)) + 1
            b["updates_reserved"] = int(b.get("updates_reserved", 0)) + cond.updates
            updates_launched += cond.updates

            att_record: dict[str, Any] = {
                "attempt_id": attempt_id,
                "attempt_num": int(attempt_id.split("_")[1]),
                "attempt_rel_dir": attempt_rel_dir,
                "condition_id": cond.id,
                "mode": cond.mode,
                "seed": cond.seed,
                "initial_day": cond.initial_day,
                "updates_requested": cond.updates,
                "updates_actual": None,
                "state": "running",
                "started_utc": utc_now(),
                "finished_utc": None,
                "pid": None,
                "execution_key": exec_key,
                "audit_key": None,
                "audit_status": None,
                "engine_version": probed_godot.version,
                "engine_binary_sha256": probed_godot.binary_sha256,
                "engine_binary_path_local": probed_godot.path,
                "class_cache": cache_info,
                "export_info": export_info,
            }
            ledger["attempts"].append(att_record)
            ledger["conditions"][cond.id] = {
                "latest_attempt_id": attempt_id,
                "status": "running",
                "execution_key": exec_key,
                "audit_key": None,
            }
            save_ledger(ledger_file, ledger)

            def _record_pid(pid: int) -> None:
                att_record["pid"] = pid
                save_ledger(ledger_file, ledger)

            # 9) Launch subprocess cleanly inside isolated cwd & XDG env
            req = ExecutionRequest(
                argv=argv,
                cwd=project_dir,
                env=iso_env,
                log_path=log_path,
                monitored_files=(jsonl_path, log_path),
                timeout_seconds=float(plan.timeout_seconds),
                max_output_bytes=int(plan.max_output_bytes),
                poll_interval_seconds=poll_interval_seconds if poll_interval_seconds is not None else 0.1,
                kill_grace_seconds=kill_grace_seconds if kill_grace_seconds is not None else 2.0,
            )

            try:
                godot_runs += 1
                b["runs_launched"] = int(b.get("runs_launched", 0)) + 1
                save_ledger(ledger_file, ledger)

                exec_res = eff_executor.run(req, on_start=_record_pid)
                att_record["finished_utc"] = utc_now()
                att_record["exit_code"] = exec_res.exit_code
                att_record["terminated_reason"] = exec_res.terminated_reason
                att_record["elapsed_seconds"] = exec_res.elapsed_seconds
                att_record["output_bytes"] = exec_res.output_bytes

                if exec_res.terminated_reason == "launch_error":
                    att_record["state"] = "launch_error"
                    ledger["conditions"][cond.id]["status"] = "launch_error"
                    save_ledger(ledger_file, ledger)
                    exit_breakdown["2"].append(f"{cond.id}: {exec_res.error_message}")
                    diagnostics.append(f"{cond.id}: {exec_res.error_message}")
                    condition_results.append({
                        "condition_id": cond.id,
                        "mode": cond.mode,
                        "seed": cond.seed,
                        "action": "launched",
                        "status": "LAUNCH_ERROR",
                        "attempt_id": attempt_id,
                        "reason": exec_res.error_message,
                        "observed": {},
                        "checks": [],
                        "attempt_rel_dir": attempt_rel_dir,
                    })
                    continue

                if exec_res.terminated_reason == "completed" and exec_res.exit_code == 0 and jsonl_path.is_file() and log_path.is_file():
                    jsonl_sha = file_sha256(jsonl_path)
                    log_sha = file_sha256(log_path)
                    rc_doc = {
                        "schema": "et2-run-complete-v1",
                        "execution_key": exec_key,
                        "source_sha": plan.source_sha,
                        "condition": cond.to_dict(),
                        "engine": probed_godot.to_sanitized_dict(),
                        "engine_version": probed_godot.version,
                        "engine_binary_sha256": probed_godot.binary_sha256,
                        "argv_template": list(adapter.argv_template(cond)),
                        "exit_code": exec_res.exit_code,
                        "terminated_reason": exec_res.terminated_reason,
                        "elapsed_seconds": exec_res.elapsed_seconds,
                        "output_bytes": exec_res.output_bytes,
                        "jsonl_file": jsonl_path.name,
                        "jsonl_sha256": jsonl_sha,
                        "log_file": log_path.name,
                        "log_sha256": log_sha,
                        "class_cache": cache_info,
                        "started_utc": att_record["started_utc"],
                        "finished_utc": att_record["finished_utc"],
                    }
                    write_atomic_json(attempt_dir / "run_complete.json", rc_doc)
                    att_record["state"] = "run_completed"
                    save_ledger(ledger_file, ledger)
                else:
                    jsonl_sha = file_sha256(jsonl_path) if jsonl_path.is_file() else ""
                    log_sha = file_sha256(log_path) if log_path.is_file() else ""

                # 10) Audit phase (separate from execution!)
                audit_res = adapter.audit_attempt(
                    attempt_dir=attempt_dir,
                    condition=cond,
                    jsonl_path=jsonl_path,
                    log_path=log_path,
                    exec_exit_code=exec_res.exit_code,
                    terminated_reason=exec_res.terminated_reason,
                    expected_godot_version=probed_godot.version,
                    project_dir=project_dir,
                    run_external_5d_audit=run_external_5d_audit,
                )
                upd_act = audit_res["observed"].get("updates_actual")
                if isinstance(upd_act, int):
                    att_record["updates_actual"] = upd_act
                    b["updates_actual"] = int(b.get("updates_actual", 0)) + upd_act
                    updates_actual_new += upd_act

                a_key = compute_audit_key(
                    execution_key=exec_key,
                    jsonl_sha256=jsonl_sha,
                    log_sha256=log_sha,
                    exec_exit_code=exec_res.exit_code,
                    terminated_reason=exec_res.terminated_reason,
                    audit_def_version=eff_audit_ver,
                    audit_code_fp=audit_code_fp,
                )
                if exec_res.terminated_reason in ("timeout", "output_limit", "interrupted"):
                    audit_status = "未実施"
                    att_record["state"] = f"incomplete_{exec_res.terminated_reason}"
                    exit_breakdown["3"].append(f"{cond.id}: {exec_res.error_message}")
                    diagnostics.append(f"{cond.id}: {exec_res.error_message}")
                elif audit_res["has_ng"]:
                    audit_status = "NG"
                    att_record["state"] = "audit_ng"
                    exit_breakdown["1"].append(f"{cond.id}: audit NG")
                else:
                    audit_status = "OK"
                    att_record["state"] = "audit_ok"

                att_record["audit_key"] = a_key
                att_record["audit_status"] = audit_status
                ac_sha: str | None = None
                if att_record["state"] in ("audit_ok", "audit_ng"):
                    ac_path = attempt_dir / "audit_complete.json"
                    write_atomic_json(ac_path, {
                        "schema": "et2-audit-complete-v1",
                        "audit_key": a_key,
                        "execution_key": exec_key,
                        "audit_def_version": eff_audit_ver,
                        "status": audit_status,
                        "finished_utc": utc_now(),
                        "observed": audit_res["observed"],
                        "checks": audit_res["checks"],
                    })
                    ac_sha = file_sha256(ac_path)
                    att_record["audit_complete_sha256"] = ac_sha
                ledger["conditions"][cond.id] = {
                    "latest_attempt_id": attempt_id,
                    "status": audit_status,
                    "execution_key": exec_key,
                    "audit_key": a_key,
                    "audit_complete_sha256": ac_sha,
                }
                save_ledger(ledger_file, ledger)
                all_checks.extend(audit_res["checks"])
                condition_results.append({
                    "condition_id": cond.id,
                    "mode": cond.mode,
                    "seed": cond.seed,
                    "action": "launched",
                    "status": audit_status,
                    "attempt_id": attempt_id,
                    "reason": exec_res.terminated_reason,
                    "execution_key": exec_key,
                    "audit_key": a_key,
                    "elapsed_seconds": exec_res.elapsed_seconds,
                    "output_bytes": exec_res.output_bytes,
                    "observed": audit_res["observed"],
                    "checks": audit_res["checks"],
                    "attempt_rel_dir": attempt_rel_dir,
                })
            finally:
                # Always remove exported project copy after run+audit to conserve disk
                cleanup_dir_safely(project_dir, attempt_dir)

        exit_code = _resolve_exit_code(exit_breakdown)
        status_label = _status_label(exit_code)
        elapsed_ms = round((time.perf_counter() - started) * 1000.0, 2)

        write_atomic_json(out_dir / "checks.json", {
            "output_schema_version": RUNNER_OUTPUT_SCHEMA_VERSION,
            "command": command,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "source_sha": plan.source_sha,
            "plan_fingerprint": plan.fingerprint,
            "checks": all_checks,
        })

        summary_text = _render_et2_summary(
            command=command,
            exit_code=exit_code,
            status_label=status_label,
            plan=plan,
            ledger=ledger,
            condition_results=condition_results,
            godot_runs=godot_runs,
            godot_version_probes=godot_version_probes,
            reused_count=reused_count,
            reaudited_count=reaudited_count,
            updates_launched=updates_launched,
            out_label=out_label,
        )
        tmp_sum = out_dir / f".tmp_{os.getpid()}_summary.txt"
        tmp_sum.write_bytes(summary_text.encode("utf-8"))
        os.replace(tmp_sum, out_dir / "summary.txt")

        # Sanitized manifest (strip absolute local binary paths)
        sanitized_attempts = []
        for a in ledger.get("attempts", []):
            sa = {k: v for k, v in a.items() if k != "engine_binary_path_local"}
            sanitized_attempts.append(sa)

        manifest = {
            "output_schema_version": RUNNER_OUTPUT_SCHEMA_VERSION,
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "source_sha": plan.source_sha,
            "plan_fingerprint": plan.fingerprint,
            "audit_def_version": eff_audit_ver,
            "godot_runs": godot_runs,
            "godot_version_probes": godot_version_probes,
            "new_updates_reserved": updates_launched,
            "new_updates_actual": updates_actual_new,
            "reused_conditions": reused_count,
            "reaudited_conditions": reaudited_count,
            "budget": ledger["budget"],
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "started_utc": started_utc,
            "finished_utc": utc_now(),
            "elapsed_ms": elapsed_ms,
            "output_label": out_label,
            "reuse_from_label": reuse_from_label,
            "conditions": condition_results,
            "attempts": sanitized_attempts,
        }
        write_atomic_json(out_dir / "manifest.json", manifest)

        return {
            "tool": TOOL_NAME,
            "tool_version": TOOL_VERSION,
            "command": command,
            "exit_code": exit_code,
            "status": status_label,
            "exit_breakdown": exit_breakdown,
            "plan_fingerprint": plan.fingerprint,
            "source_sha": plan.source_sha,
            "godot_runs": godot_runs,
            "godot_version_probes": godot_version_probes,
            "new_updates_reserved": updates_launched,
            "new_updates_actual": updates_actual_new,
            "reused_conditions": reused_count,
            "reaudited_conditions": reaudited_count,
            "budget": ledger["budget"],
            "output_label": out_label,
            "reuse_from_label": reuse_from_label,
            "elapsed_ms": elapsed_ms,
            "conditions": [
                {
                    "condition_id": cr["condition_id"],
                    "action": cr["action"],
                    "status": cr["status"],
                    "attempt_id": cr.get("attempt_id"),
                    "reason": cr.get("reason", ""),
                    "attempt_rel_dir": cr.get("attempt_rel_dir"),
                    "observed": cr.get("observed", {}),
                }
                for cr in condition_results
            ],
            "diagnostics": diagnostics,
            "errors": exit_breakdown["2"] + exit_breakdown["1"],
        }
    finally:
        lock_cm.__exit__(None, None, None)
