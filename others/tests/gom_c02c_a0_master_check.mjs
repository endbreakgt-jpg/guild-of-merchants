// C-02c A0 design-only generator and verifier. Node.js 18+; no dependencies.
// Run from repository root: node others/tests/gom_c02c_a0_master_check.mjs
// --write regenerates design TXT only. No runtime data or code changes.
import fs from 'node:fs';
const paths={
  "products": "others/specs/gom_c02c_product_master_draft_2026-12-07.txt",
  "production": "others/specs/gom_phase4c02c_production_design_2026-12-07.txt",
  "base": "others/specs/gom_phase4c02c_base_production_draft_2026-12-07.txt",
  "processing": "others/specs/gom_phase4c02c_processing_draft_2026-12-07.txt",
  "balance": "others/specs/gom_phase4c02c_balance_draft_2026-12-07.txt",
  "adjust": "others/specs/gom_phase4c02c_adjustment_draft_2026-12-07.txt",
  "detail": "others/specs/gom_phase4c02c_adjustment_city_product_2026-12-07.txt",
  "external": "others/specs/gom_phase4c02c_external_market_draft_2026-12-07.txt",
  "cities": "data/cities.csv",
  "legacy": "data/products.csv",
  "roads": "data/routes.csv",
  "ports": "data/city_ports.csv",
  "warehouse": "data/warehouses.csv",
  "water": "data/water_routes.csv"
};
const s=Object.fromEntries(Object.entries(paths).map(([k,p])=>[k,fs.readFileSync(p,'utf8')]));
function build(s){
 const assert=(v,m)=>{if(!v)throw Error(m)},lines=t=>t.replace(/\r/g,"").split("\n"),table=(t,h)=>{let a=lines(t),i=a.indexOf(h);assert(i>=0,"header "+h);let n=h.split(",").length;let out=[];for(let l of a.slice(i+1)){if(!l.trim()||l.split(",").length!==n||l.startsWith("【"))break;out.push(l.split(","))}return out},id=n=>"PR"+String(n).padStart(3,"0"),cid=n=>"RE"+String(n).padStart(4,"0"),sum=a=>a.reduce((x,y)=>x+y,0),f=x=>Number(x.toFixed(9)),num=x=>{assert(x!==""&&Number.isFinite(+x),"numeric "+x);return +x};
 let T={};function put(k,h,rows){assert(!T[k],"duplicate table");assert(rows.every(a=>a.length===h.split(",").length&&a.every(x=>!String(x).includes(",")&&!String(x).includes("\n"))),"columns "+k);T[k]={h,rows}}
 let P=table(s.products,"product_id,name,base_price,carry_size,logistics_class,trade_channel,initial_flow,decay_review,base_per_capacity"),C=table(s.cities,"city_id,name,province,note,CityRANK"),L=table(s.legacy,"product_id,name,base_price,carry_size,category,major,trade_scope,decay_rate,decay_grace_days"),W=table(s.adjust,"product_id,name,origin,base,processing_output,processing_input,household,business,public,old_net,new_net,land_only_work,combined_land_work,combined_water_work");
 assert(P.length===93&&C.length===24&&L.length===36&&W.length===93,"master counts");
 let groups=table(s.balance,"group,q,product_ids,mid_share,conversion,low_mid_high_multiplier,dependency").map((a,i)=>["DG"+String(i+1).padStart(2,"0"),...a]);assert(groups.length===23,"groups");
 let life=new Set(groups.flatMap(a=>a[3].split("/")));assert(life.size===55,"life");groups.find(a=>a[1]==="照明")[4]="45/55";
 const ranks=Object.fromEntries(lines(s.production).flatMap(l=>{let m=l.match(/^(\d{2}) \S+ (\d+)→(\d+)/);return m?[[cid(+m[1]),+m[3]]]:[]}));assert(Object.keys(ranks).length===24,"rank");
 let ct=table(s.balance,"city_id,population,profile,staple_dependency,base_value,processing_output_value,processing_input_value,household_value,business_value,public_value,low_household_value,mid_household_value,high_household_value,pre_transport_deficit_qty,post_transport_deficit_qty");assert(ct.length===24,"city profiles");
 let mixLine=lines(s.balance).find(l=>l.startsWith("階層比(低/中/富): ")).split(": ")[1];let mixes=mixLine.split("、").map(x=>{let [a,b]=x.split("=");return [a,...b.split("/")]});
 let bRows=table(s.adjust,"city_id,industry,scale,base_outputs");assert(bRows.length===84,"base placements");
 let procOld=table(s.processing,"industry_id,type,category,recipe_no,base_output_per_day,output_pid,inputs_per_output,base_material_cost,base_sale_value,material_margin,reference_inbound_reward,margin_after_reference_reward,placement_status");
 let recipes=table(s.adjust,"industry_id,recipe_no,base_output,output_pid,inputs_per_output"),mRows=table(s.adjust,"city_id,industry_id,scale,recipe_share_pct");assert(recipes.length===64&&mRows.length===75,"processing counts");
 let bMap={"穀物":["B_GRAIN","AGRICULTURE"],"野菜栽培":["B_VEG","AGRICULTURE"],"果樹栽培":["B_FRUIT","AGRICULTURE"],"ブドウ栽培":["B_GRAPE","AGRICULTURE"],"Bベリー栽培・採集":["B_BERRY","AGRICULTURE"],"麻栽培":["B_HEMP","AGRICULTURE"],"油料作物栽培":["B_OILCROP","AGRICULTURE"],"飼料生産":["B_FODDER","AGRICULTURE"],"薬草栽培・採集":["B_HERB","AGRICULTURE"],"羊牧畜":["B_SHEEP","LIVESTOCK"],"酪農":["B_DAIRY","LIVESTOCK"],"肉牛牧畜":["B_CATTLE","LIVESTOCK"],"養蜂":["B_BEE","LIVESTOCK"],"林業":["B_FOREST","FORESTRY"],"狩猟":["B_HUNT","HUNTING"],"海洋漁業":["B_SEA_FISH","FISHERY"],"内水面漁業":["B_LAKE_FISH","FISHERY"],"製塩":["B_SALT","SALT"],"錫鉱業":["B_TIN","MINING"],"鉄鉱業":["B_IRON","MINING"],"銅鉱業":["B_COPPER","MINING"],"粘土採取":["B_CLAY","QUARRYING"],"採石":["B_STONE","QUARRYING"]};
 let dormant=[["B_HORSE","馬産","LIVESTOCK","PR081:0.02","held"],["B_SUGAR","糖料作物","AGRICULTURE","PR093:","dormant"],["B_TEA","茶","AGRICULTURE","PR014:","dormant"],["B_SPICE","香辛料","AGRICULTURE","PR033:","dormant"],["B_SILK","養蚕","LIVESTOCK","PR070:","dormant"],["B_SILVER","銀鉱業","MINING","PR091:","dormant"],["B_GOLD","金鉱業","MINING","PR092:","dormant"],["B_GEM","宝石鉱業","MINING","PR068:","dormant"],["B_SAND","珪砂採取","QUARRYING","PR066:","dormant"],["B_PORCELAIN","磁土採取","QUARRYING","PR085:","dormant"]];
 let btypes=Object.entries(bMap).map(([n,[k,cat]])=>{let a=bRows.filter(x=>x[1]===n);assert(a.length>0,n);let out=n==="穀物"?"PR003:;PR008:;PR022:;PR042:":a[0][3];if(n!=="穀物")assert(a.every(x=>x[3]===out),"base rate "+n);return [k,n,cat,out,"active"]}).concat(dormant);
 let bt=new Map(btypes.map(a=>[a[0],a])),mt=new Map(procOld.map(a=>[a[0],[a[0],a[1],a[2],mRows.some(x=>x[1]===a[0])?"active":"dormant"]]));
 assert(btypes.length===33&&mt.size===50,"types");
 let bp=bRows.map(([c,n,scale,out])=>{assert(bMap[n],"base "+n);return [c,bMap[n][0],scale,1,1,n==="穀物"?out:""]});
 let mp=mRows.map(([c,k,scale,sh])=>{let n=recipes.filter(a=>a[0]===k).length;let a=sh.split("/").map(num);if(k==="SOAP"&&a.length===1)a.push(0);assert(a.length===n&&sum(a)===100,"share "+k);return [c,k,scale,1,1,a.join("/")]});
 let useIn=new Set(recipes.flatMap(a=>a[4].split(";").map(x=>x.split(":")[0]))),useOut=new Set(recipes.map(a=>a[3]));
 let rules=[];function req(k,p,q,days,kind){rules.push([k,p,q,days,kind])}
 for(let [k,n,cat] of btypes){if(k==="B_HORSE"||bt.get(k)[4]!=="active")continue;if(!["B_BEE","B_BERRY","B_HERB"].includes(k))req(k,"PR057",.05,30,"maintenance");if(/鉱業|採石|林業|製塩/.test(n)){req(k,"PR088",.03,30,"maintenance");req(k,"PR016",.1,30,"maintenance")}if(/漁業/.test(n)){req(k,"PR041",.05,30,"maintenance");req(k,"PR016",.1,30,"maintenance")}if(["B_SHEEP","B_DAIRY","B_CATTLE"].includes(k)){req(k,"PR082",{B_SHEEP:.08,B_DAIRY:.15,B_CATTLE:.18}[k],1,"supplement");req(k,"PR006",.01,1,"supplement")}if(k==="B_SALT")req(k,"PR053",.04,1,"supplement")}
 for(let k of mt.keys()){if(!mRows.some(x=>x[1]===k))continue;if(!["JAM","DRY_FRUIT","FRUIT_WINE","FRAGRANCE","BOOK"].includes(k))req(k,"PR057",.05,30,"maintenance");if(/^(SAWMILL|TIN|IRON|COPPER|SMITH|POTTERY|BRICK|MILL|CHARCOAL)$/.test(k))req(k,"PR088",.03,30,"maintenance");if(/^(COOPER|SAWMILL|FURNITURE|MILL|TANNERY)$/.test(k))req(k,"PR016",.1,30,"maintenance");if(/^(ALE|WINE|FRUIT_WINE|SALT_FISH|SALT_MEAT)$/.test(k))req(k,"PR031",.15,30,"maintenance")}
 let service=[["warehouse_cap_300","PR016",.10,30,"business"],["warehouse_cap_300","PR041",.05,30,"business"],["admin","PR065",.12,30,"public"],["admin","PR076",.03,30,"public"],["admin","PR074",.03,30,"public"],["road_degree","PR073",.04,30,"public"],["road_degree","PR016",.05,30,"public"],["port_level","PR041",.05,30,"public"],["port_level","PR016",.10,30,"public"]];
 let exR=table(s.external,"route,city,period,phase,import_capacity,export_capacity,markets"),exT=table(s.external,"route,market,direction,product_id,name,qty_per_140d,price_mult,capacity_per_140d,border_value_per_140d"),exQ=table(s.external,"market,direction,product_id,qty_per_140d");
 assert(exR.length===4&&exT.length===34&&exQ.length===30,"external");
 let om=new Map(W.map(x=>[x[0],x[2]]));let bpOut=new Set(btypes.flatMap(a=>a[3].split(";").map(x=>x.split(":")[0]))),reqP=new Set(rules.map(a=>a[1])),serviceP=new Set(service.map(a=>a[1]));
 put("products","product_id,name,base_price,carry_size,logistics_class,trade_channel,initial_flow,decay_review,origin,household_candidate,processing_input,processing_output,base_output,business_requirement,public_or_service_requirement",P.map(a=>[...a.slice(0,8),om.get(a[0]),...([life,useIn,useOut,bpOut,reqP,serviceP].map(x=>+x.has(a[0])))]));
 put("legacy_products","product_id,name,base_price,carry_size,category,major,trade_scope,decay_rate,decay_grace_days",L);
 put("cities","city_id,name,province,legacy_rank,rank_candidate,population,consumer_profile,staple_dependency,admin_scale",C.map(a=>{let x=ct.find(x=>x[0]===a[0]);return [a[0],a[1],a[2],a[4],ranks[a[0]],x[1],x[2],x[3],a[0]===cid(24)?4:[cid(3),cid(15)].includes(a[0])?2:1]}));
 put("consumer_profiles","profile,low_pct,mid_pct,high_pct",mixes);
 put("demand_groups","group_id,name,base_daily_fulfillment,dependency,low_mult,mid_mult,high_mult",groups.map(a=>[a[0],a[1],a[2],a[7],...a[6].split("/")]));
 put("demand_products","group_id,product_id,mid_share_pct,fulfillment_per_unit,low_preference,mid_preference,high_preference",groups.flatMap(a=>a[3].split("/").map((p,i)=>[a[0],p,a[4].split("/")[i],a[5].split("/")[i],...([64,32,35,87,34,79,63].includes(+p.slice(2))?[.05,1,5]:[15,75,21,58].includes(+p.slice(2))?[.5,1,1.7]:[1,1,1])])));
 put("demand_overrides","group_id,selector,value,product_order,shares_pct",[[groups[0][0],"staple_dependency_lte",.65,groups[0][3],"35/20/20/15/5/5"],[groups[1][0],"city_ids",[3,5,9,11,17,18,20,21].map(cid).join("/"),groups[1][3],"10/40/12/28/7/3"],[groups[9][0],"city_ids",[23,24].map(cid).join("/"),groups[9][3],"45/43/9/3"]]);
 put("dependency_rules","dependency,formula",[["staple","d"],["food","min(.95;d+.05)"],["season",".80+(d-.4)*.15/.55"],["drink",".60+(d-.4)*.35/.55"],["cloth",".70+(d-.4)*.25/.55"],["hygiene",".90+(d-.4)*.05/.55"],["fuel",".50+(d-.4)*.45/.55"],["home",".80+(d-.4)*.15/.55"],["lux","1"]]);
 put("base_types","type_id,name,category,outputs_per_B,status",btypes);
 put("base_placements","city_id,type_id,scale,suitability,technology,grain_output_override_per_B",bp);
 put("processing_types","type_id,name,category,status",[...mt.values()]);
 put("recipes","type_id,recipe_no,base_output,output_pid,inputs_per_output",recipes);
 put("processing_placements","city_id,type_id,scale,suitability,technology,recipe_share_pct",mp);
 put("industry_requirements","type_id,product_id,qty_per_B,period_days,kind",rules);
 put("service_requirements","scale_basis,product_id,qty_per_scale,period_days,kind",service);
 put("roads","route_id,from,to,days,toll",table(s.roads,"route_id,from,to,days,toll"));
 put("ports","city_id,port_level,port_kind,zone,traffic_base,notes",table(s.ports,"city_id,port_level,port_kind,zone,traffic_base,notes"));
 put("warehouses","city_id,capacity,rate",table(s.warehouse,"city_id,capacity,rate"));
 put("warehouse_candidates","city_id,capacity_candidate,status",[[cid(23),300,"not_in_baseline"],[cid(24),600,"not_in_baseline"]]);
 put("water_routes","route_id,from_city,to_city,legacy_qty_capacity,legacy_keep_ratio,legacy_fee,legacy_categories,enabled,notes,capacity_per_day_candidate,days_candidate",table(s.water,"route_id,from_city,to_city,capacity,keep_ratio,fee,allowed_categories,enabled,notes").map((a,i)=>[...a,[40,30,30,20,20][i],[1,1,2,1,1][i]]));
 put("water_exclusions","product_id,reason",[4,5,17,23,43,44,45,46,47,48,71].map(p=>[id(p),"short_life_trial"]));
 put("npc_profiles","profile,role,capacity,base_reward,capacity_day_reward,base_travel_cost_per_day,status",[["legacy_carrier","commission",30,3,.25,2,"comparison"],["regional","commission",60,3,.20,3,"candidate"],["trunk","commission",150,5,.10,6,"candidate"],["profit","self_trade",30,"","","","comparison"]]);
 put("npc_scenarios","scenario,regional,trunk,profit,capacity_day_at_half",[[ "small",10,6,3,750],["medium",12,6,3,810],["large",12,8,3,960]]);
 put("external_markets","market_id,border_kind,name",[["NW","foreign","北西交易圏"],["SOUTH_DOM","domestic","王国南方"],["SOUTH_FOREIGN","foreign","南方海外交易圏"]]);
 put("external_routes","route,city,period,phase,import_capacity,export_capacity,markets",exR);
 put("external_offers","route,market,direction,product_id,qty_per_140d,price_mult",exT.map(a=>[...a.slice(0,4),a[5],a[6]]));
 put("external_market_limits","market,direction,product_id,qty_per_140d",exQ);
 return T;
}
function verify(T,s){
 const assert=(v,m)=>{if(!v)throw Error(m)},rows=k=>T[k].rows,sum=a=>a.reduce((x,y)=>x+y,0),key=(c,p)=>c+"|"+p,add=(o,k,q)=>o[k]=(o[k]||0)+q,at=(o,k)=>o[k]||0;
 let P=new Map(rows("products").map(a=>[a[0],a])),C=new Map(rows("cities").map(a=>[a[0],a])),B=new Map(rows("base_types").map(a=>[a[0],a])),M=new Map(rows("processing_types").map(a=>[a[0],a])),R=new Map(rows("recipes").map(a=>[a[0]+":"+a[1],a])),G=new Map(rows("demand_groups").map(a=>[a[0],a])),mx=new Map(rows("consumer_profiles").map(a=>[a[0],a.slice(1).map(Number)]));
 let all=[...P.keys()],cities=[...C.keys()],base={},out={},ins={},hh={},biz={},pub={};
 function valid(p,q){assert(P.has(p)&&Number.isFinite(+q)&&+q>=0,"quantity "+p+" "+q)}
 function parse(v){return v.split(";").map(x=>{let [p,q]=x.split(":");valid(p,q);assert(q!=="","missing rate");return [p,+q]})}
 function unique(a,k){assert(new Set(a.map(k)).size===a.length,"duplicate")}
 unique(rows("products"),a=>a[0]);unique(rows("cities"),a=>a[0]);unique(rows("recipes"),a=>a[0]+":"+a[1]);unique(rows("base_placements"),a=>a[0]+":"+a[1]);unique(rows("processing_placements"),a=>a[0]+":"+a[1]);unique(rows("demand_products"),a=>a[0]+":"+a[1]);unique(rows("industry_requirements"),a=>a[0]+":"+a[1]);
 for(let a of rows("legacy_products"))assert(P.get(a[0])?.[1]===a[1],"legacy name "+a[0]);
 for(let [p,a] of P){assert(+a[2]>0&&(p==="PR081"?a[3]==="":Number.isInteger(+a[3])&&+a[3]>0),"price size "+p)}
 for(let a of R.values()){assert(M.has(a[0])&&+a[2]>0,"recipe");valid(a[3],a[2]);parse(a[4])}
 for(let [c,t,sc,su,te,override] of rows("base_placements")){assert(C.has(c)&&B.get(t)?.[4]==="active"&&+sc>0,"base place");let x=parse(override||B.get(t)[3]);if(t==="B_GRAIN")assert(Math.abs(sum(x.map(a=>a[1]))-2.5)<1e-8,"grain");for(let [p,q] of x)add(base,key(c,p),q*sc*su*te)}
 for(let [c,t,sc,su,te,sh] of rows("processing_placements")){assert(C.has(c)&&M.get(t)?.[3]==="active"&&+sc>0,"proc place");let a=sh.split("/").map(Number);assert(sum(a)===100&&a.length===[...R.values()].filter(x=>x[0]===t).length,"share");for(let i=0;i<a.length;i++){let rc=R.get(t+":"+(i+1));let q=rc[2]*sc*su*te*a[i]/100;add(out,key(c,rc[3]),q);for(let [p,v] of parse(rc[4]))add(ins,key(c,p),q*v)}}
 const dep=(d,k)=>({staple:d,food:Math.min(.95,d+.05),season:.80+(d-.4)*.15/.55,drink:.60+(d-.4)*.35/.55,cloth:.70+(d-.4)*.25/.55,hygiene:.90+(d-.4)*.05/.55,fuel:.50+(d-.4)*.45/.55,home:.80+(d-.4)*.15/.55,lux:1}[k]);
 for(let [c,a] of C){let d=+a[7],mix=mx.get(a[6]);assert(sum(mix)===100,"mix");for(let [g,z] of G){let ps=rows("demand_products").filter(x=>x[0]===g);let sh=ps.map(x=>+x[2]);for(let [gid,sel,val,order,shares] of rows("demand_overrides"))if(gid===g&&((sel==="staple_dependency_lte"&&d<=+val)||(sel==="city_ids"&&val.split("/").includes(c)))){assert(order===ps.map(x=>x[1]).join("/"),"override order");sh=shares.split("/").map(Number)}assert(sum(sh)===100,"demand share");for(let i=0;i<3;i++){let w=ps.map((x,j)=>sh[j]*x[4+i]),need=+a[5]*mix[i]/100*z[2]*z[4+i]*dep(d,z[3]);for(let j=0;j<ps.length;j++){let p=ps[j][1];valid(p,ps[j][3]);assert(+ps[j][3]>0&&sum(w)>0,"conv");add(hh,key(c,p),need*w[j]/sum(w)/ps[j][3]);}}}}
 for(let [c,t,sc] of [...rows("base_placements"),...rows("processing_placements")])for(let [k,p,q,days] of rows("industry_requirements"))if(t===k){valid(p,q);assert(+days>0,"period");add(biz,key(c,p),q*sc/days)}
 for(let [c,a] of C){let cap=+(rows("warehouses").find(x=>x[0]===c)?.[1]||0),port=+(rows("ports").find(x=>x[0]===c)?.[1]||0),degree=rows("roads").filter(x=>x[1]===c||x[2]===c).length;for(let [k,p,q,days,kind] of rows("service_requirements")){let sc={warehouse_cap_300:cap/300,admin:+a[8],road_degree:degree,port_level:port}[k];add(kind==="business"?biz:pub,key(c,p),q*sc/days)}}
 let exact=s.detail.replace(/\r/g,"").split("\n").filter(l=>/^RE\d{4},PR\d{3},/.test(l)).map(l=>l.split(","));assert(exact.length===2232,"detail");unique(exact,a=>key(a[0],a[1]));
 let errors=[0,0,0,0,0,0,0],world={},maxFlow=0;for(let [c,p,...v] of exact){assert(C.has(c)&&P.has(p),"detail ref");let z=[base,out,ins,hh,biz,pub].map(o=>at(o,key(c,p)));let n=z[0]+z[1]-sum(z.slice(2));z.push(n);z.forEach((q,i)=>errors[i]=Math.max(errors[i],Math.abs(q-+v[i])));add(world,p,n);if(P.get(p)[6]==="F"||p==="PR081")assert(z.every(x=>Math.abs(x)<1e-9),"dormant "+p)}
 assert(errors.slice(0,3).every(x=>x<1e-6)&&errors.slice(3).every(x=>x<3e-6),"reproduction "+errors);
 let routes=new Map(rows("external_routes").map(a=>[a[0],a])),markets=new Set(rows("external_markets").map(a=>a[0])),used={},quota={},ex={};let maxUsed=0;
 for(let [r,m,d,p,q,mul] of rows("external_offers")){let a=routes.get(r);assert(a&&markets.has(m)&&a[6].split("/").includes(m)&&["import","export"].includes(d)&&Number.isInteger(+q)&&+q>=0&&+mul>0,"offer");valid(p,q);let size=+P.get(p)[3];assert(size>0,"offer size");add(quota,[m,d,p].join("|"),+q);if(d==="export")add(ex,p,q/140);let N=140/+a[2];assert(Number.isInteger(N),"period");for(let j=0;j<N;j++)add(used,[r,d,j].join("|"),(Math.floor((j+1)*q/N)-Math.floor(j*q/N))*size)}
 for(let [m,d,p,q] of rows("external_market_limits"))assert(at(quota,[m,d,p].join("|"))===+q,"shared market");assert(Object.keys(quota).length===rows("external_market_limits").length,"quota count");
 for(let [k,v] of Object.entries(used)){let [r,d]=k.split("|");assert(v<=+routes.get(r)[d==="import"?4:5],"route cap");maxUsed=Math.max(maxUsed,v)}
 for(let p of all)assert(at(ex,p)<=Math.max(0,world[p])+3e-6,"export excess");
 const cnt=Object.fromEntries(Object.entries(T).map(([k,v])=>[k,v.rows.length]));
 const stats={counts:cnt,max_city_errors:errors,world_deficits:all.filter(p=>world[p]<-1e-5).length,world_surpluses:all.filter(p=>world[p]>1e-5).length,population:sum([...C.values()].map(a=>+a[5])),household_value:sum(exact.map(([c,p])=>at(hh,key(c,p))*P.get(p)[2])),max_external_departure_capacity:maxUsed,soap_highmoor:rows("processing_placements").find(x=>x[0]==="RE0004"&&x[1]==="SOAP")};
 return stats;
}
const header="Guild of Merchants / C-02c-1 A0 統合設定正本（設計用・実装未承認）\n2026-12-07 / source main 7e78e9b5cd9f1dd56501499b713cd187c2249105\nUTF-8 / sectioned CSV (comma, no quoted cells; lists use / or ;). 空欄は未設定で0ではない。\n各表は設定の正本候補。実行時の稼働CSVではない。列定義・保留はA0統合仕様を参照。\n";
const render=(t)=>header+Object.entries(t).map(([k,v])=>"\n["+k+"]\n"+v.h+"\n"+v.rows.map(a=>a.join(",")).join("\n")+"\n").join("");
const T=build(s);const stats=verify(T,s);const path='others/specs/gom_phase4c02c_master_canonical_2026-12-07.txt';
if(process.argv.includes('--write'))fs.writeFileSync(path,render(T),'utf8');else if(fs.readFileSync(path,'utf8').replace(/\r/g,'')!==render(T))throw Error('canonical differs; review sources and regenerate explicitly');
console.log(JSON.stringify(stats,null,2));
