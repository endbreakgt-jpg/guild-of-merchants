"""Registered runner adapters for ET-2 (arbitrary user scripts are forbidden)."""

from __future__ import annotations

from typing import Any

from .infra_queue_s4 import InfraQueueS4Adapter

ADAPTER_REGISTRY: dict[str, Any] = {
    "infra_queue_s4_v1": InfraQueueS4Adapter(),
}


def get_adapter(profile: str) -> Any:
    adapter = ADAPTER_REGISTRY.get(profile)
    if adapter is None:
        raise KeyError(f"未登録のランナーアダプターです: {profile}")
    return adapter
