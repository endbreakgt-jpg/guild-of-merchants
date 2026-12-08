extends RefCounted
class_name EconomyMaster

const PROFILE_DIR := "res://data/economy_v1/"
const PROFILE_ID := "economy_v1"
const SCHEMA_VERSION := 1
const GRAIN_TYPE := "B_GRAIN"
const GRAIN_PRODUCTS := ["PR003", "PR008", "PR022", "PR042"]
const HORSE := "PR081"
const EPSILON := 0.000001

# Each schema has the ordered columns and their types, followed by its primary key.
# Enum values use |. The leading ~ permits a blank cell.
const SCHEMAS := {
    "products": [
        "product_id:pid name:text base_price:positive carry_size:~positive_int logistics_class:B|M|G|L|S trade_channel:G|B|S initial_flow:A|F|R decay_review:H|P|- origin:D|M|I|F " +
        "household_candidate:flag processing_input:flag processing_output:flag base_output:flag business_requirement:flag public_or_service_requirement:flag",
        ["product_id"]
    ],
    "cities": [
        "city_id:cid name:text province:text legacy_rank:rank rank_candidate:rank population:positive consumer_profile:id staple_dependency:ratio admin_scale:positive",
        ["city_id"]
    ],
    "consumer_profiles": ["profile:id low_pct:pct mid_pct:pct high_pct:pct", ["profile"]],
    "base_types": [
        "type_id:id name:text category:AGRICULTURE|LIVESTOCK|FORESTRY|HUNTING|FISHERY|SALT|MINING|QUARRYING status:active|dormant|held",
        ["type_id"]
    ],
    "base_outputs": ["type_id:id product_id:pid qty_per_B:~positive", ["type_id", "product_id"]],
    "base_placements": ["city_id:cid type_id:id scale:positive suitability:positive technology:positive", ["city_id", "type_id"]],
    "grain_outputs": ["city_id:cid type_id:id product_id:pid qty_per_B:nonnegative", ["city_id", "type_id", "product_id"]],
    "processing_types": [
        "type_id:id name:text category:FOOD|BEVERAGE|TEXTILE|LEATHER|WOOD|SMELTING|METALWORK|CERAMICS|CONSUMABLE|FUEL|PAPER|LUXURY status:active|dormant",
        ["type_id"]
    ],
    "recipes": ["type_id:id recipe_no:positive_int base_output:positive output_pid:pid", ["type_id", "recipe_no"]],
    "recipe_inputs": ["type_id:id recipe_no:positive_int product_id:pid qty_per_output:positive", ["type_id", "recipe_no", "product_id"]],
    "processing_placements": ["city_id:cid type_id:id scale:positive suitability:positive technology:positive", ["city_id", "type_id"]],
    "recipe_shares": ["city_id:cid type_id:id recipe_no:positive_int share_pct:pct", ["city_id", "type_id", "recipe_no"]],
    "industry_requirements": ["type_id:id product_id:pid qty_per_B:positive period_days:positive_int kind:supplement|maintenance", ["type_id", "product_id", "kind"]]
}

const PATTERNS := {
    "pid": "\\APR[0-9]{3}\\z",
    "cid": "\\ARE[0-9]{4}\\z",
    "id": "\\A[A-Za-z0-9_]+\\z",
    "integer": "\\A[+-]?[0-9]+\\z",
    "decimal": "\\A[+-]?(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)(?:[eE][+-]?[0-9]+)?\\z",
    "sha": "\\A[0-9a-fA-F]{40}\\z",
    "path": "\\A[A-Za-z0-9_-][A-Za-z0-9_./-]*\\z",
    "metadata_pair": '"([a-z_]+)"\\s*:\\s*("[^"\\\\\\x00-\\x1f]*"|(?:0|[1-9][0-9]*))',
    "metadata_object": '\\A\\{\\s*%s(?:\\s*,\\s*%s)*\\s*\\}\\z'
}

var _catalog: Dictionary = {}
var _groups: Dictionary = {}


func load_profile(profile_dir: String = PROFILE_DIR) -> Dictionary:
    var reader := ProfileReader.new()
    var draft := reader.read(profile_dir)
    if draft.is_empty():
        return {"ok": false, "errors": reader.errors.duplicate(true), "profile_id": "", "schema_version": 0, "counts": {}}
    _catalog = draft
    _groups = reader.groups
    var counts := {}
    for table in SCHEMAS:
        counts[table] = _catalog[table].size()
    return {"ok": true, "errors": [], "profile_id": PROFILE_ID, "schema_version": SCHEMA_VERSION, "counts": counts}


func has_catalog() -> bool:
    return not _catalog.is_empty()


func snapshot() -> Dictionary:
    return _catalog.duplicate(true)


func get_product(id: String) -> Dictionary:
    return _get_row("products", id)


func get_city(id: String) -> Dictionary:
    return _get_row("cities", id)


func get_consumer_profile(id: String) -> Dictionary:
    return _get_row("consumer_profiles", id)


func get_base_type(id: String) -> Dictionary:
    return _with_children(_get_row("base_types", id), "outputs", "base_outputs", id)


func get_processing_type(id: String) -> Dictionary:
    var row := _get_row("processing_types", id)
    if not row.is_empty():
        row["recipes"] = []
        for recipe in _groups["recipes"].get(id, []):
            row["recipes"].append(get_recipe(id, recipe["recipe_no"]))
    return row


func get_recipe(type_id: String, recipe_no: int) -> Dictionary:
    var key := ProfileReader._key([type_id, recipe_no])
    return _with_children(_get_row("recipes", key), "inputs", "recipe_inputs", key)


func get_base_placement(city_id: String, type_id: String) -> Dictionary:
    var key := ProfileReader._key([city_id, type_id])
    return _with_children(_get_row("base_placements", key), "grain_outputs", "grain_outputs", key)


func get_processing_placement(city_id: String, type_id: String) -> Dictionary:
    var key := ProfileReader._key([city_id, type_id])
    return _with_children(_get_row("processing_placements", key), "recipe_shares", "recipe_shares", key)


func get_requirements(type_id: String) -> Array:
    return _groups.get("industry_requirements", {}).get(type_id, []).duplicate(true)


func _get_row(table: String, key: String) -> Dictionary:
    return _catalog.get(table, {}).get(key, {}).duplicate(true)


func _with_children(row: Dictionary, field: String, table: String, key: String) -> Dictionary:
    if not row.is_empty():
        row[field] = _groups[table].get(key, []).duplicate(true)
    return row


# The reader owns all scratch data and diagnostics for one attempt.
class ProfileReader:
    var errors: Array[Dictionary] = []
    var groups: Dictionary = {}
    var _tables: Dictionary = {}
    var _lines: Dictionary = {}
    var _regex: Dictionary = {}


    func _init_patterns() -> void:
        for name in PATTERNS:
            _regex[name] = RegEx.create_from_string(PATTERNS[name])


    func read(directory: String) -> Dictionary:
        _init_patterns()
        var metadata := _metadata(directory)
        if not errors.is_empty():
            return {}
        for table in SCHEMAS:
            if not _read_table(directory, table):
                return {}
        _index_children()
        if not _validate():
            return {}
        _tables["metadata"] = metadata
        return _tables


    func _fail(file: String, row: int, column: String, key: String, reason: String) -> bool:
        errors.append({"file": file, "row": row, "column": column, "key": key, "reason": reason})
        return false


    func _invalid(table: String, key: String, column: String, reason: String) -> bool:
        return _fail(table + ".csv", _lines[table].get(key, 0), column, key, reason)


    func _read_text(directory: String, file_name: String) -> String:
        var file := FileAccess.open(directory.path_join(file_name), FileAccess.READ)
        if file == null:
            _fail(file_name, 0, "", "", "cannot open file: " + error_string(FileAccess.get_open_error()))
            return ""
        var bytes := file.get_buffer(file.get_length())
        if bytes.size() >= 3 and bytes.slice(0, 3) == PackedByteArray([239, 187, 191]):
            bytes = bytes.slice(3)
        # Check for NUL and require an exact UTF-8 round trip.
        if bytes.is_empty() or bytes.has(0):
            _fail(file_name, 0, "", "", "empty file or embedded NUL")
            return ""
        var content := bytes.get_string_from_utf8()
        if content.to_utf8_buffer() != bytes:
            _fail(file_name, 0, "", "", "invalid UTF-8")
            return ""
        return content.replace("\r\n", "\n")


    func _read_flat_metadata(directory: String) -> Dictionary:
        const FILE := "metadata.json"
        var content := _read_text(directory, FILE).strip_edges()
        if not errors.is_empty():
            return {}
        # Godot's JSON parser allows trailing commas and repeated keys.
        # Profile metadata is a flat object of plain strings and integers.
        var pair: String = PATTERNS["metadata_pair"]
        var shape := RegEx.create_from_string(PATTERNS["metadata_object"] % [pair, pair])
        if content.contains("\ufeff") or shape.search(content) == null:
            _fail(FILE, 0, "", "", "expected a flat JSON metadata object")
            return {}
        var metadata := {}
        for match_result in _regex["metadata_pair"].search_all(content):
            var key: String = match_result.get_string(1)
            if metadata.has(key):
                _fail(FILE, 0, key, key, "duplicate metadata key")
                return {}
            metadata[key] = JSON.parse_string(match_result.get_string(2))
        return metadata


    func _metadata(directory: String) -> Dictionary:
        const FILE := "metadata.json"
        var metadata := _read_flat_metadata(directory)
        if not errors.is_empty():
            return {}
        var path: Variant = metadata.get("source_design_path")
        var sha: Variant = metadata.get("source_design_sha")
        if metadata.size() != 4 or metadata.get("profile_id") != PROFILE_ID:
            _fail(FILE, 0, "profile_id", "", "unknown profile or metadata keys")
        elif metadata.get("schema_version") != SCHEMA_VERSION:
            _fail(FILE, 0, "schema_version", "", "unsupported schema version")
        elif not sha is String or not _matches("sha", sha):
            _fail(FILE, 0, "source_design_sha", "", "expected a 40-digit hexadecimal SHA")
        elif not path is String or not _matches("path", path) or path.simplify_path() != path or path.ends_with("/"):
            _fail(FILE, 0, "source_design_path", "", "expected a normalized repository-relative path")
        else:
            metadata["schema_version"] = SCHEMA_VERSION
        return metadata


    func _matches(pattern: String, value: String) -> bool:
        return _regex[pattern].search(value) != null


    func _read_table(directory: String, table: String, schemas: Dictionary = SCHEMAS) -> bool:
        var file := table + ".csv"
        var content := _read_text(directory, file)
        if not errors.is_empty():
            return false
        var columns := PackedStringArray()
        var types := PackedStringArray()
        for definition in schemas[table][0].split(" "):
            var parts: PackedStringArray = definition.split(":")
            columns.append(parts[0])
            types.append(parts[1])
        var header := ",".join(columns)
        var rows := {}
        var line_numbers := {}
        var header_found := false
        var lines := content.split("\n", true)
        for i in range(lines.size()):
            var line := lines[i]
            if line.is_empty():
                continue
            if line.contains("\ufeff") or line.contains("\r") or line.contains('"'):
                return _fail(file, i + 1, "", "", "unexpected BOM, carriage return or CSV quote")
            if not header_found:
                if line != header:
                    return _fail(file, i + 1, "header", "", "expected " + header)
                header_found = true
                continue
            var cells := line.split(",", true)
            if cells.size() != columns.size():
                return _fail(file, i + 1, "", "", "expected %d columns, got %d" % [columns.size(), cells.size()])
            var row := {}
            for j in range(columns.size()):
                var value: Variant = _parse(cells[j], types[j])
                if value == null and not (types[j].begins_with("~") and cells[j].is_empty()):
                    return _fail(file, i + 1, columns[j], "", "expected %s, got '%s'" % [types[j], cells[j]])
                row[columns[j]] = value
            var key_parts := []
            for column in schemas[table][1]:
                key_parts.append(row[column])
            var key := _key(key_parts)
            if rows.has(key):
                return _fail(file, i + 1, "", key, "duplicate key")
            rows[key] = row
            line_numbers[key] = i + 1
        if not header_found:
            return _fail(file, 0, "header", "", "missing header")
        _tables[table] = rows
        _lines[table] = line_numbers
        return true


    func _parse(value: String, type: String) -> Variant:
        if value.is_empty():
            return null
        type = type.trim_prefix("~")
        match type:
            "text":
                if not value.strip_edges().is_empty():
                    return value
            "pid", "cid", "id":
                if _matches(type, value):
                    return value
            "flag":
                if value in ["0", "1"]:
                    return value == "1"
            "positive_int", "rank":
                if _matches("integer", value) and not value.begins_with("-"):
                    var digits := value.trim_prefix("+").lstrip("0")
                    if digits.length() < 19 or (digits.length() == 19 and digits <= "9223372036854775807"):
                        var number := digits.to_int()
                        if number > 0 and (type != "rank" or number <= 10):
                            return number
            "positive", "nonnegative", "pct", "ratio":
                if _matches("decimal", value):
                    var number := value.to_float()
                    if not is_finite(number) or number < 0.0:
                        return null
                    match type:
                        "positive":
                            if number > 0.0:
                                return number
                        "nonnegative":
                            return number
                        "pct":
                            if number <= 100.0:
                                return number
                        "ratio":
                            if number <= 1.0:
                                return number
            _:
                if value in type.split("|"):
                    return value
        return null


    func _index_children() -> void:
        var parent_columns := {
            "base_outputs": ["type_id"], "grain_outputs": ["city_id", "type_id"],
            "recipes": ["type_id"], "recipe_inputs": ["type_id", "recipe_no"],
            "recipe_shares": ["city_id", "type_id"], "industry_requirements": ["type_id"],
            "base_placements": ["type_id"], "processing_placements": ["type_id"]
        }
        for table in parent_columns:
            var index := {}
            for row in _tables[table].values():
                var parts := []
                for column in parent_columns[table]:
                    parts.append(row[column])
                var key := _key(parts)
                if not index.has(key):
                    index[key] = []
                index[key].append(row)
            groups[table] = index


    func _validate() -> bool:
        for key in _tables["products"]:
            var product: Dictionary = _tables["products"][key]
            if key == HORSE:
                if product["carry_size"] != null or product["logistics_class"] != "S" or product["trade_channel"] != "S":
                    return _invalid("products", key, "carry_size", "horse requires a blank capacity and S/S classification")
            elif product["carry_size"] == null:
                return _invalid("products", key, "carry_size", "capacity is required")
        for key in _tables["consumer_profiles"]:
            var profile: Dictionary = _tables["consumer_profiles"][key]
            if absf(profile["low_pct"] + profile["mid_pct"] + profile["high_pct"] - 100.0) > EPSILON:
                return _invalid("consumer_profiles", key, "low_pct/mid_pct/high_pct", "shares must sum to 100")
        for key in _tables["cities"]:
            if not _check_ref("cities", key, "consumer_profile", "consumer_profiles"):
                return false
        for key in _tables["processing_types"]:
            if _tables["base_types"].has(key):
                return _invalid("processing_types", key, "type_id", "type ID already used by a base industry")
        return (_validate_placements("base") and _validate_placements("processing")
            and _validate_base_outputs() and _validate_processing() and _validate_requirements())


    func _check_ref(table: String, key: String, column: String, target: String) -> bool:
        var value: Variant = _tables[table][key][column]
        if not _tables[target].has(value):
            return _invalid(table, key, column, "unknown %s reference '%s'" % [target, value])
        return true


    func _blocked(product_id: String) -> bool:
        return product_id == HORSE or _tables["products"][product_id]["initial_flow"] == "F"


    func _validate_placements(kind: String) -> bool:
        var table := kind + "_placements"
        var types := kind + "_types"
        for key in _tables[table]:
            if not _check_ref(table, key, "type_id", types) or not _check_ref(table, key, "city_id", "cities"):
                return false
            var type_id: String = _tables[table][key]["type_id"]
            if _tables[types][type_id]["status"] != "active":
                return _invalid(table, key, "type_id", "placement requires an active industry type")
        for type_id in _tables[types]:
            if _tables[types][type_id]["status"] == "active" and not groups[table].has(type_id):
                return _invalid(types, type_id, "status", "active type requires a placement")
        return true


    func _validate_base_outputs() -> bool:
        for key in _tables["base_outputs"]:
            if not _check_ref("base_outputs", key, "type_id", "base_types") or not _check_ref("base_outputs", key, "product_id", "products"):
                return false
            var output: Dictionary = _tables["base_outputs"][key]
            var status: String = _tables["base_types"][output["type_id"]]["status"]
            var is_grain: bool = output["type_id"] == GRAIN_TYPE
            if is_grain:
                if output["qty_per_B"] != null or not output["product_id"] in GRAIN_PRODUCTS:
                    return _invalid("base_outputs", key, "qty_per_B/product_id", "grain type requires the four grain products with blank quantities")
            elif output["qty_per_B"] == null and status != "dormant":
                return _invalid("base_outputs", key, "qty_per_B", "output quantity is required for active and held types")
            if status == "active" and _blocked(output["product_id"]):
                return _invalid("base_outputs", key, "product_id", "active output cannot use F products or horses")
        for key in _tables["base_types"]:
            var outputs: Array = groups["base_outputs"].get(key, [])
            if key == GRAIN_TYPE and outputs.size() != GRAIN_PRODUCTS.size():
                return _invalid("base_types", key, "type_id", "grain type must define all four grain products")
            if _tables["base_types"][key]["status"] == "active" and outputs.is_empty():
                return _invalid("base_types", key, "type_id", "active base type requires an output")
        for key in _tables["grain_outputs"]:
            var grain: Dictionary = _tables["grain_outputs"][key]
            var placement := _key([grain["city_id"], grain["type_id"]])
            if grain["type_id"] != GRAIN_TYPE or not _tables["base_placements"].has(placement):
                return _invalid("grain_outputs", key, "city_id/type_id", "override requires a grain placement")
            if not grain["product_id"] in GRAIN_PRODUCTS:
                return _invalid("grain_outputs", key, "product_id", "unknown grain in override")
        for placement in groups["base_placements"].get(GRAIN_TYPE, []):
            var key := _key([placement["city_id"], GRAIN_TYPE])
            var grains: Array = groups["grain_outputs"].get(key, [])
            if grains.size() != GRAIN_PRODUCTS.size() or absf(_total(grains, "qty_per_B") - 2.5) > EPSILON:
                return _invalid("base_placements", key, "type_id", "grain override requires four outputs totaling 2.5")
        return true


    func _validate_processing() -> bool:
        for key in _tables["recipe_inputs"]:
            var input: Dictionary = _tables["recipe_inputs"][key]
            if not _tables["recipes"].has(_key([input["type_id"], input["recipe_no"]])):
                return _invalid("recipe_inputs", key, "type_id/recipe_no", "unknown recipe")
            if not _check_ref("recipe_inputs", key, "product_id", "products"):
                return false
        for key in _tables["recipes"]:
            if not _check_ref("recipes", key, "type_id", "processing_types") or not _check_ref("recipes", key, "output_pid", "products"):
                return false
            var recipe: Dictionary = _tables["recipes"][key]
            if recipe["recipe_no"] > groups["recipes"][recipe["type_id"]].size():
                return _invalid("recipes", key, "recipe_no", "recipe numbers must be consecutive from 1")
            if not groups["recipe_inputs"].has(key):
                return _invalid("recipes", key, "recipe_no", "recipe requires at least one input")
        for key in _tables["recipe_shares"]:
            var share: Dictionary = _tables["recipe_shares"][key]
            var placement := _key([share["city_id"], share["type_id"]])
            var recipe_key := _key([share["type_id"], share["recipe_no"]])
            if not _tables["processing_placements"].has(placement):
                return _invalid("recipe_shares", key, "city_id/type_id", "unknown processing placement")
            if not _tables["recipes"].has(recipe_key):
                return _invalid("recipe_shares", key, "recipe_no", "unknown recipe")
            if share["share_pct"] > 0.0:
                if _blocked(_tables["recipes"][recipe_key]["output_pid"]):
                    return _invalid("recipe_shares", key, "recipe_no", "positive share uses an F product or horse as output")
                for input in groups["recipe_inputs"][recipe_key]:
                    if _blocked(input["product_id"]):
                        return _invalid("recipe_shares", key, "recipe_no", "positive share uses an F product or horse as input")
        for key in _tables["processing_placements"]:
            var shares: Array = groups["recipe_shares"].get(key, [])
            var type_id: String = _tables["processing_placements"][key]["type_id"]
            var recipes: Array = groups["recipes"].get(type_id, [])
            if shares.size() != recipes.size() or absf(_total(shares, "share_pct") - 100.0) > EPSILON:
                return _invalid("processing_placements", key, "type_id", "one share per recipe and a 100% total are required")
        return true


    func _validate_requirements() -> bool:
        for key in _tables["industry_requirements"]:
            var requirement: Dictionary = _tables["industry_requirements"][key]
            var type_id: String = requirement["type_id"]
            var type: Dictionary = _tables["base_types"].get(type_id, _tables["processing_types"].get(type_id, {}))
            if type.is_empty():
                return _invalid("industry_requirements", key, "type_id", "unknown industry type")
            if not _check_ref("industry_requirements", key, "product_id", "products"):
                return false
            if type["status"] == "active" and _blocked(requirement["product_id"]):
                return _invalid("industry_requirements", key, "product_id", "active requirement cannot use F products or horses")
        return true


    func _total(rows: Array, column: String) -> float:
        var total := 0.0
        for row in rows:
            total += row[column]
        return total


    static func _key(parts: Array) -> String:
        return ":".join(PackedStringArray(parts))
