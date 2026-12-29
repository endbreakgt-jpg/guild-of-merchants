import { readFileSync, writeFileSync, mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const root = new URL('../../', import.meta.url);
const source = 'others/specs/gom_phase4c02c_master_canonical_2026-12-07.txt';
const destination = new URL('data/economy_v1/', root);
const args = process.argv.slice(2);
if (args.length !== 1 || !['--write', '--check'].includes(args[0])) {
    throw new Error('Usage: node others/tests/gom_c02c_a_master_generate.mjs --write|--check');
}

const sections = new Map();
let section;
for (const line of readFileSync(new URL(source, root), 'utf8').split(/\r?\n/)) {
    if (/^\[\w+\]$/.test(line)) {
        section = [];
        const name = line.slice(1, -1);
        if (sections.has(name)) throw new Error(`Duplicate section: ${name}`);
        sections.set(name, section);
    } else if (line && section) {
        section.push(line.split(','));
    }
}

const files = new Map();
function copy(name) {
    files.set(name, sections.get(name));
}

function split(name, field, childName, childHeader, expand) {
    const [header, ...rows] = sections.get(name);
    const index = header.indexOf(field);
    if (index < 0) throw new Error(`Missing column: ${name}.${field}`);
    const withoutField = row => row.filter((_, column) => column !== index);
    files.set(name, [withoutField(header)]);
    files.set(childName, [childHeader.split(',')]);
    for (const row of rows) {
        if (row.length !== header.length) throw new Error(`Invalid row: ${name}: ${row}`);
        files.get(name).push(withoutField(row));
        if (row[index]) files.get(childName).push(...expand(row[index], row));
    }
}

const pairs = cell => cell.split(';').map(pair => {
    const values = pair.split(':');
    if (values.length !== 2) throw new Error(`Invalid pair: ${pair}`);
    return values;
});

for (const name of ['products', 'cities', 'consumer_profiles', 'processing_types', 'industry_requirements']) copy(name);
split('base_types', 'outputs_per_B', 'base_outputs', 'type_id,product_id,qty_per_B',
    (cell, row) => pairs(cell).map(pair => [row[0], ...pair]));
split('base_placements', 'grain_output_override_per_B', 'grain_outputs', 'city_id,type_id,product_id,qty_per_B',
    (cell, row) => pairs(cell).map(pair => [row[0], row[1], ...pair]));
split('recipes', 'inputs_per_output', 'recipe_inputs', 'type_id,recipe_no,product_id,qty_per_output',
    (cell, row) => pairs(cell).map(pair => [row[0], row[1], ...pair]));
split('processing_placements', 'recipe_share_pct', 'recipe_shares', 'city_id,type_id,recipe_no,share_pct',
    (cell, row) => cell.split('/').map((share, i) => [row[0], row[1], i + 1, share]));

const output = new Map();
for (const [name, rows] of files) {
    output.set(name + '.csv', rows.map(row => row.join(',')).join('\n') + '\n');
    // Godot ships the raw CSV rather than generating translation resources.
    output.set(name + '.csv.import', '[remap]\n\nimporter="keep"\n');
}
output.set('metadata.json', JSON.stringify({
    profile_id: 'economy_v1',
    schema_version: 1,
    source_design_sha: '1ea58aa48b4f71c560cd3e943042d2513a3fb059',
    source_design_path: source,
}, null, 2) + '\n');

if (args[0] === '--write') mkdirSync(destination, { recursive: true });
for (const [name, contents] of output) {
    const path = new URL(name, destination);
    if (args[0] === '--write') writeFileSync(path, contents);
    else if (readFileSync(path, 'utf8') !== contents) throw new Error(`Generated file differs: ${fileURLToPath(path)}`);
}
console.log(`${args[0]}: ${files.size} CSV tables + metadata and import settings`);
