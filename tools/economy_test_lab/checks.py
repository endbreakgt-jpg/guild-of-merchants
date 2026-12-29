"""Independent CSV quality, continuity, balance, and cross-table checks for ET-1."""

from __future__ import annotations

from typing import Any

from .constants import (
    ALLOWED_METRICS,
    DAY_MAX,
    DAY_MIN,
    EXPECTED_UPDATES,
    SUB_WINDOWS_20D,
)
from .csv_io import LoadedCsv, parse_strict_finite_float, parse_strict_int

EXPECTED_DAYS = tuple(range(DAY_MIN, DAY_MAX + 1))


def make_check(
    check_id: str,
    scope: str,
    status: str,
    *,
    expected: Any = None,
    actual: Any = None,
    count: int = 0,
    ng_count: int = 0,
    first_diff: dict[str, Any] | None = None,
    examples: list[dict[str, Any]] | None = None,
    notes: str = "",
) -> dict[str, Any]:
    ex = examples if examples is not None else []
    return {
        "check_id": check_id,
        "scope": scope,
        "status": status,
        "expected": expected,
        "actual": actual,
        "count": count,
        "ng_count": ng_count,
        "first_diff": first_diff,
        "examples": ex,
        "total_examples": len(ex),
        "notes": notes,
    }


def check_source_fingerprints(loaded_csvs: dict[str, LoadedCsv]) -> dict[str, Any]:
    """Verify Git blob SHA-1 against pinned #104 hashes, distinguishing CRLF-only diffs."""
    mismatches: list[dict[str, Any]] = []
    crlf_normalized: list[str] = []
    checked = 0
    for role in sorted(loaded_csvs.keys()):
        lc = loaded_csvs[role]
        if lc.expected_blob_sha1 is None:
            continue
        checked += 1
        if lc.raw_blob_match:
            continue
        if lc.eol_style == "CRLF" and lc.crlf_normalized_match:
            crlf_normalized.append(role)
            continue
        mismatches.append({
            "file": lc.filename,
            "role": role,
            "expected_blob_sha1": lc.expected_blob_sha1,
            "actual_raw_blob_sha1": lc.raw_blob_sha1,
            "actual_lf_blob_sha1": lc.normalized_blob_sha1,
            "eol_style": lc.eol_style,
            "actual_raw_sha256": lc.raw_sha256,
        })
    if mismatches:
        return make_check(
            "source_hash",
            "selected_inputs",
            "NG",
            expected="all selected inputs match pinned #104 git blob SHA-1",
            actual=f"{len(mismatches)} mismatch(es)",
            count=checked,
            ng_count=len(mismatches),
            first_diff=mismatches[0],
            examples=mismatches,
            notes="出典一致扱いせず診断を継続",
        )
    notes = "全選択入力のGit blob SHA-1が#104既知値と一致"
    if crlf_normalized:
        notes = f"CRLF改行差のみ検出・LF正規化後blob一致: {', '.join(crlf_normalized)}"
    return make_check(
        "source_hash",
        "selected_inputs",
        "OK",
        expected="match pinned #104 git blob SHA-1",
        actual="all matched" + (" (LF-normalized)" if crlf_normalized else ""),
        count=checked,
        ng_count=0,
        notes=notes,
    )


def check_csv_structure(lc: LoadedCsv) -> dict[str, Any]:
    """Check CSV syntax, UTF-8 decoding, emptiness, header duplicates/missing cols, and column shifts."""
    errors: list[dict[str, Any]] = []
    if lc.format_error is not None:
        errors.append({"file": lc.filename, "reason": lc.format_error})
    for dup in lc.duplicate_headers:
        errors.append({"file": lc.filename, "reason": f"duplicate_header:{dup}", "column": dup})
    for miss in lc.missing_required_cols:
        errors.append({"file": lc.filename, "reason": f"missing_required_column:{miss}", "column": miss})
    for c_err in lc.col_count_errors:
        errors.append({"reason": "column_count_mismatch", **c_err})
    if errors:
        return make_check(
            f"csv_structure:{lc.role}",
            lc.filename,
            "NG",
            expected="valid UTF-8 CSV with unique headers and required columns",
            actual=f"{len(errors)} structural issue(s)",
            count=len(lc.rows) + len(lc.col_count_errors),
            ng_count=len(errors),
            first_diff=errors[0],
            examples=errors,
        )
    return make_check(
        f"csv_structure:{lc.role}",
        lc.filename,
        "OK",
        expected="valid UTF-8 CSV with required columns",
        actual=f"rows={len(lc.rows)} cols={len(lc.header)} eol={lc.eol_style} bom={lc.has_bom}",
        count=len(lc.rows),
        ng_count=0,
    )


def parse_and_check_economy(
    lc: LoadedCsv,
    selected_modes: tuple[str, ...],
) -> tuple[dict[str, dict[int, dict[str, Any]]], list[dict[str, Any]]]:
    """Parse economy.csv rows strictly and validate continuity for selected modes."""
    checks: list[dict[str, Any]] = [check_csv_structure(lc)]
    parsed: dict[str, dict[int, dict[str, Any]]] = {m: {} for m in selected_modes}
    if lc.format_error is not None or lc.duplicate_headers or lc.missing_required_cols:
        return parsed, checks

    value_errors: list[dict[str, Any]] = []
    seen_keys: dict[tuple[str, int], int] = {}
    order_errors: list[dict[str, Any]] = []
    last_day_by_mode: dict[str, int] = {}

    for line_no, row in lc.rows:
        mode = row["mode"].strip()
        if mode == "":
            value_errors.append({"file": lc.filename, "line": line_no, "column": "mode", "reason": "empty"})
            continue

        day, d_err = parse_strict_int(row["day"])
        if d_err is not None or day is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "column": "day", "reason": d_err, "value": row["day"]})
            continue

        wanted, w_err = parse_strict_finite_float(row["wanted"])
        if w_err is not None or wanted is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "wanted", "reason": w_err, "value": row["wanted"]})
        elif wanted < 0:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "wanted", "reason": "negative", "value": wanted})

        unmet, u_err = parse_strict_finite_float(row["unmet"])
        if u_err is not None or unmet is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "unmet", "reason": u_err, "value": row["unmet"]})
        elif unmet < 0:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "unmet", "reason": "negative", "value": unmet})

        sent, s_err = parse_strict_int(row["sent"])
        if s_err is not None or sent is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "sent", "reason": s_err, "value": row["sent"]})
        elif sent < 0:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "sent", "reason": "negative", "value": sent})

        arrived, a_err = parse_strict_int(row["arrived"])
        if a_err is not None or arrived is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "arrived", "reason": a_err, "value": row["arrived"]})
        elif arrived < 0:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": "arrived", "reason": "negative", "value": arrived})

        key = (mode, day)
        if key in seen_keys:
            value_errors.append({
                "file": lc.filename,
                "line": line_no,
                "mode": mode,
                "day": day,
                "column": "mode,day",
                "reason": "duplicate_key",
                "first_line": seen_keys[key],
            })
            continue
        seen_keys[key] = line_no

        if mode in last_day_by_mode and day <= last_day_by_mode[mode]:
            order_errors.append({
                "file": lc.filename,
                "line": line_no,
                "mode": mode,
                "day": day,
                "prev_day": last_day_by_mode[mode],
                "reason": "out_of_order_day",
            })
        last_day_by_mode[mode] = day

        if mode in parsed and None not in (wanted, unmet, sent, arrived):
            parsed[mode][day] = {
                "line": line_no,
                "mode": mode,
                "day": day,
                "wanted": wanted,
                "unmet": unmet,
                "sent": sent,
                "arrived": arrived,
            }

    if value_errors:
        checks.append(make_check(
            "economy_values",
            lc.filename,
            "NG",
            expected="finite non-negative required values and unique (mode, day)",
            actual=f"{len(value_errors)} error(s)",
            count=len(lc.rows),
            ng_count=len(value_errors),
            first_diff=value_errors[0],
            examples=value_errors,
        ))
    else:
        checks.append(make_check(
            "economy_values",
            lc.filename,
            "OK",
            expected="finite non-negative required values and unique (mode, day)",
            actual="ok",
            count=len(lc.rows),
            ng_count=0,
        ))

    if order_errors:
        checks.append(make_check(
            "economy_order",
            lc.filename,
            "NG",
            expected="strictly ascending day within each mode",
            actual=f"{len(order_errors)} out-of-order row(s)",
            count=len(lc.rows),
            ng_count=len(order_errors),
            first_diff=order_errors[0],
            examples=order_errors,
        ))
    else:
        checks.append(make_check(
            "economy_order",
            lc.filename,
            "OK",
            expected="strictly ascending day within each mode",
            actual="ok",
            count=len(lc.rows),
            ng_count=0,
        ))

    # Continuity check for selected modes
    cont_errors: list[dict[str, Any]] = []
    for mode in selected_modes:
        days_present = set(parsed[mode].keys())
        missing = [d for d in EXPECTED_DAYS if d not in days_present]
        extra = sorted(d for d in days_present if d < DAY_MIN or d > DAY_MAX)
        for d in missing:
            cont_errors.append({"file": lc.filename, "mode": mode, "day": d, "reason": "missing_day"})
        for d in extra:
            cont_errors.append({"file": lc.filename, "mode": mode, "day": d, "reason": "unexpected_day", "line": parsed[mode][d]["line"]})

    if cont_errors:
        checks.append(make_check(
            "economy_continuity",
            ",".join(selected_modes),
            "NG",
            expected=f"{EXPECTED_UPDATES} consecutive days ({DAY_MIN}..{DAY_MAX}) per selected mode",
            actual=f"{len(cont_errors)} continuity issue(s)",
            count=len(selected_modes) * EXPECTED_UPDATES,
            ng_count=len(cont_errors),
            first_diff=cont_errors[0],
            examples=cont_errors,
        ))
    else:
        checks.append(make_check(
            "economy_continuity",
            ",".join(selected_modes),
            "OK",
            expected=f"{EXPECTED_UPDATES} consecutive days ({DAY_MIN}..{DAY_MAX}) per selected mode",
            actual="ok",
            count=len(selected_modes) * EXPECTED_UPDATES,
            ng_count=0,
        ))

    return parsed, checks


def parse_and_check_daily(
    expected_mode: str,
    lc: LoadedCsv,
) -> tuple[dict[int, dict[str, Any]], list[dict[str, Any]]]:
    """Parse one mode's daily CSV strictly, validating mode match, types, order, and continuity."""
    checks: list[dict[str, Any]] = [check_csv_structure(lc)]
    parsed: dict[int, dict[str, Any]] = {}
    if lc.format_error is not None or lc.duplicate_headers or lc.missing_required_cols:
        return parsed, checks

    value_errors: list[dict[str, Any]] = []
    order_errors: list[dict[str, Any]] = []
    seen_days: dict[int, int] = {}
    prev_day: int | None = None

    for line_no, row in lc.rows:
        mode = row["mode"].strip()
        if mode != expected_mode:
            value_errors.append({
                "file": lc.filename,
                "line": line_no,
                "mode": mode,
                "expected_mode": expected_mode,
                "column": "mode",
                "reason": "mode_mismatch",
            })

        day, d_err = parse_strict_int(row["day"])
        if d_err is not None or day is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "column": "day", "reason": d_err, "value": row["day"]})
            continue

        int_vals: dict[str, int] = {}
        for col in ("sent", "arrived", "pending"):
            val, err = parse_strict_int(row[col])
            if err is not None or val is None:
                value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": col, "reason": err, "value": row[col]})
            elif val < 0:
                value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": col, "reason": "negative", "value": val})
            else:
                int_vals[col] = val

        float_vals: dict[str, float] = {}
        for col in ("us", "logistics_us"):
            val, err = parse_strict_finite_float(row[col])
            if err is not None or val is None:
                value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": col, "reason": err, "value": row[col]})
            elif val < 0:
                value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "day": day, "column": col, "reason": "negative", "value": val})
            else:
                float_vals[col] = val

        if day in seen_days:
            value_errors.append({
                "file": lc.filename,
                "line": line_no,
                "mode": mode,
                "day": day,
                "column": "mode,day",
                "reason": "duplicate_key",
                "first_line": seen_days[day],
            })
            continue
        seen_days[day] = line_no

        if prev_day is not None and day <= prev_day:
            order_errors.append({
                "file": lc.filename,
                "line": line_no,
                "mode": mode,
                "day": day,
                "prev_day": prev_day,
                "reason": "out_of_order_day",
            })
        prev_day = day

        if mode == expected_mode and len(int_vals) == 3 and len(float_vals) == 2:
            parsed[day] = {
                "line": line_no,
                "mode": mode,
                "day": day,
                "sent": int_vals["sent"],
                "arrived": int_vals["arrived"],
                "pending": int_vals["pending"],
                "us": float_vals["us"],
                "logistics_us": float_vals["logistics_us"],
            }

    if value_errors:
        checks.append(make_check(
            f"daily_values:{expected_mode}",
            lc.filename,
            "NG",
            expected=f"mode={expected_mode}, finite non-negative values, unique days",
            actual=f"{len(value_errors)} error(s)",
            count=len(lc.rows),
            ng_count=len(value_errors),
            first_diff=value_errors[0],
            examples=value_errors,
        ))
    else:
        checks.append(make_check(
            f"daily_values:{expected_mode}",
            lc.filename,
            "OK",
            expected=f"mode={expected_mode}, finite non-negative values, unique days",
            actual="ok",
            count=len(lc.rows),
            ng_count=0,
        ))

    if order_errors:
        checks.append(make_check(
            f"daily_order:{expected_mode}",
            lc.filename,
            "NG",
            expected="strictly ascending day",
            actual=f"{len(order_errors)} out-of-order row(s)",
            count=len(lc.rows),
            ng_count=len(order_errors),
            first_diff=order_errors[0],
            examples=order_errors,
        ))
    else:
        checks.append(make_check(
            f"daily_order:{expected_mode}",
            lc.filename,
            "OK",
            expected="strictly ascending day",
            actual="ok",
            count=len(lc.rows),
            ng_count=0,
        ))

    missing = [d for d in EXPECTED_DAYS if d not in seen_days]
    extra = sorted(d for d in seen_days.keys() if d < DAY_MIN or d > DAY_MAX)
    cont_errors: list[dict[str, Any]] = []
    for d in missing:
        cont_errors.append({"file": lc.filename, "mode": expected_mode, "day": d, "reason": "missing_day"})
    for d in extra:
        cont_errors.append({"file": lc.filename, "mode": expected_mode, "day": d, "reason": "unexpected_day", "line": seen_days[d]})

    if cont_errors:
        checks.append(make_check(
            f"daily_continuity:{expected_mode}",
            expected_mode,
            "NG",
            expected=f"{EXPECTED_UPDATES} consecutive days ({DAY_MIN}..{DAY_MAX})",
            actual=f"{len(cont_errors)} continuity issue(s)",
            count=EXPECTED_UPDATES,
            ng_count=len(cont_errors),
            first_diff=cont_errors[0],
            examples=cont_errors,
        ))
    else:
        checks.append(make_check(
            f"daily_continuity:{expected_mode}",
            expected_mode,
            "OK",
            expected=f"{EXPECTED_UPDATES} consecutive days ({DAY_MIN}..{DAY_MAX})",
            actual="ok",
            count=EXPECTED_UPDATES,
            ng_count=0,
        ))

    return parsed, checks


def check_daily_balance_and_reconcile(
    mode: str,
    eco_by_day: dict[int, dict[str, Any]],
    daily_by_day: dict[int, dict[str, Any]],
) -> list[dict[str, Any]]:
    """Reconcile sent/arrived between economy and daily tables, and verify pending stock balance."""
    reconcile_errors: list[dict[str, Any]] = []
    balance_errors: list[dict[str, Any]] = []
    prev_pending = 0

    reconcile_checked = 0
    balance_checked = 0
    for day in EXPECTED_DAYS:
        d_row = daily_by_day.get(day)
        e_row = eco_by_day.get(day)
        if d_row is not None and e_row is not None:
            reconcile_checked += 1
            for col in ("sent", "arrived"):
                if e_row[col] != d_row[col]:
                    reconcile_errors.append({
                        "mode": mode,
                        "day": day,
                        "column": col,
                        "economy_line": e_row["line"],
                        "daily_line": d_row["line"],
                        "economy_value": e_row[col],
                        "daily_value": d_row[col],
                        "reason": "cross_table_mismatch",
                    })
        if d_row is not None:
            balance_checked += 1
            opening = 0 if day == DAY_MIN else prev_pending
            expected_end = opening + d_row["sent"] - d_row["arrived"]
            if expected_end != d_row["pending"]:
                balance_errors.append({
                    "mode": mode,
                    "day": day,
                    "column": "pending",
                    "line": d_row["line"],
                    "opening": opening,
                    "sent": d_row["sent"],
                    "arrived": d_row["arrived"],
                    "expected_pending": expected_end,
                    "actual_pending": d_row["pending"],
                    "reason": "pending_balance_mismatch",
                })
            prev_pending = d_row["pending"]

    checks: list[dict[str, Any]] = []
    if reconcile_errors:
        checks.append(make_check(
            f"reconcile_sent_arrived:{mode}",
            mode,
            "NG",
            expected="economy and daily match for sent & arrived every day",
            actual=f"{len(reconcile_errors)} mismatch(es)",
            count=reconcile_checked,
            ng_count=len(reconcile_errors),
            first_diff=reconcile_errors[0],
            examples=reconcile_errors,
        ))
    else:
        checks.append(make_check(
            f"reconcile_sent_arrived:{mode}",
            mode,
            "OK" if reconcile_checked == EXPECTED_UPDATES else "未実施",
            expected="economy and daily match for sent & arrived every day",
            actual=f"matched {reconcile_checked}/{EXPECTED_UPDATES} days",
            count=reconcile_checked,
            ng_count=0,
            notes="" if reconcile_checked == EXPECTED_UPDATES else "日次データ欠落により一部未照合",
        ))

    if balance_errors:
        checks.append(make_check(
            f"daily_balance:{mode}",
            mode,
            "NG",
            expected="opening_pending + sent - arrived == pending (day 120 opening=0)",
            actual=f"{len(balance_errors)} mismatch(es)",
            count=balance_checked,
            ng_count=len(balance_errors),
            first_diff=balance_errors[0],
            examples=balance_errors,
        ))
    else:
        checks.append(make_check(
            f"daily_balance:{mode}",
            mode,
            "OK" if balance_checked == EXPECTED_UPDATES else "未実施",
            expected="opening_pending + sent - arrived == pending (day 120 opening=0)",
            actual=f"verified {balance_checked}/{EXPECTED_UPDATES} days",
            count=balance_checked,
            ng_count=0,
            notes="" if balance_checked == EXPECTED_UPDATES else "日次データ欠落により一部未検算",
        ))

    # 20-day sub-window flow consistency check (stocks are NOT summed)
    if all(d in daily_by_day for d in EXPECTED_DAYS):
        sub_errors: list[dict[str, Any]] = []
        sub_sent_sum = 0
        sub_arr_sum = 0
        for lo, hi in SUB_WINDOWS_20D:
            opening = 0 if lo == DAY_MIN else daily_by_day[lo - 1]["pending"]
            w_sent = sum(daily_by_day[d]["sent"] for d in range(lo, hi + 1))
            w_arr = sum(daily_by_day[d]["arrived"] for d in range(lo, hi + 1))
            end_p = daily_by_day[hi]["pending"]
            sub_sent_sum += w_sent
            sub_arr_sum += w_arr
            if opening + w_sent - w_arr != end_p:
                sub_errors.append({
                    "mode": mode,
                    "window": f"{lo}-{hi}",
                    "opening": opening,
                    "sent": w_sent,
                    "arrived": w_arr,
                    "expected_end_pending": opening + w_sent - w_arr,
                    "actual_end_pending": end_p,
                    "reason": "window_balance_mismatch",
                })
        full_sent = sum(daily_by_day[d]["sent"] for d in EXPECTED_DAYS)
        full_arr = sum(daily_by_day[d]["arrived"] for d in EXPECTED_DAYS)
        if sub_sent_sum != full_sent:
            sub_errors.append({"mode": mode, "column": "sent", "expected": full_sent, "actual": sub_sent_sum, "reason": "subwindow_flow_sum_mismatch"})
        if sub_arr_sum != full_arr:
            sub_errors.append({"mode": mode, "column": "arrived", "expected": full_arr, "actual": sub_arr_sum, "reason": "subwindow_flow_sum_mismatch"})
        if sub_errors:
            checks.append(make_check(
                f"window_balance_20d:{mode}",
                f"{mode}:20d_windows",
                "NG",
                expected="3x20d flows sum to 60d total; each window obeys opening+sent-arrived=end_pending",
                actual=f"{len(sub_errors)} mismatch(es)",
                count=len(SUB_WINDOWS_20D),
                ng_count=len(sub_errors),
                first_diff=sub_errors[0],
                examples=sub_errors,
            ))
        else:
            checks.append(make_check(
                f"window_balance_20d:{mode}",
                f"{mode}:20d_windows",
                "OK",
                expected="3x20d flows sum to 60d total; end_pending stock not summed",
                actual=f"sent={full_sent} arrived={full_arr} end_pending={daily_by_day[DAY_MAX]['pending']}",
                count=len(SUB_WINDOWS_20D),
                ng_count=0,
                notes="3窓の流量合計は60日一致、残高(end_pending)は合算禁止",
            ))

    return checks


def parse_and_check_comparison(
    lc: LoadedCsv,
) -> tuple[dict[tuple[str, int, int], dict[str, Any]], list[dict[str, Any]]]:
    """Parse comparison.csv strictly and ensure unique (mode, lo, hi) keys."""
    checks: list[dict[str, Any]] = [check_csv_structure(lc)]
    parsed: dict[tuple[str, int, int], dict[str, Any]] = {}
    if lc.format_error is not None or lc.duplicate_headers or lc.missing_required_cols:
        return parsed, checks

    value_errors: list[dict[str, Any]] = []
    seen_keys: dict[tuple[str, int, int], int] = {}

    for line_no, row in lc.rows:
        mode = row["mode"].strip()
        if mode == "":
            value_errors.append({"file": lc.filename, "line": line_no, "column": "mode", "reason": "empty"})
            continue
        lo, lo_err = parse_strict_int(row["lo"])
        hi, hi_err = parse_strict_int(row["hi"])
        if lo_err is not None or lo is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "column": "lo", "reason": lo_err, "value": row["lo"]})
            continue
        if hi_err is not None or hi is None:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "column": "hi", "reason": hi_err, "value": row["hi"]})
            continue
        if lo > hi:
            value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "lo": lo, "hi": hi, "column": "lo,hi", "reason": "reversed_window"})

        key = (mode, lo, hi)
        if key in seen_keys:
            value_errors.append({
                "file": lc.filename,
                "line": line_no,
                "mode": mode,
                "lo": lo,
                "hi": hi,
                "column": "mode,lo,hi",
                "reason": "duplicate_key",
                "first_line": seen_keys[key],
            })
            continue
        seen_keys[key] = line_no

        metrics_vals: dict[str, int | float] = {}
        ok = True
        for col in ALLOWED_METRICS:
            if col in ("sent", "arrived", "end_pending"):
                iv, err = parse_strict_int(row[col])
                if err is not None or iv is None:
                    value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "lo": lo, "hi": hi, "column": col, "reason": err, "value": row[col]})
                    ok = False
                elif iv < 0:
                    value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "lo": lo, "hi": hi, "column": col, "reason": "negative", "value": iv})
                    ok = False
                else:
                    metrics_vals[col] = iv
            else:
                fv, err = parse_strict_finite_float(row[col])
                if err is not None or fv is None:
                    value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "lo": lo, "hi": hi, "column": col, "reason": err, "value": row[col]})
                    ok = False
                elif col != "fill" and fv < 0:
                    value_errors.append({"file": lc.filename, "line": line_no, "mode": mode, "lo": lo, "hi": hi, "column": col, "reason": "negative", "value": fv})
                    ok = False
                else:
                    metrics_vals[col] = fv

        if ok:
            parsed[key] = {
                "line": line_no,
                "mode": mode,
                "lo": lo,
                "hi": hi,
                **metrics_vals,
            }

    if value_errors:
        checks.append(make_check(
            "comparison_values",
            lc.filename,
            "NG",
            expected="unique (mode, lo, hi) keys and valid finite numeric metrics",
            actual=f"{len(value_errors)} error(s)",
            count=len(lc.rows),
            ng_count=len(value_errors),
            first_diff=value_errors[0],
            examples=value_errors,
        ))
    else:
        checks.append(make_check(
            "comparison_values",
            lc.filename,
            "OK",
            expected="unique (mode, lo, hi) keys and valid finite numeric metrics",
            actual=f"valid_keys={len(parsed)}",
            count=len(lc.rows),
            ng_count=0,
        ))

    return parsed, checks
