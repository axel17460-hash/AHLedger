-- AHLedger - Infobulle d'objet : la décision (que faire, à quel prix, combien) et ses preuves.
-- Rien hors de l'HV. À l'HV, trois niveaux :
--   normale (défaut) : la décision, sa raison, et seulement ce que Midas ou Auctionator ne montrent
--     pas (tes ventes, ton stock, tes occasions de flip ou d'artisanat) ;
--   courte : la décision et sa raison ;
--   détail (Maj enfoncée) : tous les chiffres et les preuves (marché, scans, habituel, équilibre).
-- Pas de flèche « → » : la police du jeu ne l'a pas (carré vide).
local _, ns = ...

-- Lignes du tooltip : { gauche, droite } ou { texte, r, g, b }. Mises en cache quelques secondes
-- (le jeu redemande le tooltip en continu tant que la souris reste dessus).
local GRAY, WHITE = { 0.8, 0.8, 0.8 }, { 1, 1, 1 }
local cache = {}

local function bookSummary(book)
  if not (book and book.levels and #book.levels > 0) then return nil end
  local qty, parts = 0, {}
  for i, l in ipairs(book.levels) do
    qty = qty + l[2]
    if i <= 3 then parts[#parts + 1] = ("%d × %s"):format(l[2], ns.money(l[1])) end
  end
  if #book.levels > 3 then parts[#parts + 1] = "…" end
  return qty, #book.levels, table.concat(parts, ", ")
end

-- Décision en tête : verdict coloré, raison et preuves en gris, avertissements en orange
-- (compact : le premier avertissement à la suite de la raison, 2 lignes en tout)
local function decision(L, id, compact, detail)
  local n = ns.Bags.Count(id)
  local d = ns.Decide.For(id, math.max(n, 1))
  if not d then return nil, n end
  local c = ns.Decide.COLORS[d.action] or WHITE
  L[#L + 1] = { ns.Decide.Line(d), r = c[1], g = c[2], b = c[3] }
  -- objet que tu fabriques : le prix à partir duquel la vente est rentable, coloré selon le prix du moment
  local cost, state = ns.Decide.CostLine(d)
  if cost then
    local cc = ns.Decide.COST_COLORS[state] or WHITE
    L[#L + 1] = { cost, r = cc[1], g = cc[2], b = cc[3] }
  end
  -- normale : la raison et la projection, sans les preuves (« scans : … · Midas : … · jeu : … »)
  local maxFacts = 0
  if detail then maxFacts = nil elseif compact then maxFacts = 2 end
  local why = ns.Decide.Why(d, nil, maxFacts, true)
  if compact and d.warn[1] then why = why .. " · |cffff9900" .. d.warn[1] .. "|r" end
  L[#L + 1] = { why, r = GRAY[1], g = GRAY[2], b = GRAY[3] }
  if not compact then
    for _, w in ipairs(d.warn) do L[#L + 1] = { w, r = 1, g = 0.6, b = 0 } end
  end
  return d, n
end

-- Une recherche faite après le dernier scan a vu moins cher que lui : le conseil est périmé
local function liveLine(L, id)
  local w = ns.Live and ns.Live.Warning(id)
  if w then L[#L + 1] = { w, r = 1, g = 0.6, b = 0 } end
end

-- Verdicts du bilan allumés sur les sacs : la raison de la bande de couleur de la case, à sa couleur
local function verdictLine(L, id)
  local v = ns.BagMarks and ns.BagMarks.VerdictIfReady(id)
  local spec = v and ns.BagMarks.VERDICT[v.kind]
  if not spec then return end
  L[#L + 1] = { ("Bilan : %s · %s"):format(spec.label, v.why or ""), r = spec.color[1], g = spec.color[2], b = spec.color[3] }
end

-- Ton historique de cet objet à l'HV (tous les courriers gardés, 60 j au plus) : ce qu'il t'a vraiment
-- rapporté, et la part de tes enchères qui partent ; en orange, le fait que tes enchères expirent
-- presque toujours (Tracker.PostRisk). Aucun conseil ici : la décision reste celle de Decide.
local function historyLines(L, id, compact)
  local T = ns.Tracker
  local h = T and T.ItemHistory and T.ItemHistory(id)
  if not h then return end
  local posts = h.salePosts + h.expPosts
  local risk, why = T.PostRisk(id)
  local r, g, b = 0.6, 0.6, 0.6
  if h.real > 0 then r, g, b = 0.25, 1, 0.25 elseif h.real < 0 then r, g, b = 1, 0.3, 0.3 end
  local head = ("Ton bilan à l'HV (%d j) : %s%s"):format(h.days, h.real > 0 and "+" or "", ns.money(h.real))
  if posts > 0 then
    head = head .. (" · %d enchère%s sur %d vendue%s"):format(h.salePosts, h.salePosts > 1 and "s" or "", posts,
      h.salePosts > 1 and "s" or "")
  end
  L[#L + 1] = { head, r = r, g = g, b = b }
  -- un fait de tes courriers, pas un second conseil : la décision, plus haut, reste celle de Decide
  if risk then L[#L + 1] = { "Tes enchères expirent souvent : " .. why, r = 1, g = 0.6, b = 0 } end
  if compact then return end
  local parts = {}
  if h.sold > 0 then parts[#parts + 1] = ("%d vendus à %s net/u"):format(h.sold, ns.money(h.revenue / h.sold)) end
  if h.lostDep > 0 and not risk then parts[#parts + 1] = ("dépôts perdus %s"):format(ns.money(h.lostDep)) end
  if h.bought > 0 then parts[#parts + 1] = ("%d achetés à %s/u"):format(h.bought, ns.money(h.spent / h.bought)) end
  if #parts > 0 then L[#L + 1] = { "  " .. table.concat(parts, " · "), r = 0.7, g = 0.7, b = 0.7 } end
end

local function build(id, detail)
  local db = ns.realmDB()
  local s = ns.Analysis.Get(id)
  local L = {}
  local function kv(a, b) L[#L + 1] = { a, b } end
  local function line(text, r, g, b) L[#L + 1] = { text, r = r or 1, g = g or 1, b = b or 1 } end

  local d, n = decision(L, id, false, detail)
  liveLine(L, id)
  if d and d.alt then line("Sinon : " .. ns.Decide.AltLine(d), 0.7, 0.7, 0.7) end
  verdictLine(L, id)
  if n > 0 then
    local c = ns.Prof.Char()
    kv("Tu en as", ("%d (sacs %d, banque %d)"):format(n, (c.bags or {})[id] or 0, (c.bank or {})[id] or 0))
  end
  -- prix de revient : seulement s'il en vient d'un achat ou d'une fabrication relevés (le reste vaut
  -- sa valeur brute, déjà dans la décision)
  if d and d.basis and d.basis.known > 0 then kv("Prix de revient", ns.Decide.UnitCostText(d.basis)) end

  -- Les chiffres derrière la décision (détail seulement : Midas et Auctionator montrent déjà
  -- le prix, la quantité en vente et le rythme des ventes)
  local book = db.book and ns.Scan.UnpackBook(db.book[id])
  local qty, levels, first = bookSummary(book)
  if detail and qty then kv(("En vente : %d u, %d prix"):format(qty, levels), first) end
  if detail and s then
    local v = s.surePerDay
    local per = not v and "?" or v >= 10 and ("%.0f"):format(v) or (("%.1f"):format(v):gsub("%.0$", ""))
    if s.measured then
      local st = s.stReliable and (", %.0f %% partent"):format(s.sellThrough * 100) or ""
      kv(("Ventes sûres /j (scans 0.9, %.0f h)"):format(s.obs9Hours), ("%s, %d j sur 7%s"):format(per, s.salesDays or 0, st))
    else
      -- avant 12 h de scans 0.9, le chiffre compte encore des retraits : on le dit
      kv("Disparitions /j (anciens scans)", ("%s, retraits compris"):format(per))
    end
    if s.stockDays then kv("Stock en rayon", ("%.1f j de ventes"):format(s.stockDays)) end
  end
  -- déjà cité dans les preuves de la décision, sauf quand elle dit PNJ
  local usual, src, days = ns.Analysis.UsualMin(id, s)
  if detail and usual and not (d and d.action ~= "PNJ") then kv(("Plus bas habituel (%s, %d j)"):format(src, days), ns.money(usual)) end
  local eqText = ns.Market and ns.Market.EqText(id)
  if detail and eqText and not (d and d.action ~= "PNJ") then kv("Prix auquel il part", eqText) end
  historyLines(L, id)
  -- le rachat PNJ est déjà dans la décision (sa ligne ou ses preuves) : seulement s'il n'y en a pas
  local sell = ns.Decide.VendorPrice(id)
  if detail and sell > 0 and not d then kv("Rachat par le PNJ /u", ns.money(sell)) end
  local vendor = db.vendor and db.vendor[id]
  -- (sauf si la ligne d'achat PNJ revendu à l'HV, plus bas, le dit déjà)
  local vfShown = vendor and s and not ns.Analysis.Stale() and ns.Analysis.VendorFlip(id, s, vendor, ns.Analysis.RealSales())
  if detail and vendor and vendor.p and vendor.p > 0 and not (vfShown and vfShown.reliable) then
    kv("Achat chez un PNJ /u", ("%s  (%s, %s)"):format(ns.money(vendor.p), vendor.npc or "?", vendor.zone or "?"))
  end

  -- Occasions d'achat : seulement celles qui reposent sur des ventes prouvées
  if s and not ns.Analysis.Stale() then
    local f = book and ns.Analysis.FlipFor(s, book)
    if f and f.kind == "stock" then
      line(("Flip à stocker : acheter %d jusqu'à %s, revendre %s au rebond (%d creux sur %d remontés, ~%s j) : ~+%s"):format(
        f.qty, ns.money(f.maxBuy), ns.money(f.resale), f.recovered, f.events, tostring(f.wait or "?"), ns.money(f.profit)), 0.4, 0.8, 1)
    elseif f then
      line(("Flip : acheter %d jusqu'à %s, revendre tout de suite %s : +%s"):format(
        f.qty, ns.money(f.maxBuy), ns.money(f.resale), ns.money(f.profit)), 0.4, 1, 0.4)
    end
    local vf = vendor and ns.Analysis.VendorFlip(id, s, vendor, ns.Analysis.RealSales())
    if vf and vf.reliable then
      line(("Achat PNJ %s/u (%s), revente HV : +%s/u net, ~%.0f/j"):format(ns.money(vendor.p), vendor.npc or "?",
        ns.money(vf.margin), vf.vol), 0.4, 1, 0.4)
    end
  end

  -- Métiers : tu le fabriques, ou il sert à une de tes recettes
  if ns.Prof then
    for _, list in pairs(ns.Prof.Recipes()) do
      local r = list[id]
      if r then
        -- le verdict unique de Decide (matière brute ou fabriqué), pas le prix de la décision du
        -- moment (0 pour « Garder », bradé pour « Attendre »)
        local rc = ns.Decide.RawOrCraft(id, r)
        if rc.cost and rc.ov then
          line(("Tu le fabriques : composants vendus bruts %s (coût %s), fabriqué %s (%s) : %s"):format(ns.money(rc.raw), ns.money(rc.cost),
            ns.money(rc.craft), rc.to, rc.ok and ("fabrique : +%s"):format(ns.money(rc.gain))
              or rc.gain > 0 and ("marge faible : +%s"):format(ns.money(rc.gain))
              or ("ne fabrique pas : %s"):format(ns.money(rc.gain))), 0.6, 0.9, 1)
        end
        break
      end
    end
    local uses = {}
    for _, list in pairs(ns.Prof.Recipes()) do
      for outId, r in pairs(list) do
        if r.r[id] then uses[#uses + 1] = ("%s (%d)"):format(r.n or (AHLedgerDB.items[outId] and AHLedgerDB.items[outId].n) or "?", r.r[id]) end
      end
    end
    -- Midas dit déjà « Used in N recipes » : la liste de tes recettes seulement en détail
    if detail and #uses > 0 then
      table.sort(uses)
      local more = #uses > 3 and (" +%d"):format(#uses - 3) or ""
      line("Composant de : " .. table.concat(uses, ", ", 1, math.min(3, #uses)) .. more, 0.6, 0.9, 1)
    end
  end
  return L
end

-- Version courte (option de l'infobulle à l'HV) : la décision et sa raison, 2 lignes sous le titre
-- (plus le verdict du bilan, quand ses bandes sont allumées sur les sacs, et l'avertissement de
-- recherche quand une recherche récente a vu moins cher que le dernier scan)
local function buildCompact(id)
  local L = {}
  decision(L, id, true)
  liveLine(L, id)
  verdictLine(L, id)
  historyLines(L, id, true)
  return L
end

local function addLines(tooltip, id, link)
  if not id or not AHLedgerDB or not ns.ahOpen then return end -- hors de l'HV : rien
  local mode = ns.Options.TooltipMode()
  local shiftHint = mode ~= "detail" and ns.Options.Get("ttShift")
  if mode == "off" then return end
  local now = GetTime and GetTime() or time()
  local sid = ns.Suffix and ns.Suffix.FromLink(link)
  local key = mode .. ":" .. id .. ":" .. (sid or 0)
  local c = cache[key]
  if not (c and c.ver == ns.dataVersion and c.opt == ns.optVersion and now - c.t < 3) then
    c = { t = now, ver = ns.dataVersion, opt = ns.optVersion, lines = mode == "compact" and buildCompact(id) or build(id, mode == "detail") }
    -- ce que vaut cette variante : la décision, elle, porte sur l'objet toutes variantes confondues
    local sfx = sid and ns.Suffix.TooltipLine(id, sid)
    if sfx then table.insert(c.lines, math.min(2, #c.lines + 1), { sfx, r = 0.4, g = 0.8, b = 1 }) end
    cache[key] = c
  end
  if #c.lines == 0 then return end
  tooltip:AddLine(" ")
  if shiftHint then
    tooltip:AddDoubleLine("|cff33ccffAHLedger|r", "Maj : détails", 1, 1, 1, 0.5, 0.5, 0.5)
  else
    tooltip:AddLine("|cff33ccffAHLedger|r")
  end
  for _, l in ipairs(c.lines) do
    if l[2] then
      tooltip:AddDoubleLine(l[1], l[2], GRAY[1], GRAY[2], GRAY[3], WHITE[1], WHITE[2], WHITE[3])
    else
      tooltip:AddLine(l[1], l.r, l.g, l.b, true)
    end
  end
  tooltip:Show()
end

local function linkFromTooltip(tooltip)
  if not tooltip.GetItem then return nil end
  local _, link = tooltip:GetItem()
  return link
end

if TooltipDataProcessor and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if tooltip == GameTooltip or tooltip == ItemRefTooltip then
      local link = data and data.hyperlink or linkFromTooltip(tooltip)
      ns.safe("tooltip", addLines, tooltip, data and data.id or ns.itemIdFromLink(link), link)
    end
  end)
else
  for _, tt in ipairs({ GameTooltip, ItemRefTooltip }) do
    if tt then tt:HookScript("OnTooltipSetItem", function(self)
      local link = linkFromTooltip(self)
      ns.safe("tooltip", addLines, self, ns.itemIdFromLink(link), link)
    end) end
  end
end
