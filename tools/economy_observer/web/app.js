"use strict";

const by = (id) => document.getElementById(id);
const NA = "未取得";
const landMode = () => meta.source_kind === "land_trial";
const variablePrice = () => landMode() || meta.source_kind === "d2a";
const nf = new Intl.NumberFormat("ja-JP", {maximumFractionDigits: 6});
const decimal = (value) => value === 0 || Math.abs(value) >= 0.000001 ? nf.format(value) : value.toExponential(3);
const shown = (value) => value == null ? NA : typeof value === "number" ? decimal(value) : String(value);
const value = (key) => by(key).value;
const percent = (ratio) => ratio == null ? NA : `${shown(100 * ratio)}%`;
const svgNS = "http://www.w3.org/2000/svg";
let meta, data, comparison, day, camera, drag, selectedActor;
let generation = 0, seriesGeneration = 0, timer = null, playing = false;

function element(tag, content) {
  const node = document.createElement(tag);
  if (content !== undefined) node.textContent = shown(content);
  return node;
}

function svg(tag, attributes = {}) {
  const node = document.createElementNS(svgNS, tag);
  for (const [key, val] of Object.entries(attributes)) node.setAttribute(key, val);
  return node;
}

function link(text, action) {
  const node = element("button", text);
  node.type = "button";
  node.className = "table-link";
  node.addEventListener("click", action);
  return node;
}

function selectOptions(select, options, selected = select.value) {
  select.replaceChildren(...options.map(([key, label]) => new Option(label, key)));
  if ([...select.options].some((o) => o.value === selected)) select.value = selected;
}

function table(parent, columns, rows, formatter = (row, key) => row[key], selected = () => false) {
  const wrap = element("div");
  wrap.className = "table-wrap";
  const grid = element("table"), head = element("thead"), headings = element("tr"), body = element("tbody");
  let direction = 1, active = "";
  for (const [key, label] of columns) {
    const th = element("th");
    th.scope = "col";
    th.append(link(label, () => {
      direction = active === key ? -direction : 1;
      active = key;
      for (const node of headings.children) node.removeAttribute("aria-sort");
      th.setAttribute("aria-sort", direction === 1 ? "ascending" : "descending");
      const sorted = [...rows].sort((a, b) => {
        if (a[key] == null || b[key] == null) return Number(a[key] == null) - Number(b[key] == null);
        const delta = typeof a[key] === "number" && typeof b[key] === "number" ? a[key] - b[key] :
          String(a[key]).localeCompare(String(b[key]), "ja", {numeric: true});
        return direction * delta;
      });
      fill(sorted);
    }));
    headings.append(th);
  }
  function fill(records) {
    body.replaceChildren(...records.map((row) => {
      const tr = element("tr");
      if (selected(row)) tr.className = "selected-row";
      for (const [key] of columns) {
        const td = element("td"), cell = formatter(row, key);
        if (cell instanceof Node) td.append(cell);
        else td.textContent = shown(cell);
        tr.append(td);
      }
      return tr;
    }));
  }
  head.append(headings);
  grid.append(head, body);
  wrap.append(grid);
  parent.append(wrap);
  fill(rows);
}

function disclosure(parent, title, content) {
  const details = element("details");
  details.append(element("summary", title), content);
  parent.append(details);
  return details;
}

async function fetchJSON(path, params) {
  const url = params ? `${path}?${new URLSearchParams(params)}` : path;
  const response = await fetch(url);
  const document = await response.json();
  if (!response.ok) throw new Error(document.error);
  return document;
}

function controls() {
  const period = meta.kind === "aggregate";
  const current = value("compare");
  by("date").textContent = period ? `Day ${meta.start}–${meta.end}（${meta.period}日集計）` :
    `Day ${day} / ${meta.end}（経過 ${day - meta.start}日）`;
  by("prev").disabled = period || day <= meta.start;
  by("next").disabled = period || day >= meta.end;
  by("day").disabled = period;
  by("play").disabled = period || meta.start === meta.end;
  by("speed").disabled = period;
  by("compare").disabled = period;
  by("day").value = day;
  by("compare").value = current;
  by("play").textContent = playing ? "停止" : "再生";
}

function pause() {
  playing = false;
  clearTimeout(timer);
  controls();
}

function request() {
  return {run: meta.run_id, city: value("city"), product: value("product"), group: value("group")};
}

async function selectDay(next) {
  day = Math.max(meta.start, Math.min(meta.end, next));
  await loadDay();
}

function filterProducts() {
  const term = value("search").trim().toLowerCase();
  const current = value("product");
  selectOptions(by("product"), Object.entries(meta.products)
    .filter(([pid, product]) => `${pid} ${product.name}`.toLowerCase().includes(term) || pid === current)
    .map(([pid, product]) => [pid, `${product.name} · ${pid}`]));
}

function choose(id, key) {
  if (id === "product") {
    by("search").value = "";
    filterProducts();
  }
  by(id).value = key;
  loadDay();
}

function refreshPlacements() {
  const entries = data.industry ? Object.keys(data.industry.equipment) :
    data.equipment ? data.equipment.map((r) => r.placement) :
      [...new Set(Object.keys(data.checkpoint?.maintenance ?? {}).map((k) => k.split(":").slice(0, 2).join(":")))];
  if (!entries.length && value("placement").startsWith(data.city + ":")) return;
  selectOptions(by("placement"), entries.length ? entries.map((key) => [key, key.split(":")[1]]) : [["", NA]]);
}

async function loadDay() {
  const token = ++generation;
  const requestParams = request();
  const compare = value("compare");
  controls();
  by("notice").textContent = `Day ${day} 読込中`;
  try {
    const [snapshot, previous] = await Promise.all([
      fetchJSON("/api/day", {...requestParams, day}),
      compare ? fetchJSON("/api/day", {...requestParams, day: compare}) : null,
    ]);
    if (token !== generation) return;
    data = snapshot;
    comparison = previous;
    refreshPlacements();
    render();
    const warning = meta.complete ? "" : `部分記録。Day ${meta.end + 1}～${meta.expected_end}または期末情報は未取得。 `;
    const priceMode = variablePrice() ? "D-2a 閉鎖試験・可変価格" : (meta.price_policy ? "D-1 固定価格" : "4表集計・価格政策不明");
    by("notice").textContent = warning + (landMode() ?
      "確定日記録の再生。価格形成時点と輸送後の在庫を別表示。水運・外部交易は対象外。" :
      priceMode + "・固定資金。NPC・注文・輸送・水運・外部交易・実決済は未接続。開発観測用。");
  } catch (error) {
    if (token !== generation) return;
    pause();
    by("notice").textContent = `表示更新に失敗しました。${error.message}。画面は直前の取得結果です。`;
  }
}

function cityName(city) {
  return meta.cities[city]?.name ?? city;
}

function productName(product) {
  return `${meta.products[product]?.name ?? product} · ${product}`;
}

function metric(city, selected = data) {
  const row = selected.markets.find((r) => r.city === city && r.product === selected.product);
  const balances = selected.source?.funds;
  switch (value("layer")) {
    case "group": return selected.layer[city]?.group ?? {value: null, status: NA};
    case "equipment": {
      const equipment = selected.layer[city]?.equipment;
      return {value: equipment ? Object.values(equipment).filter((v) => v < 1 - 1e-9).length : null, status: NA};
    }
    case "private": return {value: balances?.private[city], status: NA};
    case "public": return {value: balances?.public[city], status: NA};
    case "price":
    case "ratio": {
      const amount = value("layer") === "price" ? row.price_info.mid : row.price_info.ratio;
      return {value: amount, status: row.market_status === "登録済み" ? NA : row.market_status};
    }
    case "delta": return {value: row.qty == null ? null : row.qty - row.nominal.target, status: row.qty_status};
    default: return {value: row.qty, status: row.qty_status};
  }
}

function priceColor(ratio) {
  return ratio < 1 ? "positive" : ratio > 1 ? "negative" : "middle";
}

const layers = {
  qty: ["個", "0＝赤、0超～1未満＝黄、1以上＝緑", (v) => v === 0 ? "negative" : v < 1 ? "middle" : "positive"],
  delta: ["個", "負＝赤、0＝黄、正＝緑", (v) => v < 0 ? "negative" : v === 0 ? "middle" : "positive"],
  group: ["%", "50%未満＝赤、50～95%未満＝黄、95%以上＝緑", (v) => v < .5 ? "negative" : v < .95 ? "middle" : "positive"],
  equipment: ["配置", "係数1未満が0＝緑、1～3＝黄、4以上＝赤", (v) => v === 0 ? "positive" : v < 4 ? "middle" : "negative"],
  price: ["G/個", "中値の基準価格比で着色（1未満＝緑、1＝黄、1超＝赤）", priceColor],
  ratio: ["倍", "中値 ÷ 基準価格（1未満＝緑、1＝黄、1超＝赤）", priceColor],
  public: ["G", "都市口座あり＝緑", () => "positive"],
  private: ["G", "都市口座あり＝緑", () => "positive"],
};

function mapCamera() {
  by("map").setAttribute("viewBox", camera.join(" "));
}

function resetCamera() {
  camera = [0, 0, meta.map.width, meta.map.height];
  mapCamera();
}

function zoom(factor) {
  const [x, y, width, height] = camera;
  const next = Math.max(meta.map.width / 10, Math.min(meta.map.width * 1.5, width * factor));
  const ratio = next / width;
  camera = [x + (width - next) / 2, y + height * (1 - ratio) / 2, next, height * ratio];
  mapCamera();
}

function renderMap() {
  const map = by("map");
  const {positions, width, height, waypoints} = meta.map;
  const background = svg("image", {href: "/map.png", width, height});
  map.replaceChildren(background);
  for (const route of meta.routes) {
    const points = [positions[route.from], ...(waypoints[route.route_id] ?? []), positions[route.to]];
    map.append(svg("polyline", {points: points.map((p) => p.join(",")).join(" "), class: "road"}));
  }
  const layer = value("layer"), [unit, legend, color] = layers[layer];
  const phase = layer === "price" || layer === "ratio" ?
    (meta.kind === "aggregate" ? "期末" : data.day === meta.start ? "初期" : "日終") + " · " : "";
  by("legend").textContent = phase + unit + " · " + legend +
    "。灰＝未取得・対象外・市場なし。青枠＝港。" + (landMode() ?
      " NPCは円＝物流、ひし形＝利益型、塗りなし＝空荷、破線＝待機。記録済み実脚の日次位置を地図上で表示します。" :
      " 道路は地理情報（輸送は未接続）。");
  for (const city of Object.keys(positions)) {
    const [cx, cy] = positions[city];
    const record = metric(city);
    const label = record.value == null ? record.status : layer === "group" ? percent(record.value) : shown(record.value);
    const colorValue = layer === "price" ? metricRatio(city) : record.value;
    if (meta.ports[city]) map.append(svg("circle", {cx, cy, r: 85, class: "port"}));
    const marker = svg("circle", {cx, cy, r: 62, class: `marker ${record.value == null ? "missing" : color(colorValue)} ${city === data.city ? "selected" : ""}`});
    const tip = svg("title");
    tip.textContent = `${cityName(city)} · ${label}`;
    marker.append(tip);
    marker.addEventListener("click", () => { if (!drag?.moved) choose("city", city); });
    const name = svg("text", {x: cx + 76, y: cy - 4, "font-size": 91});
    const metricLabel = svg("text", {x: cx + 76, y: cy + 86, "font-size": 71});
    name.textContent = cityName(city);
    metricLabel.textContent = label;
    map.append(marker, name, metricLabel);
  }
  if (landMode() && by("show-npc").checked) renderActorMarkers(map);
}

function actorPosition(row) {
  const {positions, waypoints} = meta.map;
  if (!row.enroute) return positions[row.city];
  if (!row.leg) return null;
  const {src, dst, route, progress} = row.leg;
  const road = meta.routes.find((candidate) => candidate.route_id === route);
  const bends = waypoints[route] ?? [];
  const path = [positions[src], ...(road.from === src ? bends : [...bends].reverse()), positions[dst]];
  const lengths = path.slice(1).map((p, i) => Math.hypot(p[0] - path[i][0], p[1] - path[i][1]));
  let offset = progress * lengths.reduce((sum, length) => sum + length, 0);
  for (let i = 0; i < lengths.length; i++) {
    if (!lengths[i]) continue;
    if (offset <= lengths[i]) return path[i].map((v, j) => v + (path[i + 1][j] - v) * offset / lengths[i]);
    offset -= lengths[i];
  }
  return positions[dst];
}

function selectActor(row) {
  selectedActor = row.id;
  if (!row.enroute && row.city !== value("city")) choose("city", row.city);
  else { renderMap(); renderActors(); }
}

function renderActorMarkers(map) {
  const colocated = new Map();
  for (const row of data.land.actors) {
    const position = actorPosition(row);
    if (!position) continue;
    const key = position.join(",");
    const count = colocated.get(key) ?? 0;
    colocated.set(key, count + 1);
    const [x, y] = row.enroute ? position : [position[0] - 55 + (count % 4) * 87, position[1] - 92 - Math.floor(count / 4) * 87];
    const marker = row.role === "profit" ? svg("polygon", {points: `${x},${y-37} ${x+37},${y} ${x},${y+37} ${x-37},${y}`}) :
      svg("circle", {cx: x, cy: y, r: 38});
    marker.setAttribute("class", `npc-marker ${row.role} ${row.state} ${row.used === 0 ? "empty" : ""} ${row.id === selectedActor ? "chosen" : ""}`);
    marker.dataset.actor = row.id;
    marker.setAttribute("tabindex", "0");
    marker.setAttribute("role", "button");
    marker.setAttribute("aria-label", row.id);
    const caption = svg("title");
    caption.textContent = `${row.id} · ${row.leg ? cityName(row.leg.src) + " → " + cityName(row.leg.dst) : cityName(row.city)}`;
    marker.append(caption);
    marker.addEventListener("click", () => { if (!drag?.moved) selectActor(row); });
    marker.addEventListener("keydown", (event) => {
      if (event.key === "Enter" || event.key === " ") { event.preventDefault(); selectActor(row); }
    });
    map.append(marker);
  }
}

function renderActors() {
  if (!landMode()) return;
  const panel = by("npc-body"), rows = data.land.actors;
  panel.replaceChildren(element("p", rows[0]?.coverage === "all" ? "全NPCの記録" :
    rows.length ? "利益型の限定位置 (summary)。全物流NPCと未記録の実脚は未取得。" : "この日のNPC状態は未取得。"));
  if (!rows.length) return;
  table(panel, [["id", "NPC"], ["role", "種別"], ["city", "所在 / 出発地"], ["leg", "実脚・進捗"],
    ["state", "状態"], ["used", "使用容量"], ["cap", "容量上限"], ["cash", "現金（G）"]], rows, (row, key) => {
    if (key === "id") return link(row.id, () => selectActor(row));
    if (key === "role") return row.role === "logistics" ? "物流" : "利益型";
    if (key === "city") return cityName(row.city);
    if (key === "leg") return row.leg ? `${cityName(row.leg.src)} → ${cityName(row.leg.dst)} / Day ${row.leg.departure}–${row.leg.arrival} / ${percent(row.leg.progress)}` :
      row.enroute ? NA : "対象外";
    if (key === "state") return {travel: "移動中", stationary: "停留", waiting: "待機"}[row.state];
    return row[key];
  }, (row) => row.id === selectedActor);
  const chosen = rows.find((row) => row.id === selectedActor);
  if (chosen) {
    detailsTable(panel, `${chosen.id} 貨物（商品単位）`, chosen.cargo ?? {状態: NA}).open = true;
    if (chosen.carrier_job) detailsTable(panel, "記録された業務・実脚", chosen.carrier_job);
  }
}

function metricRatio(city) {
  return data.markets.find((row) => row.city === city && row.product === data.product).price_info.ratio;
}

function selectedMarket(snapshot = data) {
  return snapshot.markets.find((r) => r.city === snapshot.city && r.product === snapshot.product);
}

function nominalBalance(row) {
  const {s, i, h, b, p} = row.nominal;
  return s - i - h - b - p;
}

function groupRate(snapshot) {
  return snapshot.layer[snapshot.city]?.group?.value;
}

function equipmentValue(snapshot) {
  const code = value("placement");
  return snapshot.industry?.equipment[code] ?? snapshot.equipment?.find((r) => r.placement === code)?.ending;
}

function renderQuick() {
  const selected = selectedMarket();
  by("focus").textContent = `${cityName(data.city)} · ${productName(data.product)}`;
  const panel = by("quick-body");
  const funds = data.source?.funds;
  const basis = selected.reference_status === "固定相場" ? "固定相場 mid/bid/ask" : selected.reference_status === "基準価格" ? "基準価格" : "マスター参考価格";
  const price = selected.price_info;
  panel.replaceChildren(
    element("p", `${selected.market_status} · 在庫 ${selected.qty == null ? selected.qty_status : shown(selected.qty) + " 個"} / 基準 ${shown(selected.nominal.target)} 個`),
    element("p", `定格純収支 ${shown(nominalBalance(selected))} 個/日`),
    element("p", `${basis} ${selected.reference == null ? "対象外" : shown(selected.reference) + " G/個"}`),
    element("p", `民間 ${shown(funds?.private[data.city])} G · 公共 ${shown(funds?.public[data.city])} G`),
    element("p", `生活群 ${meta.groups[data.group]} · ${groupRate(data) == null ? (data.layer[data.city]?.group?.status ?? NA) : percent(groupRate(data))}`),
    element("p", `設備係数 ${shown(equipmentValue(data))}`)
  );
  if (variablePrice()) renderPriceDetails(panel, price, selected.market_status);
  if (data.source) {
    panel.append(element("p", `原本 ${meta.sources[0].file}:${data.source.line} · 最大収支残差 ${shown(data.source.residual)} 個`));
    if (data.source.digest) disclosure(panel, "日次状態 digest", element("pre", data.source.digest));
  }
  if (data.checkpoint) panel.append(element("p", `チェックポイント原本行 ${data.checkpoint.line}`));
  if (selected.line) panel.append(element("p", `集計 markets.csv 原本行 ${selected.line}`));
  const comparePanel = by("compare-body");
  comparePanel.replaceChildren();
  if (!comparison) return;
  const old = selectedMarket(comparison);
  const measures = [
    ["在庫（個）", selected.qty, old.qty],
    ["在庫偏差（個）", selected.qty == null ? null : selected.qty - selected.nominal.target, old.qty == null ? null : old.qty - old.nominal.target],
    ["生活群充足（%）", groupRate(data) == null ? null : 100 * groupRate(data), groupRate(comparison) == null ? null : 100 * groupRate(comparison)],
    ["設備係数", equipmentValue(data), equipmentValue(comparison)],
    ["民間（G）", funds?.private[data.city], comparison.source?.funds.private[data.city]],
    ["公共（G）", funds?.public[data.city], comparison.source?.funds.public[data.city]],
  ];
  measures.push(...[["mid", "中値（G/個）"], ["ratio", "中値 / 基準価格（倍）"],
    ...(variablePrice() ? [["opening_mid", "日初中値（G/個）"], ["bid", "売却気配（G/個）"],
      ["ask", "購入気配（G/個）"], ["local_target", "局所目標価格（G/個）"]] : [])]
    .map(([key, label]) => [label, price[key], old.price_info[key]]));
  comparePanel.append(element("h3", "二時点比較"));
  table(comparePanel, [["metric", "指標"], ["before", `Day ${comparison.day}`], ["after", `Day ${data.day}`], ["diff", "差"]], measures.map(
    ([metric, after, before]) => ({metric, after, before, diff: after == null || before == null ? null : after - before})
  ));
}

const priceColumns = [
  ["price_class", "価格分類"], ["base", "基準価格"], ["opening_mid", "日初中値"], ["mid", "日終/初期中値"],
  ["ratio", "中値倍率（倍）"], ["bid", "売却気配"], ["ask", "購入気配"], ["local_target", "局所目標価格"],
  ["spread", "スプレッド（%）"], ["ema", "不足EMA（比率）"], ["move_pct", "日初比変動（%）"],
  ["pricing_qty", "価格用在庫（個）"], ["local_floor", "局所目標が下限"], ["mid_floor", "中値が下限"],
];

function priceCell(key, value) {
  if (value == null) return NA;
  if (key === "spread") return percent(value);
  if (key === "move_pct") return shown(value) + "%";
  if (typeof value === "boolean") return value ? "該当" : "非該当";
  return value;
}

function renderPriceDetails(panel, price, status) {
  const labels = Object.fromEntries(priceColumns);
  if (price.mid == null) {
    panel.append(element("p", "実相場 " + (status === "登録済み" ? NA : status)));
    return;
  }
  const descriptions = {
    initial_checkpoint: landMode() ? "初期チェックポイントの中値" : "初期チェックポイント（気配値・幅はEMAから導出）",
    final_checkpoint: landMode() ? "期末チェックポイントの中値" : "期末チェックポイント（中値・EMA）",
    after_land_commit: "輸送後の市場記録。価格形成時点の行は未取得。",
    after_core_commit: "当日記録（日初中値は生活需要の価格入力）",
    aggregate: "集計期末（中値は期末倍率×基準価格で導出）",
  };
  panel.append(element("p", descriptions[price.phase]),
    element("p", `中値 ${shown(price.mid)} G/個 · 基準比 ${shown(price.ratio)}倍 · 日初 ${shown(price.opening_mid)}`),
    element("p", `売却気配 ${shown(price.bid)} / 購入気配 ${shown(price.ask)} G/個`));
  const values = Object.fromEntries(priceColumns.map(([key]) => [key, priceCell(key, price[key])]));
  detailsTable(panel, `価格明細（G/個・比率・原本行 ${price.line}）`, values, labels);
  if (price.stats) detailsTable(panel, "価格の期間集計", price.stats, {
    empty_days: "空日数", surplus_days: "在庫超過日数", floor_target_days: "局所目標下限日数",
    max_daily_move_pct_base: "最大日変動（絶対差÷基準価格、%）", end_mid_ratio: "期末中値倍率",
    end_stock: "期末在庫（個）", end_ema: "期末不足EMA", target_units: "基準在庫（個）",
    end_floor_target: "期末局所目標下限フラグ", end_empty: "期末空フラグ",
  });
}

const flowLabels = {
  opening: "期首", closing: "期末", correction: "丸め補正", incoming: "入荷", base_output: "基礎出力",
  processing_output: "加工出力", processing_input: "加工投入", maintenance_used: "維持使用",
  supplement_used: "補助使用", current_normal_used: "生活通常", current_substitute_used: "生活代替",
  deferred_normal_used: "延期通常返済", deferred_substitute_used: "延期代替返済",
  business_used: "事業使用", public_used: "公共使用", business_unmet: "事業未充足", public_unmet: "公共未充足",
};

function detailsTable(parent, title, object, labels = {}) {
  const section = element("div");
  table(section, [["field", "項目"], ["amount", "値"]], Object.entries(object).map(([key, amount]) => ({
    field: labels[key] ?? key, amount: typeof amount === "object" && amount !== null ? JSON.stringify(amount) : amount,
  })));
  return disclosure(parent, title, section);
}

function productSummary(row) {
  const prices = Object.fromEntries(priceColumns.map(([key]) => [key, row.price_info[key]]));
  return {...row, name: productName(row.product), city_name: cityName(row.city), ...row.nominal, ...prices,
    balance: nominalBalance(row), delta: row.qty == null ? null : row.qty - row.nominal.target,
    actual_supply: row.observed?.base_output != null || row.summary ? (row.observed ?? row.summary).base_output +
      (row.observed ?? row.summary).processing_output : null,
    actual_use: row.observed?.opening != null || row.summary ? meta.flow_fields.slice(6).reduce(
      (sum, key) => sum + (row.observed ?? row.summary)[key], 0) : null};
}

function renderMarkets() {
  const productPanel = by("product-body"), cityPanel = by("city-body");
  productPanel.replaceChildren();
  cityPanel.replaceChildren();
  const productRows = data.markets.filter((r) => r.product === data.product).map(productSummary);
  const cityRows = data.markets.filter((r) => r.city === data.city).map(productSummary);
  const selected = selectedMarket();
  const active = productRows.filter((r) => r.qty != null);
  const item = meta.products[data.product];
  if (active.length) {
    const total = active.reduce((sum, r) => sum + r.qty, 0);
    productPanel.append(element("p", `取得行の同一商品合計 ${shown(total)} 個 · 基準評価 ${shown(total * item.base)} G · 容量 ${item.size == null ? "対象外" : shown(total * item.size)}`));
  }
  const unit = meta.kind === "aggregate" ? "期間累計・期末在庫（個）" : landMode() ? "当日輸送前の物量（個）" : "当日実績・終値（個）";
  productPanel.append(element("p", `定格 S供給 / I原料 / H生活 / B事業・維持・補助 / P公共（個/日）。${unit}。`));
  if (variablePrice()) productPanel.append(element("p", "価格はG/個。売却・購入は観測気配。局所目標下限と平滑後の中値下限は別々に表示します。"));
  const columns = [["market_status", "市場"], ["qty", "在庫"], ["target", "基準在庫"], ["delta", "在庫偏差"],
    ...(variablePrice() ? priceColumns : []),
    ["s", "S"], ["i", "I"], ["h", "H"], ["b", "B"], ["p", "P"], ["balance", "定格純収支"],
    ["actual_supply", "実出力"], ["actual_use", "実使用"], ["reference", "価格 G/個"], ["reference_status", "価格区分"]];
  const formatter = (row, key) => {
    if (key === "city_name") return link(row.city_name, () => choose("city", row.city));
    if (key === "name") return link(row.name, () => choose("product", row.product));
    if (key === "qty") return row.qty ?? row.qty_status;
    if (variablePrice() && priceColumns.some(([column]) => column === key)) return priceCell(key, row[key]);
    return row[key];
  };
  table(productPanel, [["city_name", "都市"], ...columns], productRows, formatter, (r) => r.city === data.city);
  table(cityPanel, [["name", "商品"], ...columns], cityRows, formatter, (r) => r.product === data.product);
  const flow = selected.summary ?? selected.observed;
  if (flow) {
    const labels = selected.summary ? [...meta.flow_fields.slice(3), "business_unmet", "public_unmet"] : meta.flow_fields;
    const values = Object.fromEntries(labels.filter((key) => key in flow).map((key) => [key, flow[key]]));
    if (Object.keys(values).length) detailsTable(cityPanel, `選択市場の物量明細（${unit}）`, values, flowLabels).open = true;
  }
  if (!flow || (!selected.summary && !("opening" in flow))) cityPanel.append(element("p", "日次物量明細は未取得。"));
  if (data.service) {
    const section = element("div");
    const rows = Object.entries(data.service).filter(([, r]) => r.product === data.product).map(([key, r]) => ({key, ...r}));
    if (rows.length) {
      table(section, [["key", "要求ID"], ["kind", "区分"], ["desired", "要求"], ["used", "使用"], ["unmet", "未充足"]], rows);
      disclosure(cityPanel, "選択商品の事業・公共サービス（個）", section);
    }
  }
}

function renderHousehold() {
  const panel = by("household-body");
  panel.replaceChildren();
  if (!data.classes) {
    panel.append(element("p", "生活群の当日充足・代替・延期返済は未取得。"));
    if (data.checkpoint) detailsTable(panel, "チェックポイントの記録済み延期残", data.checkpoint.deferred);
    return;
  }
  const aggregate = meta.kind === "aggregate";
  const group = value("group"), tier = value("tier");
  const all = data.classes.map((row) => {
    if (aggregate) return {...row, u: row.desired, substituted: row.substitute, closing: row.deferred};
    const [city, g, t] = row.address.split(":");
    return {...row, city, group: g, tier: t};
  });
  const shownGroups = all.filter((r) => r.group === group && (!tier || r.tier === tier))
    .map((row) => ({...row, rate: row.u ? (row.normal + row.substituted) / row.u : null}));
  panel.append(element("p", `${meta.groups[group]} · ${aggregate ? "期間累計、延期残のみ期末" : "当日実績"}（群内充足）`));
  if (variablePrice()) panel.append(element("p", aggregate ?
    "調整希望は日初中値で計算した日別希望の累計。基準希望と価格指数の期間明細は未取得。" :
    "当日消費の希望は日初中値から算出。日終中値は翌処理日の価格入力です。"));
  table(panel, [["tier", "階層"], ...(!aggregate ? [["u0", "基準希望"], ["index", "価格指数"]] : []), ["u", "調整希望"], ["rate", "現在充足率"], ["normal", "通常"], ["substituted", "代替"],
    ["unmet", "未充足"], ["repaid", "延期返済"], ["accrued", "延期繰入"], ["closing", "延期残"]], shownGroups,
  (row, key) => key === "rate" ? row.rate == null ? "対象外" : percent(row.rate) : row[key]);
  const classes = element("div");
  table(classes, (aggregate ? ["group", "tier", ...metaAggregateGroupFields()] : meta.classes)
    .map((key) => [key, key]), aggregate ? all : data.classes);
  disclosure(panel, "全生活群・階層の原本列", classes);
  if (data.desired) detailsTable(panel, "選択商品の生活希望と延期返済希望（個）", {
    desired: data.desired[data.product],
    repayment: data.repayment[data.product],
  }, {desired: "当日希望", repayment: "延期返済希望"});
  const lots = data.lots.filter((r) => !tier || r.tier === tier);
  const relevant = lots.filter((r) => r.city === data.city && r.group === group);
  const productLots = lots.filter((r) => data.product === r.source || data.product === r.target);
  const lotColumns = [["city", "都市"], ["group", "群"], ["tier", "階層"], ["phase", "段階"], ["source", "代替元"],
    ["target", "代替先"], ["fulfillment", "充足"], ["quantity", "数量（個）"]];
  const format = (row, key) => {
    if (key === "source" || key === "target") return link(productName(row[key]), () => choose("product", row[key]));
    if (key === "city") return link(cityName(row.city), () => choose("city", row.city));
    if (key === "phase") return row.phase === "current" ? "当日" : "延期返済";
    return row[key];
  };
  for (const [label, rows] of [["選択都市・群の代替明細", relevant], ["選択商品の全都市の代替元・先", productLots]]) {
    const section = element("div");
    if (rows.length) table(section, lotColumns, rows, format);
    else section.append(element("p", "該当する記録は0件。"));
    disclosure(panel, label, section);
  }
}

function metaAggregateGroupFields() {
  return ["desired", "normal", "substitute", "unmet", "repaid", "accrued", "lost", "decay", "discarded", "deferred", "line"];
}

function renderIndustry() {
  const panel = by("industry-body");
  panel.replaceChildren(element("p", "記録上の関連を、配置 → 要求資材 → 同日の地域在庫の順に確認できます。調達物流はD-1で未接続。"));
  if (data.equipment) {
    table(panel, [["placement", "配置"], ["mean", "期間平均"], ["minimum", "最小"], ["ending", "期末"], ["line", "原本行"]], data.equipment,
      (r, k) => k === "placement" ? link(r.placement, () => choose("placement", r.placement)) : r[k],
      (r) => r.placement === value("placement"));
  }
  if (!data.industry) {
    panel.append(element("p", "日次配置・原料・維持・補助の要求実績は未取得。"));
    if (data.checkpoint) detailsTable(panel, "記録された維持周期の状態", data.checkpoint.maintenance);
    return;
  }
  const placement = value("placement");
  const {industry} = data;
  const entries = Object.entries(industry.equipment).map(([key, coefficient]) => {
    const stopped = Object.entries(industry.recipes).filter(([id, row]) => id.startsWith(key + ":") && row.nominal > 0 && row.output <= 1e-9).length;
    return {key, coefficient, stopped};
  });
  table(panel, [["key", "配置"], ["coefficient", "係数"], ["stopped", "停止レシピ枠"]], entries,
    (row, key) => key === "key" ? link(row.key, () => choose("placement", row.key)) : row[key],
    (row) => row.key === placement);
  if (!placement) return;
  panel.append(element("h3", `${placement} · Day ${data.day} · 原本行 ${data.source.line}`));
  const materials = [];
  const recipes = [];
  function addMaterial(id, kind, pid, row) {
    materials.push({id, kind, pid, ...row});
  }
  for (const [id, row] of Object.entries(industry.recipes)) {
    if (!id.startsWith(placement + ":")) continue;
    recipes.push({id, ...row, rate: row.nominal === 0 ? null : row.output / row.nominal});
    for (const [pid, amounts] of Object.entries(row.inputs)) addMaterial(id, "加工原料", pid, amounts);
  }
  for (const [kind, label] of [["maintenance", "維持"], ["supplements", "補助"]]) {
    for (const [id, row] of Object.entries(industry[kind])) {
      if (id.startsWith(placement + ":")) addMaterial(id, label, id.split(":")[2], row);
    }
  }
  const base = industry.base[placement];
  if (base) {
    const output = Object.entries(base.nominal_outputs).map(([pid, nominal]) => ({
      pid, nominal, actual: base.outputs[pid], rate: nominal ? base.outputs[pid] / nominal : null,
    }));
    table(panel, [["pid", "基礎出力"], ["nominal", "定格"], ["actual", "実績"], ["rate", "実績/定格"]],
      output, (row, key) => key === "pid" ? link(productName(row.pid), () => choose("product", row.pid)) : row[key]);
    panel.append(element("p", `基礎生産率 ${shown(base.rate)} · 補助係数 ${shown(base.supplement_fraction)}`));
  }
  if (recipes.length) {
    table(panel, [["id", "レシピ"], ["product_id", "出力商品"], ["nominal", "定格"], ["desired", "要求"],
      ["output", "実績"], ["rate", "実績/定格"], ["input_fraction", "原料係数"]], recipes,
    (row, key) => key === "product_id" ? link(productName(row[key]), () => choose("product", row[key])) :
      key === "rate" && row.rate == null ? "対象外" : row[key]);
  }
  panel.append(element("p", "要求・割当・使用・不足は個。資材名を選ぶと商品別24都市表で在庫・定格純収支を確認できます。"),
    link("商品別・24都市表へ", () => by("product-body").scrollIntoView({block: "start"})));
  if (materials.length) {
    table(panel, [["kind", "用途"], ["pid", "資材"], ["desired", "要求"], ["allocated", "割当"],
      ["used", "使用"], ["unmet", "不足"], ["remaining", "周期残"], ["next_due_day", "次期限"], ["id", "根拠ID"]],
    materials, (row, key) => key === "pid" ? link(productName(row.pid), () => choose("product", row.pid)) :
      row[key] ?? "対象外");
    const detail = element("div");
    for (const row of materials) detailsTable(detail, `${row.kind} ${productName(row.pid)} · ${row.id}`, row);
    disclosure(panel, "要求の原本列", detail);
  } else panel.append(element("p", "記録された資材要求は0件。"));
}

const seriesLabels = {
  qty: "在庫", target: "基準在庫", base: "基準価格", mid: "日終/初期中値", opening_mid: "日初中値",
  bid: "売却気配", ask: "購入気配", local_target: "局所目標価格",
  group: "生活群充足率（%）", equipment: "配置設備係数", private: "民間資金", public: "公共資金",
};

function plotSeries(records, keys) {
  const values = records.flatMap((row) => keys.map((key) => row[key]).filter((amount) => amount != null));
  const min = Math.min(...values), max = Math.max(...values);
  const chart = svg("svg", {viewBox: "0 0 850 190", class: "chart", role: "img", "aria-label": "日別観測値の折れ線"});
  const x = (d) => 74 + 720 * (d - meta.start) / Math.max(1, meta.end - meta.start);
  const y = (v) => min === max ? 85 : 155 - 125 * (v - min) / (max - min);
  const cursor = svg("line", {x1: x(day), x2: x(day), y1: 20, y2: 155, class: "cursor"});
  chart.append(cursor);
  for (const [index, key] of keys.entries()) {
    let path = "", previous = false;
    for (const row of records) {
      const amount = row[key];
      if (amount == null) {
        previous = false;
        continue;
      }
      path += `${previous ? "L" : "M"}${x(row.day)},${y(amount)} `;
      previous = true;
      chart.append(svg("circle", {cx: x(row.day), cy: y(amount), r: row.day === day ? 4 : 1.4,
        class: "trace-" + index}));
    }
    chart.prepend(svg("path", {d: path, class: "trace-" + index}));
  }
  for (const [left, top, label] of [[8, 35, shown(max)], [8, 155, shown(min)], [74, 178, "Day " + meta.start],
    [740, 178, "Day " + meta.end]]) {
    const text = svg("text", {x: left, y: top});
    text.textContent = label;
    chart.append(text);
  }
  return chart;
}

async function renderSeries() {
  const token = ++seriesGeneration;
  const panel = by("history");
  if (meta.kind === "aggregate") {
    panel.replaceChildren(element("p", "日次時系列は未取得。集計期間の累計と期末値を表示しています。"));
    return;
  }
  const key = value("series");
  const selection = request();
  const placement = value("placement");
  const cacheKey = JSON.stringify({...selection, placement});
  try {
    if (renderSeries.cached?.key !== cacheKey) panel.replaceChildren(element("p", "時系列を読込中"));
    const rows = renderSeries.cached?.key === cacheKey ? renderSeries.cached.rows :
      await fetchJSON("/api/series", {...selection, placement});
    if (token !== seriesGeneration) return;
    renderSeries.cached = {key: cacheKey, rows};
    const records = key === "group" ? rows.map((row) => ({...row, group: row.group == null ? null : row.group * 100})) : rows;
    const values = records.flatMap((row) => row[key] == null ? [] : [row[key]]);
    if (!values.length) {
      panel.replaceChildren(element("p", NA));
      return;
    }
    const keys = key === "mid" ? ["mid", "base", "opening_mid", "bid", "ask", "local_target"] :
      key === "qty" ? ["qty", "target"] : [key];
    const legend = element("div");
    legend.className = "chart-legend";
    for (const [index, field] of keys.entries()) {
      const label = element("span", seriesLabels[field]);
      label.className = "trace-" + index;
      legend.append(label);
    }
    panel.replaceChildren(element("p", `取得 ${values.length}/${records.length}日 · 最小 ${shown(Math.min(...values))} / 最大 ${shown(Math.max(...values))}`),
      legend, plotSeries(records, keys));
    const raw = element("div");
    const proof = key === "mid" ? [["price_phase", "価格時点"], ["price_line", "価格原本行"]] : [["line", "原本行"]];
    table(raw, [["day", "日"], ...keys.map((field) => [field, seriesLabels[field]]), ...proof], records,
      (row, column) => column === "day" ? link("Day " + row.day, () => selectDay(row.day)) : row[column]);
    disclosure(panel, "日付・値・原本行", raw);
  } catch (error) {
    if (token === seriesGeneration) panel.replaceChildren(element("p", error.message));
  }
}

function render() {
  renderMap();
  renderQuick();
  renderMarkets();
  renderHousehold();
  renderIndustry();
  renderActors();
  renderSeries();
}

async function playback() {
  if (!playing) return;
  await selectDay(day + 1);
  if (day >= meta.end) pause();
  if (playing) timer = setTimeout(playback, Number(value("speed")));
}

async function initialize() {
  try {
    meta = await fetchJSON("/api/meta");
    if (meta.empty) {
      by("notice").textContent = "観測データがありません。observer.py import / aggregate で変換し、serve にDBを指定してください。";
      by("manifest").hidden = true;
      return;
    }
    day = meta.kind === "aggregate" ? meta.end : meta.start;
    by("run").textContent = [
      meta.run_id, meta.kind, meta.settings?.order_quantity_policy ?? (landMode() ? "floor_v1" : null), meta.profile, meta.price_policy ?? "価格政策不明", meta.reserve ?? "備蓄条件不明", meta.schedule ?? "維持条件不明",
      `seed ${meta.seed ?? "不明"}`,
      `復元 ${meta.restore == null ? "不明" : meta.restore ? "あり" : "なし"}`,
      `独立検算 ${meta.checker}`,
    ].join(" · ");
    const info = {...meta};
    for (const key of ["cities", "products", "routes", "ports", "warehouses", "groups"]) delete info[key];
    by("manifest-body").append(element("pre", JSON.stringify(info, null, 2)));
    selectOptions(by("city"), Object.keys(meta.cities).map((cid) => [cid, `${cityName(cid)} · ${cid}`]));
    selectOptions(by("group"), Object.entries(meta.groups).map(([gid, name]) => [gid, `${name} · ${gid}`]));
    filterProducts();
    by("day").min = meta.start;
    by("day").max = meta.end;
    const dates = Array.from({length: meta.end - meta.start + 1}, (_, i) => meta.start + i);
    selectOptions(by("compare"), [["", "なし"], ...dates.map((date) => [String(date), `Day ${date}`])]);
    by("viewer").hidden = false;
    by("npc-panel").hidden = by("npc-toggle").hidden = !landMode();
    by("show-npc").onchange = renderMap;
    resetCamera();
    for (const id of ["city", "product", "group", "compare"]) by(id).addEventListener("change", loadDay);
    by("search").addEventListener("input", filterProducts);
    by("placement").addEventListener("change", () => { renderQuick(); renderIndustry(); renderSeries(); });
    by("tier").addEventListener("change", renderHousehold);
    by("series").addEventListener("change", renderSeries);
    by("layer").addEventListener("change", renderMap);
    by("day").addEventListener("input", () => { const next = Number(value("day")); pause(); selectDay(next); });
    by("prev").addEventListener("click", () => { pause(); selectDay(day - 1); });
    by("next").addEventListener("click", () => { pause(); selectDay(day + 1); });
    by("play").addEventListener("click", async () => {
      if (playing) { pause(); return; }
      playing = true;
      controls();
      if (day >= meta.end) await selectDay(meta.start);
      if (playing) timer = setTimeout(playback, Number(value("speed")));
    });
    const map = by("map");
    by("map-reset").addEventListener("click", resetCamera);
    by("zoom-in").addEventListener("click", () => zoom(.78));
    by("zoom-out").addEventListener("click", () => zoom(1.28));
    map.addEventListener("wheel", (event) => { event.preventDefault(); zoom(event.deltaY > 0 ? 1.14 : .88); }, {passive: false});
    map.addEventListener("pointerdown", (event) => { drag = {x: event.clientX, y: event.clientY, moved: false}; });
    map.addEventListener("pointermove", (event) => {
      if (!drag || !event.buttons) return;
      const dx = event.clientX - drag.x, dy = event.clientY - drag.y;
      if (!drag.moved && Math.hypot(dx, dy) < 5) return;
      if (!drag.moved) map.setPointerCapture(event.pointerId);
      const scale = map.getScreenCTM().a;
      camera[0] -= dx / scale;
      camera[1] -= dy / scale;
      drag = {x: event.clientX, y: event.clientY, moved: true};
      mapCamera();
    });
    await loadDay();
  } catch (error) {
    by("notice").textContent = `起動エラー。${error.message}`;
  }
}

initialize();
