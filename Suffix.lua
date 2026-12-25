-- AHLedger - Suffixes d'équipement (« of the Bear », « de l'ours »…) : ce que vaut une variante.
--
-- Une même fiche d'objet regroupe plusieurs suffixes, et ses prix étaient mélangés : une baguette au
-- meilleur suffixe affichée au prix de la baguette de base passait inaperçue. À chaque scan complet, on
-- lit le suffixe dans le lien de l'enchère et on compare avec le scan précédent :
--   - partie bien avant la fin de sa durée, sans que la même variante réapparaisse : vendue ;
--   - durée dépassée : expirée ;
--   - la même variante réapparaît, ou un doute sur la durée : on ne compte rien (remise en vente).
-- Ce que vaut une variante, dans l'ordre :
--   1. la médiane de ses propres ventes (EXACT_MIN au moins) ;
--   2. la médiane des ventes de l'objet, ramenées à un suffixe moyen, × le coefficient du suffixe (médiane, sur
--      tous les objets, de prix vendu avec ce suffixe ÷ prix médian de l'objet). C'est une estimation.
-- Stockage (db.sfx) : names[n° de suffixe] = texte ; log[id] = "t,suffixe,prix,o;…" (o = s ou e) ;
-- last / part = { t, s = "id:suffixe:prix:nb:tranche;…" }, les enchères du dernier scan comparable, et
-- celles d'un scan partiel plus récent s'il y en a un.
local _, ns = ...

local Suffix = {}
ns.Suffix = Suffix

Suffix.LOG_DAYS = 30
Suffix.LOG_MAX = 30         -- enchères au sort connu gardées par objet
Suffix.EXACT_MIN = 3        -- ventes de la variante exacte avant de croire à son prix…
Suffix.EXACT_SCANS = 2      -- … vues à 2 scans différents au moins (un vendeur qui retire 3 enchères d'un coup)
Suffix.MIN_HOURS = 12       -- … et 12 h de scans rapprochés, comme partout ailleurs
Suffix.ITEM_MIN = 5         -- ventes de l'objet, toutes variantes, avant d'estimer
Suffix.MULT_MIN = 8         -- ventes d'un suffixe (objets assez vendus) avant de croire à son coefficient
Suffix.MULT_LOW, Suffix.MULT_HIGH = 0.4, 2.5
Suffix.ROI_EXACT = 0.30     -- marge mini, prix prouvé par les ventes de la variante
Suffix.ROI_EST = 0.75       -- marge mini, prix estimé
Suffix.DUMP = 0.75          -- sous 75 % de sa valeur, une enchère du même suffixe est bradée : on ne la suit pas
Suffix.MIN_PROFIT = 2000    -- 20 pa mini par achat
Suffix.MISSING_SHARE = 0.02 -- plus de 2 % de liens illisibles : ce scan ne sert pas à compter des ventes
Suffix.DEFAULT_P = 0.5      -- chance de vente d'une mise en vente, tant qu'elle n'est pas mesurée

local function money(c) return ns.money(c) end

-- Numéro de suffixe d'un lien (item:objet:enchant:4 gemmes:suffixe:…), nil s'il n'y en a pas
function Suffix.FromLink(link)
  if type(link) ~= "string" then return nil end
  local n = tonumber(link:match("item:%d+:[^:]*:[^:]*:[^:]*:[^:]*:[^:]*:(%-?%d+)") or "")
  return n and n ~= 0 and n or nil
end

local function store(db)
  db.sfx = db.sfx or {}
  local x = db.sfx
  x.names, x.log = x.names or {}, x.log or {}
  return x
end

-- Texte du suffixe : le nom du lien, moins le nom de base de l'objet. Le nom de base manque tant que
-- l'objet n'est pas en cache : on réessaie au scan suivant.
local function learnName(x, id, sid, link)
  if x.names[sid] then return end
  local full = link:match("%[(.-)%]")
  local base = ns.GetItemInfo(id)
  if full and base and base ~= "" and #full > #base and full:sub(1, #base) == base then
    local rest = full:sub(#base + 1):gsub("^[%s,]+", "")
    if rest ~= "" then x.names[sid] = rest end
  end
end

-- Pendant la lecture d'un scan : note le suffixe d'une ligne d'équipement (row.sid : 0 = sans suffixe ;
-- row.noLink : lien pas encore chargé). quality : 2 à 4 (vert, bleu, violet).
function Suffix.ReadRow(row, quality, link)
  if not row or row.count ~= 1 or not quality or quality < 2 or quality > 4 then return end
  if not link then row.noLink = true return end
  row.sid = Suffix.FromLink(link) or 0
  if row.sid ~= 0 then learnName(store(ns.realmDB()), row.id, row.sid, link) end
end

-- Les numéros de force différente du même suffixe (« of the Bear » +3 ou +5) partagent un texte
function Suffix.Label(sid, db)
  local x = (db or ns.realmDB()).sfx
  return x and x.names and x.names[sid] or ("suffixe #" .. tostring(sid))
end

-------------------------------------------------------------------------------
-- Relevé à la fin d'un scan
-------------------------------------------------------------------------------
local function packList(map)
  local parts = {}
  for key, e in pairs(map) do parts[#parts + 1] = ("%s:%d:%d"):format(key, e.c, e.tl) end
  return table.concat(parts, ";")
end

local function unpackList(str)
  local out = {}
  for key, c, tl in (str or ""):gmatch("(%d+:%-?%d+:%d+):(%d+):(%d+)") do
    out[key] = { c = tonumber(c), tl = tonumber(tl) }
  end
  return out
end

local function splitKey(key)
  local id, sid, price = key:match("^(%d+):(%-?%d+):(%d+)$")
  return tonumber(id), tonumber(sid), tonumber(price)
end

local function parseLog(str, since)
  local out = {}
  for t, sid, price, o in (str or ""):gmatch("(%d+),(%-?%d+),(%d+),([se])") do
    t = tonumber(t)
    if t >= since then out[#out + 1] = { t = t, sid = tonumber(sid), price = tonumber(price), sold = o == "s" } end
  end
  return out
end

local function append(x, id, events, since)
  local list = parseLog(x.log[id], since)
  for _, e in ipairs(events) do list[#list + 1] = e end
  local parts = {}
  for i = math.max(1, #list - Suffix.LOG_MAX + 1), #list do
    local e = list[i]
    -- %.0f : le %d du jeu refuse les nombres au-delà de 2^31
    parts[#parts + 1] = ("%.0f,%d,%.0f,%s"):format(e.t, e.sid, e.price, e.sold and "s" or "e")
  end
  x.log[id] = #parts > 0 and table.concat(parts, ";") or nil
end

-- rows : les lignes du scan ; complete : faux pour un scan partiel (pas de ventes comptées) ; newRef :
-- le marché a rétréci, ce scan devient la référence (ses enchères absentes ne sont pas des ventes)
function Suffix.Record(db, rows, now, complete, newRef)
  local cur, tried, missing, seen = {}, 0, 0, 0
  local unread = {} -- objets dont un lien n'était pas chargé : leurs enchères « disparues » sont peut-être là
  for _, r in ipairs(rows) do
    if r.noLink then
      tried, missing = tried + 1, missing + 1
      unread[r.id] = true
    elseif r.sid then
      tried = tried + 1
      if r.sid ~= 0 then
        seen = seen + 1
        if r.buyout > 0 then
          local key = ("%d:%d:%.0f"):format(r.id, r.sid, r.buyout)
          local e = cur[key]
          if e then e.c, e.tl = e.c + 1, math.min(e.tl, r.tl) else cur[key] = { c = 1, tl = r.tl } end
        end
      end
    end
  end
  if newRef and db.sfx then db.sfx.last = nil end -- même sans liens : l'ancien grand scan ne sert plus
  if tried == 0 then return end -- scan sans liens : rien à en dire
  local x = store(db)
  x.ver = (x.ver or 0) + 1
  if newRef then
    x.seen, x.tried, x.missing = seen, tried, missing
    x.last, x.part = { t = now, s = packList(cur) }, nil
    return
  end
  x.seen, x.tried, x.missing = seen, tried, missing
  if missing > math.max(20, tried * Suffix.MISSING_SHARE) then complete = false end
  if not complete then
    x.part = { t = now, s = packList(cur) }
    return
  end
  local gap = x.last and now - x.last.t
  if gap and gap > 0 and gap <= ns.Scan.MAX_DIFF_GAP then
    local prev = unpackList(x.last.s)
    local posted = {}
    for key, e in pairs(cur) do
      if e.c > (prev[key] and prev[key].c or 0) then
        local id, sid = splitKey(key)
        posted[id .. ":" .. sid] = true
      end
    end
    local byItem = {}
    for key, e in pairs(prev) do
      local gone = e.c - (cur[key] and cur[key].c or 0)
      if gone > 0 then
        local id, sid, price = splitKey(key)
        local p = not unread[id] and ns.Scan.ExpireOdds(e.tl, gap)
        local sold
        if p and p >= 1 then sold = false
        elseif p and p <= 0 and not posted[id .. ":" .. sid] then sold = true end
        if sold ~= nil then
          byItem[id] = byItem[id] or {}
          for _ = 1, gone do table.insert(byItem[id], { t = now, sid = sid, price = price, sold = sold }) end
        end
      end
    end
    local since = now - Suffix.LOG_DAYS * 86400
    for id, events in pairs(byItem) do append(x, id, events, since) end
    x.obs = x.obs or {}
    x.obs[#x.obs + 1] = { t = now, gap = gap }
    while x.obs[1] and x.obs[1].t < since do table.remove(x.obs, 1) end
    -- une fois par jour : les objets dont plus rien n'est récent sortent du journal
    local day = math.floor(now / 86400)
    if x.pruned ~= day then
      for id in pairs(x.log) do if not byItem[id] then append(x, id, {}, since) end end
      x.pruned = day
    end
  end
  x.last, x.part = { t = now, s = packList(cur) }, nil
end

-------------------------------------------------------------------------------
-- Ce que vaut une variante
-------------------------------------------------------------------------------
local function median(list)
  if #list == 0 then return nil end
  table.sort(list)
  local m = (#list + 1) / 2
  return (list[math.floor(m)] + list[math.ceil(m)]) / 2
end

-- Le modèle est refait après un scan (et une fois par jour), pas à chaque achat ou courrier. Des milliers
-- d'objets d'un coup figeraient l'image : Build(stop) avance par morceaux, comme Analysis.Build.
-- { items = { [id] = { sold, exp, med, by = { [suffixe] = { prix… } }, scans } }, mult = { [suffixe] = { m, n } }, days }
local model, modelKey
local building
local function wantedKey()
  local x = ns.realmDB().sfx
  return ("%s:%s:%d"):format(ns.realmKey(), tostring(x and x.ver or 0), math.floor(time() / 86400))
end

function Suffix.Ready() return model ~= nil and modelKey == wantedKey() end

local function readItem(b, id, str)
  local m, ratios = b.m, b.ratios
  local it, all = { sold = 0, exp = 0, by = {}, scans = {} }, {}
  local seenAt = {}
  for _, e in ipairs(parseLog(str, b.since)) do
    if e.sold then
      local label = Suffix.Label(e.sid, b.db)
      it.sold = it.sold + 1
      it.by[label] = it.by[label] or {}
      table.insert(it.by[label], e.price)
      if not seenAt[label .. e.t] then
        seenAt[label .. e.t] = true
        it.scans[label] = (it.scans[label] or 0) + 1
      end
      all[#all + 1] = e.price
    else
      it.exp = it.exp + 1
    end
  end
  it.med = median(all)
  m.items[id] = it
  local kinds = 0
  for _ in pairs(it.by) do kinds = kinds + 1 end
  -- un seul suffixe vendu : le rapport vaudrait toujours 1 et n'apprendrait rien
  if it.sold >= Suffix.ITEM_MIN and kinds >= 2 then
    for label, prices in pairs(it.by) do
      ratios[label] = ratios[label] or {}
      for _, p in ipairs(prices) do table.insert(ratios[label], p / it.med) end
    end
  end
end

-- stop() vrai = rendre la main (on reprendra là). Sans stop, va au bout. Vrai quand le modèle est prêt.
function Suffix.Build(stop)
  if Suffix.Ready() then return true end
  local key = wantedKey()
  if not (building and building.key == key) then
    local db = ns.realmDB()
    local x = db.sfx or {}
    local b = { key = key, db = db, log = x.log or {}, ids = {}, i = 0, ratios = {}, since = time() - Suffix.LOG_DAYS * 86400,
                m = { items = {}, mult = {}, days = 0 } }
    for id in pairs(b.log) do b.ids[#b.ids + 1] = id end
    for _, o in ipairs(x.obs or {}) do if o.t >= b.since then b.m.days = b.m.days + o.gap / 86400 end end
    building = b
  end
  local b = building
  while b.i < #b.ids do
    b.i = b.i + 1
    readItem(b, b.ids[b.i], b.log[b.ids[b.i]])
    if stop and b.i < #b.ids and stop() then return false end
  end
  for label, list in pairs(b.ratios) do
    if #list >= Suffix.MULT_MIN then
      b.m.mult[label] = { m = math.max(Suffix.MULT_LOW, math.min(Suffix.MULT_HIGH, median(list))), n = #list }
    end
  end
  model, modelKey, building = b.m, key, nil
  return true
end

function Suffix.Model()
  if not Suffix.Ready() then Suffix.Build() end
  return model
end

-- Prépare le modèle sans figer l'image, puis appelle fn (les pastilles des sacs se redessinent)
local warming
local waiting = {} -- à appeler une fois prêt, une fois chacun
function Suffix.Warm(fn)
  if fn then waiting[fn] = true end
  if warming then return end
  warming = true
  local function go()
    local clock, n = debugprofilestop, 0
    local t0 = clock and clock()
    local done
    local ok = ns.safe("suffixes", function()
      done = Suffix.Build(function()
        if clock then return clock() - t0 > 3 end
        n = n + 1
        return n % 25 == 0
      end)
    end)
    if ok and not done then C_Timer.After(0, go) return end
    warming = false
    local todo = waiting
    waiting = {}
    if ok then for f in pairs(todo) do ns.safe("suffixes", f) end end
  end
  C_Timer.After(0, go)
end

-- Valeur d'une variante : { value, exact, n (ventes qui la fondent), p (chance de vente), days (délai
-- moyen entre deux ventes), why }, ou nil si on n'en sait pas assez
function Suffix.Value(id, sid)
  local m = Suffix.Model()
  local it = m.items[id]
  if not (it and it.med) then return nil end
  local label = Suffix.Label(sid)
  local own = it.by[label]
  local v = { label = label }
  if it.sold + it.exp >= Suffix.ITEM_MIN then v.p = math.min(0.95, it.sold / (it.sold + it.exp)) else v.p = Suffix.DEFAULT_P end
  if own and #own >= Suffix.EXACT_MIN and it.scans[label] >= Suffix.EXACT_SCANS and m.days * 24 >= Suffix.MIN_HOURS then
    local copy = {}
    for i, p in ipairs(own) do copy[i] = p end
    v.value, v.exact, v.n = median(copy), true, #own
    v.why = ("%d ventes vues avec ce suffixe, prix médian %s"):format(v.n, money(v.value))
  else
    local mu = m.mult[label]
    if it.sold < Suffix.ITEM_MIN or not mu then return nil end
    -- chaque vente ramenée à un suffixe moyen : un objet vendu seulement avec de bons suffixes n'est
    -- pas surestimé une deuxième fois
    local norm = {}
    for l, prices in pairs(it.by) do
      for _, p in ipairs(prices) do norm[#norm + 1] = p / (m.mult[l] and m.mult[l].m or 1) end
    end
    local base = median(norm)
    v.value, v.exact, v.n = base * mu.m, false, it.sold
    v.why = ("estimé : l'objet part à %s avec un suffixe moyen (%d ventes), ce suffixe vaut × %.1f (%d ventes)"):format(
      money(base), it.sold, mu.m, mu.n)
  end
  -- délai : le rythme de cette variante seule, pas celui de l'objet
  v.days = math.max(0.5, math.min(14, m.days / math.max(own and #own or 0, 1)))
  return v
end

-- Enchères à suffixe du dernier scan, par variante : { ["objet:texte"] = { id, sid, prices (triés) } },
-- les tiennes comprises (prices() les retire). Relues seulement après un scan.
local listed, listedKey
local function listings()
  local db = ns.realmDB()
  local x = db.sfx
  local list = x and (x.part or x.last)
  -- le dernier scan n'a pas donné de liens : ces enchères sont celles d'un scan plus ancien
  if not list or list.t ~= db.lastScanTime then return {} end
  local key = ("%s:%s"):format(ns.realmKey(), tostring(x.ver))
  if listed and listedKey == key then return listed end
  local pairsBy = {}
  for k, e in pairs(unpackList(list.s)) do
    local id, sid, price = splitKey(k)
    local pk = id .. ":" .. Suffix.Label(sid, db)
    local g = pairsBy[pk]
    if not g then g = { id = id, sid = sid, prices = {} }; pairsBy[pk] = g end
    for _ = 1, e.c do g.prices[#g.prices + 1] = price end
  end
  for _, g in pairs(pairsBy) do table.sort(g.prices) end
  listed, listedKey = pairsBy, key
  return pairsBy
end

-- Tes enchères d'équipement en cours : { ["objet:prix"] = nombre }
local function ownListings()
  local own = {}
  local data = ns.Prof.Char().auctions
  for _, a in ipairs(data and data.list or {}) do
    if a.unit and a.qty == 1 and not a.sold and (not a.left or data.t + a.left > time()) then
      local k = ("%d:%.0f"):format(a.id, a.unit)
      own[k] = (own[k] or 0) + 1
    end
  end
  return own
end

-- Prix d'une variante sans tes propres enchères : ni à racheter, ni des concurrentes
local function others(g, own)
  local out, skip = {}, {}
  for _, p in ipairs(g and g.prices or {}) do
    local k = ("%d:%.0f"):format(g.id, p)
    if (skip[k] or 0) < (own[k] or 0) then skip[k] = (skip[k] or 0) + 1 else out[#out + 1] = p end
  end
  return out
end

-- Prix de mise en vente d'une variante : sa valeur, ou juste sous la moins chère du même suffixe au
-- dernier scan (les tiennes et les bradées à part). Retourne prix, prix net, valeur (v).
function Suffix.Post(id, sid)
  local v = Suffix.Value(id, sid)
  if not v then return nil end
  local g = listings()[id .. ":" .. v.label]
  -- une enchère bradée (souvent celle que tu viens d'acheter, encore dans le dernier scan) ne fixe pas le prix
  local first
  for _, p in ipairs(others(g, ownListings())) do
    if p >= v.value * Suffix.DUMP then first = p break end
  end
  local post = math.max(1, math.floor(first and math.min(v.value, first - 1) or v.value))
  return post, (ns.Analysis.NetAt(post, nil, ns.Decide.VendorPrice(id), v.p)), v
end

-------------------------------------------------------------------------------
-- Enchères sous la valeur de leur variante (dernier scan)
-------------------------------------------------------------------------------
local deals, dealsVer, dealsKey
function Suffix.Deals()
  if ns.Analysis.Stale() then return {} end
  local key = ns.realmKey()
  if deals and dealsVer == ns.dataVersion and dealsKey == key then return deals end
  local out = {}
  local own = ownListings()
  for _, g in pairs(listings()) do
    local prices = others(g, own)
    local v = Suffix.Value(g.id, g.sid)
    if v and #prices > 0 then
      local cost, nextP = prices[1], prices[2]
      local resale = math.floor(nextP and math.min(v.value, nextP - 1) or v.value)
      local net = ns.Analysis.NetAt(resale, nil, ns.Decide.VendorPrice(g.id), v.p)
      local profit = net - cost
      local roi = profit / math.max(cost, 1)
      if profit >= Suffix.MIN_PROFIT and roi >= (v.exact and Suffix.ROI_EXACT or Suffix.ROI_EST) then
        local meta = AHLedgerDB.items[g.id]
        local base = ns.GetItemInfo(g.id) or (meta and meta.n) or ("#" .. g.id)
        out[#out + 1] = { id = g.id, sid = g.sid, name = base, label = base .. " " .. v.label, suffix = v.label,
                          cost = cost, value = v.value, resale = resale, profit = profit, roi = roi, exact = v.exact,
                          n = v.n, p = v.p, days = v.days, conf = v.exact and "prouvé" or "à tester", why = v.why }
      end
    end
  end
  table.sort(out, function(a, b) return a.profit > b.profit end)
  deals, dealsVer, dealsKey = out, ns.dataVersion, key
  return out
end

-- Infobulle : un fait (à combien part cette variante), pas un conseil de plus
function Suffix.TooltipLine(id, sid)
  if not (id and sid) then return nil end
  if not Suffix.Ready() then Suffix.Warm() return nil end -- au prochain survol
  local v = Suffix.Value(id, sid)
  if not v then return nil end
  return ("Avec « %s » : part à ~%s (%s)"):format(v.label, money(v.value), v.exact and ("%d ventes vues"):format(v.n) or "estimé")
end

-- Où en est l'apprentissage (aide de la vue, /ahl diag)
function Suffix.Status()
  local x = ns.realmDB().sfx
  if not (x and x.tried) then return "aucun suffixe lu : fais un scan complet" end
  local m, sold = Suffix.Model(), 0
  for _, it in pairs(m.items) do sold = sold + it.sold end
  return ("%d enchères à suffixe au dernier scan (%d liens d'équipement lus, %d illisibles), %d ventes apprises sur %.0f h de scans rapprochés"):format(
    x.seen or 0, (x.tried or 0) - (x.missing or 0), x.missing or 0, sold, m.days * 24)
end
