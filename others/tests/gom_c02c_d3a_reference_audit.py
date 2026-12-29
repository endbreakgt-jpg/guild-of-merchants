"""Emit the D-3a reference inventory as TSV, without scanning imported assets."""
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SCOPES = ("scripts", "ui", "scenes", "project.godot", "data")
SUFFIX = {".gd", ".tscn", ".tres", ".godot", ".csv", ".cfg", ".json"}
GROUPS = [
    ("後続/入口拒否", "A-01", r"\b(?:save|load)_from_slot\b|save_to_slot|SaveManager|save_payload|consign|auto_sale|warehouse_(?:deposit|withdraw)|contract|regular_market|trader_fair|decay|腐敗|屋台"),
    ("legacy維持/sandbox停止", "A-01/A-04", r"\bstory\b|tutorial|\bTUT\w*|\bDEV\b|debug|cheat|debug_inventory|DialogPlayer|dialog|デバッグ|護衛|escort|外部交易|water_routes"),
    ("新profile日次/移動", "A-01/A-02", r"step_one_|finalize_day|market_trial|travel|move_player|departure|arrival|timer|weather|season|_ready|@export|add_child"),
    ("新profile市場境界", "A-03", r"player_buy|player_sell|quote_player_trade|acceptance|market|\bstock\b|\btarget\b|\bprice\b|trade_scope|category|cap_used|\btax\b|\brank\b|\bsize\b"),
    ("新profile情報境界", "A-04", r"weekly|market_intel|TradeWindow|trade_window|map_layer|inventory|mouse_filter|_input|modal|popup|\.show\(|週報"),
    ("固定参照/稼働表維持", "A-01/A-03", r"\b(?:PR|RE|RT)[_ -]?\d+\b|\b(?:pid|product_id|product_name|city_id|route_id|carry_size|base_price|trade_channel|legacy_rank)\b|鉄塊|宝石|小麦|羊毛"),
]
GROUPS = [(disposition, test, re.compile(pattern, re.I)) for disposition, test, pattern in GROUPS]


def main():
    paths = subprocess.check_output(["git", "-C", ROOT, "ls-files", "-z", "--", *SCOPES]).decode().split("\0")
    print("path\tline\towner\tdisposition\ttest\treference")
    for name in filter(None, paths):
        path = ROOT / name
        if path.suffix not in SUFFIX:
            continue
        owner = "CSV/設定行"
        for number, line in enumerate(path.read_text(encoding="utf-8-sig").splitlines(), 1):
            match = re.match(r"(?:static )?func (\w+)|^\[(?:node|sub_resource|autoload|application)\b", line)
            if match:
                owner = match[1] or line
            for disposition, test, pattern in GROUPS:
                if pattern.search(line):
                    snippet = json.dumps(line.strip(), ensure_ascii=False)
                    print(name, number, owner, disposition, test, snippet, sep="\t")


if __name__ == "__main__":
    main()
