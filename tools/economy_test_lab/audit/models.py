"""Typed intermediate representation with file/line provenance for ET-3a C01 and C02 audits."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class SourceLoc:
    """Relative file path (under input_dir) and 1-indexed line/record position."""

    file: str
    line: int

    def to_dict(self) -> dict[str, Any]:
        return {"file": self.file, "line": self.line}


@dataclass(frozen=True)
class TraceHeader:
    observation_version: str
    data_class: str
    source_sha: str
    mode: str
    seed: int
    initial_day: int
    updates: int
    instrumentation_enabled: bool
    instrumentation_detail: bool
    trace_granularity: str
    loc: SourceLoc


@dataclass(frozen=True)
class DailyStateRecord:
    day: int
    next_rng: int
    state_digest: str
    state: dict[str, Any]
    timing: dict[str, Any]
    detail: dict[str, Any]
    loc: SourceLoc


@dataclass(frozen=True)
class TraceFooter:
    complete: bool
    final_day: int
    final_rng: int
    final_digest: str
    loc: SourceLoc


@dataclass(frozen=True)
class DailyTrace:
    role: str
    rel_path: str
    sha256: str
    byte_size: int
    header: TraceHeader
    daily_records: tuple[DailyStateRecord, ...]
    footer: TraceFooter | None
    extra_footers: tuple[SourceLoc, ...]
    records_after_footer: tuple[SourceLoc, ...]


@dataclass(frozen=True)
class BalanceRecord:
    day: int
    owner: str
    asset_kind: str
    asset_id: str
    opening: float
    closing: float
    unit: str
    loc: SourceLoc


@dataclass(frozen=True)
class TransactionRecord:
    tx_id: str
    day: int
    event_type: str
    shipment_id: str
    delivery_id: str
    product: str
    qty: float
    from_owner: str
    to_owner: str
    edge_id: str
    cash_amount: float
    notes: str
    loc: SourceLoc


@dataclass(frozen=True)
class ReservationRecord:
    event_id: str
    day: int
    action: str
    reservation_id: str
    kind: str
    owner: str
    product: str
    qty: float
    shipment_id: str
    delivery_id: str
    loc: SourceLoc


@dataclass(frozen=True)
class SettlementRecord:
    settlement_id: str
    day: int
    action: str
    escrow_id: str
    shipment_id: str
    delivery_id: str
    payer: str
    payee: str
    amount: float
    loc: SourceLoc


@dataclass(frozen=True)
class RoleLedgerBundle:
    role: str
    present_slots: frozenset[str]
    missing_slots: tuple[str, ...]
    balances: tuple[BalanceRecord, ...]
    transactions: tuple[TransactionRecord, ...]
    reservations: tuple[ReservationRecord, ...]
    settlements: tuple[SettlementRecord, ...]
