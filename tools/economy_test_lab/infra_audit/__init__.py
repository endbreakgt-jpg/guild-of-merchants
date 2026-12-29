"""ET-3b real-raw connection & legacy-audit cross-check package (`infra-audit`)."""

INFRA_AUDIT_PLAN_SCHEMA = "et3b-infra-v1"
INFRA_AUDIT_ENGINE_VERSION = "et3b-infra-audit-v1"
INFRA_AUDIT_OUTPUT_SCHEMA_VERSION = "et3b-infra-out-v1"
INFRA_CONVERTER_VERSION = "5d-jsonl-v1-conv1"
REGISTERED_RAW_FORMATS = ("5d-jsonl-v1",)

__all__ = [
    "INFRA_AUDIT_ENGINE_VERSION",
    "INFRA_AUDIT_OUTPUT_SCHEMA_VERSION",
    "INFRA_AUDIT_PLAN_SCHEMA",
    "INFRA_CONVERTER_VERSION",
    "REGISTERED_RAW_FORMATS",
]
