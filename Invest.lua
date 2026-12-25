-- AHLedger - Réinvestir : où placer l'or que tu as sur toi, sans tout miser au même endroit.
--
-- Ne juge rien : les occasions et leurs prix viennent des vues existantes (Revente PNJ, Flip HV, Achat
-- PNJ, Suffixes, recettes revendues au marchand). Ce module répartit l'or entre elles :
--   1. de côté : les dépôts de ce que tu dois mettre en vente, plus RESERVE de ton or. Sans ça, tu te
--      retrouves avec des objets de valeur dans les sacs et pas de quoi payer leur dépôt ;
--   2. d'abord ce qui est certain (le marchand rachète à prix fixe), sans plafond ;
--   3. ensuite ce qui rapporte le plus par pièce engagée et par jour, avec un plafond par objet : une
--      erreur d'achat ne doit pas bloquer tout ton or.
local _, ns = ...

local Invest = {}
ns.Invest = Invest

Invest.RESERVE = 0.10       -- part de l'or gardée pour les imprévus
Invest.CAP = 0.20           -- part du budget sur un même objet, ventes prouvées
Invest.CAP_EST = 0.08       -- part du budget sur un même objet, prix estimé
Invest.CAP_FLOOR = 5000     -- 50 pa : sous ce montant, les plafonds ne servent qu'à tout bloquer
Invest.NPC_CRAFT_DAYS = 0.05 -- le temps de fabriquer et d'aller au marchand
Invest.IDLE_MIN = 10000     -- on ne parle d'or qui dort qu'à partir de 1 po plaçable

-- Dépôts à payer pour tout ce que tu as à mettre en vente
function Invest.Deposits()
  local sum = 0
  for _, e in ipairs(ns.UI.BagRows()) do
    if e.action == "HV" or e.action == "Tester" then
      local _, dep = ns.Analysis.NetAt(0, e.s, ns.Decide.VendorPrice(e.id))
      sum = sum + dep * (e.qtyNow or 0)
    end
  end
  return sum
end

-- Occasions, toutes sortes : { kind, id, label, units, cost, profit (pour toutes les unités), days, floor, exact, why }
-- floor : gain certain quoi qu'il arrive (le marchand rachète), nil s'il n'y en a pas ; ah : autres objets achetés à l'HV
local function candidates()
  local out = {}
  local function add(e) if e.cost > 0 and e.profit > 0 then out[#out + 1] = e end end
  -- une enchère à suffixe sous le prix du marchand est aussi une « Revente PNJ » : on garde le suffixe,
  -- qui rapporte plus, et le marchand reste le filet
  local bySuffix = {}
  for _, d in ipairs(ns.Suffix.Deals()) do
    local floor = ns.Decide.VendorPrice(d.id) - d.cost
    if floor >= 0 then bySuffix[d.id .. ":" .. d.cost] = true end
    add({ kind = "suffix", id = d.id, name = d.name, label = d.label, units = 1, whole = true, cost = d.cost, profit = d.profit,
          days = d.days, conf = d.conf, exact = d.exact, floor = floor >= 0 and floor or nil,
          why = ("remets à %s : %s"):format(ns.money(d.resale), d.why) })
  end
  for _, o in ipairs(ns.realmDB().snipes or {}) do
    if o.kind == "achat" and not (o.count == 1 and bySuffix[o.id .. ":" .. o.cost]) then
      add({ kind = "snipe", id = o.id, name = o.name, units = o.count, whole = true, cost = o.cost, profit = o.profit, days = 0, floor = o.profit,
            conf = "certain", why = ("le marchand le rachète %s/u"):format(ns.money(o.value / o.count)) })
    end
  end
  for _, c in ipairs(ns.Analysis.NpcCrafts()) do
    add({ kind = "npccraft", id = c.id, name = c.name, units = c.n, cost = c.cost, profit = c.profit, days = Invest.NPC_CRAFT_DAYS,
          floor = c.profit, conf = "certain", why = c.why, ah = c.ah })
  end
  local basis = ns.Tracker and ns.Tracker.CostBasis() or {}
  for _, f in ipairs(ns.Analysis.Flips()) do
    -- déjà en stock : on ne rachète que ce qui manque pour atteindre la quantité conseillée
    local have = math.min(basis[f.id] and basis[f.id].units or 0, f.qty)
    local left = f.qty - have
    if left > 0 and f.kind ~= "stock" then
      add({ kind = "flip", id = f.id, name = f.name, units = left, cost = f.cost * left / f.qty, profit = f.profit * left / f.qty,
            maxBuy = f.maxBuy, days = f.days, conf = f.s and f.s.measured and "prouvé" or "à confirmer", exact = f.s and f.s.measured or false,
            why = ("achète jusqu'à %s/u, remets à %s/u"):format(ns.money(f.maxBuy), ns.money(f.resale)) })
    end
  end
  for _, v in ipairs((ns.Analysis.VendorFlips())) do
    local n = math.max(1, math.floor((v.vol or 0) * ns.Analysis.FLIP_HOLD_DAYS))
    n = math.max(0, n - (basis[v.id] and basis[v.id].units or 0))
    add({ kind = "vendor", id = v.id, name = v.s and v.s.name, units = n, cost = v.buy * n, profit = v.margin * n,
          days = ns.Analysis.FLIP_HOLD_DAYS, conf = ns.Decide.Conf(ns.Decide.Sells(v.id, v.s)), exact = true,
          why = ("chez %s (%s), revends %s/u à l'HV"):format(v.npc or "?", v.zone or "?", ns.money(v.s.price)) })
  end
  return out
end

-- Répartit gold (ton or, par défaut). Retourne les lignes retenues et
-- { gold, deposits, reserve, budget, spent, profit, left, sure }
local found, foundKey -- occasions, gardées à part : l'or change bien plus souvent qu'elles
local cache, cacheKey
function Invest.Plan(gold)
  gold = gold or (GetMoney and GetMoney()) or 0
  local base = ("%s:%s:%s:%s"):format(ns.realmKey(), tostring(ns.dataVersion), tostring(ns.bagVersion), tostring(ns.Analysis.Stale()))
  if foundKey ~= base then
    found, foundKey = { list = not ns.Analysis.Stale() and candidates() or {}, deposits = Invest.Deposits() }, base
  end
  local key = base .. ":" .. gold
  if cache and cacheKey == key then return cache[1], cache[2] end
  local out = {}
  local t = { gold = gold, deposits = found.deposits, spent = 0, profit = 0, sure = 0 }
  t.reserve = gold * Invest.RESERVE
  t.budget = math.max(0, math.floor(gold - t.deposits - t.reserve))
  t.left = t.budget
  do
    local list = {}
    for i, c in ipairs(found.list) do
      local e = {}
      for k, v in pairs(c) do e[k] = v end
      list[i] = e
      e.roi = e.profit / e.cost
      e.speed = e.roi / (e.days + 0.5) -- marge par jour immobilisé (0,5 : le temps de remettre en vente et de relever)
    end
    table.sort(list, function(a, b)
      if (a.floor ~= nil) ~= (b.floor ~= nil) then return a.floor ~= nil end
      if a.speed ~= b.speed then return a.speed > b.speed end
      if a.id ~= b.id then return a.id < b.id end
      return a.cost < b.cost
    end)
    local used = {} -- or déjà engagé par objet : deux occasions du même objet partagent un plafond
    -- une seule sorte d'achat par objet : le carnet d'un flip contient aussi les enchères d'une revente
    -- PNJ ou d'une fabrication, il ne faut pas payer (et compter) deux fois la même
    local taken = {}
    local function free(e)
      if taken[e.id] and taken[e.id] ~= e.kind then return false end
      for id in pairs(e.ah or {}) do if taken[id] then return false end end
      return true
    end
    for _, e in ipairs(list) do
      local room = t.left
      if not e.floor then
        local cap = math.max(t.budget * (e.exact and Invest.CAP or Invest.CAP_EST), Invest.CAP_FLOOR)
        room = math.min(room, cap - (used[e.id] or 0))
      end
      local unit = e.cost / e.units
      -- un flip achète plusieurs prix : on compte chaque unité au prix moyen
      local n = e.whole and (e.cost <= room and e.units or 0) or math.min(e.units, math.floor(room / unit + 1e-6))
      if n > 0 and free(e) then
        taken[e.id] = e.kind
        for id in pairs(e.ah or {}) do taken[id] = "composant" end
        local part = n / e.units
        e.qty, e.cost, e.profit = n, e.cost * part, e.profit * part
        e.price = e.maxBuy or unit
        e.capped = part < 1
        used[e.id] = (used[e.id] or 0) + e.cost
        t.left, t.spent, t.profit = t.left - e.cost, t.spent + e.cost, t.profit + e.profit
        if e.floor then t.sure = t.sure + e.floor * part end
        e.rank = 1e6 - #out
        out[#out + 1] = e
      end
    end
  end
  cache, cacheKey = { out, t }, key
  return out, t
end

function Invest.Headline(gold)
  local rows, t = Invest.Plan(gold)
  if t.budget <= 0 then
    return ("Tu as %s, et les dépôts de ce que tu as à vendre prennent %s : vends d'abord, ne rachète rien."):format(
      ns.money(t.gold), ns.money(t.deposits))
  end
  return ("Sur tes %s : %s de côté (dont %s de dépôts), %s à placer dans %d achat%s pour ~+%s net (dont %s certain), %s sans occasion."):format(
    ns.money(t.gold), ns.money(t.gold - t.budget), ns.money(t.deposits), ns.money(t.spent), #rows, #rows > 1 and "s" or "",
    ns.money(t.profit), ns.money(t.sure), ns.money(t.left))
end
