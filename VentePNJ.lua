-- AHLedger - Vente au marchand de ce que l'HV a classé « Vendre au PNJ ».
--
-- À la fermeture de l'HV, on garde une photo des décisions pour ce qui est dans tes sacs (par
-- personnage, dans les SavedVariables) : la liste survit à la sortie de l'HV et à la déconnexion.
-- Chez un marchand, un bouton « AHLedger : vendre au PNJ » propose de vendre ces objets. Rien ne se
-- vend sans ton clic, puis ta confirmation (comme les addons qui vendent la camelote grise).
-- La même photo donne les pastilles et les bandes HV / PNJ des sacs hors de l'HV (BagMarks).
local _, ns = ...

local VP = {}
ns.VentePNJ = VP

VP.STEP = 0.2   -- secondes entre deux ventes : le serveur suit, et tu peux fermer le marchand pour arrêter
VP.MAX_AGE = 7 * 86400 -- au-delà, la photo est jugée trop vieille : le bouton le dit

local function char() return ns.Prof.Char() end
function VP.Snap() return char().sellSnap end

-- Lecture d'une case : id, quantité, liée, verrouillée, sans valeur chez le marchand
local function slotFull(bag, slot)
  local C = C_Container
  if C and C.GetContainerItemInfo then
    local i = C.GetContainerItemInfo(bag, slot)
    if i then return i.itemID, i.stackCount or 1, i.isBound, i.isLocked, i.hasNoValue end
    return nil
  end
  if GetContainerItemInfo then
    local _, count, locked, _, _, _, link, _, noValue, id, isBound = GetContainerItemInfo(bag, slot)
    id = id or ns.itemIdFromLink(link)
    if id then return id, count or 1, isBound, locked, noValue end
  end
end
VP.SlotFull = slotFull

-- La case porte un suffixe qui se vend mieux à l'HV : la photo est par objet, toutes variantes, et la
-- pièce a pu arriver (courrier) après la fermeture de l'HV. On ne la vend jamais avec le lot.
local function worthAH(bag, slot, id)
  local _, _, _, link = ns.Bags.SlotItem(bag, slot)
  return ns.Decide.Variant(id, ns.Suffix and ns.Suffix.FromLink(link)) ~= nil
end
VP.WorthAH = worthAH

local function useItem(bag, slot)
  local C = C_Container
  if C and C.UseContainerItem then return C.UseContainerItem(bag, slot) end
  if UseContainerItem then return UseContainerItem(bag, slot) end
end

-- Photo des décisions : calculée par morceaux (comme les pastilles) pour ne pas figer l'image à la
-- fermeture de l'HV. Ce qui est déjà en cache (sacs affichés, pastilles) ne coûte rien.
local function stopper()
  local clock = debugprofilestop
  if clock then
    local t0 = clock()
    return function() return clock() - t0 > 3 end
  end
  local n = 0 -- hors jeu (tests) : par paquets
  return function() n = n + 1; return n % 25 == 0 end
end

local job
local function finish(kinds, pnj)
  local c = char()
  local snap = { t = time(), kinds = kinds, pnj = pnj }
  -- verdicts du bilan (perte, stop, prix) : seulement s'ils sont déjà calculés, sinon on garde les anciens
  local M = ns.BagMarks
  if M and M.VerdictsReady and M.VerdictsReady() then
    local v = {}
    for id, e in pairs(M.Verdicts()) do v[id] = e.kind end
    snap.verdicts = v
  elseif c.sellSnap then
    snap.verdicts = c.sellSnap.verdicts
  end
  c.sellSnap = snap
  if M then M.Refresh() end
end

local step
-- une erreur ne doit pas bloquer les photos suivantes : job est oublié
local function again()
  C_Timer.After(0, function() if not ns.safe("liste PNJ", step) then job = nil end end)
end
function step()
  local stop = stopper()
  if not (ns.Analysis.Build(stop) and ns.Suffix.Build(stop)) then return again() end
  while job.i <= #job.ids do
    local id = job.ids[job.i]
    -- décision gardée dès qu'elle est calculée : un scan pendant le calcul ne fait pas tout refaire d'un coup
    local d = ns.Decide.For(id, math.max(ns.Bags.Count(id), 1))
    if d and ns.Decide.MARKS[d.action] then job.kinds[id] = d.action end
    if d and d.action == "PNJ" then job.pnj[id] = { unit = d.unit or d.vendor or 0 }
    -- une variante part à l'HV, le reste du lot au marchand : worthAH protège la bonne pièce
    elseif d and d.rest and d.rest.action == "PNJ" then job.pnj[id] = { unit = d.rest.unit } end
    job.i = job.i + 1
    if stop() then return again() end
  end
  local done = job
  job = nil
  finish(done.kinds, done.pnj)
end

-- Refait la photo à partir des sacs relus à l'HV (et de la banque connue)
function VP.Snapshot()
  local c = char()
  local ids, seen = {}, {}
  for _, t in ipairs({ c.bags or {}, c.bank or {} }) do
    for id in pairs(t) do
      if not seen[id] then seen[id] = true; ids[#ids + 1] = id end
    end
  end
  table.sort(ids)
  local fresh = not job
  job = { ids = ids, i = 1, kinds = {}, pnj = {} }
  if fresh then again() end
end

-- Décision gardée pour un objet hors de l'HV : "HV", "PNJ", "Tester", "Fabriquer" ou nil
function VP.Kind(id)
  local s = VP.Snap()
  return s and s.kinds and s.kinds[id]
end
-- L'objet (ou une partie de ses variantes) est à vendre au marchand
function VP.InPlan(id)
  local s = VP.Snap()
  return s and s.pnj and s.pnj[id] ~= nil
end
function VP.Verdict(id)
  local s = VP.Snap()
  local k = s and s.verdicts and s.verdicts[id]
  return k and { kind = k }
end

-- Ce qui est à vendre maintenant dans tes sacs : { list = { {bag, slot, id, n} }, items = { [id] = n },
-- total (cuivre), count (objets différents) }
function VP.Plan()
  local s = VP.Snap()
  local out = { list = {}, items = {}, total = 0, count = 0 }
  if not (s and s.pnj) then return out end
  for _, bag in ipairs(ns.Bags.BagList()) do
    for slot = 1, ns.Bags.NumSlots(bag) do
      local id, n, isBound, locked, noValue = slotFull(bag, slot)
      if id and s.pnj[id] and not isBound and not locked and not noValue and not worthAH(bag, slot, id) then
        out.list[#out.list + 1] = { bag = bag, slot = slot, id = id, n = n }
        if not out.items[id] then out.count = out.count + 1 end
        out.items[id] = (out.items[id] or 0) + n
        local meta = AHLedgerDB.items[id]
        local each = (meta and meta.s) or s.pnj[id].unit or 0
        out.total = out.total + each * n
      end
    end
  end
  return out
end

local function plain(id)
  local m = AHLedgerDB.items[id]
  return m and m.n or ("#" .. tostring(id))
end

local function ago(sec)
  if sec < 3600 then return ("%d min"):format(math.max(1, math.floor(sec / 60))) end
  if sec < 86400 then return ("%d h"):format(math.floor(sec / 3600)) end
  return ("%d j"):format(math.floor(sec / 86400))
end

-- Vente, une case toutes les VP.STEP secondes ; s'arrête si le marchand se ferme
local selling
function VP.Sell()
  if selling then return end
  if not ns.merchantOpen then ns.print("Ouvre un marchand pour vendre ta liste « Vendre au PNJ ».") return end
  local plan = VP.Plan()
  if #plan.list == 0 then ns.print("Rien à vendre au PNJ dans tes sacs.") return end
  selling = { i = 1, list = plan.list, sold = 0, n = 0, money = GetMoney and GetMoney() or 0 }
  local function nextOne()
    local job2 = selling
    if not job2 then return end
    if not ns.merchantOpen then
      ns.print(("Vente au PNJ arrêtée (marchand fermé) : %d case(s) vendue(s)."):format(job2.sold))
      selling = nil
      VP.UpdateButton()
      return
    end
    local e = job2.list[job2.i]
    if not e then
      local gain = GetMoney and (GetMoney() - job2.money) or 0
      ns.print(("Vendu au PNJ : %d case(s), %d objet(s)%s. Rachat possible chez le marchand (12 derniers)."):format(
        job2.sold, job2.n, gain > 0 and (" pour " .. ns.money(gain)) or ""))
      selling = nil
      VP.UpdateButton()
      return
    end
    job2.i = job2.i + 1
    -- la case doit toujours contenir le même objet (tu as pu bouger tes sacs)
    local id, n, isBound, locked = slotFull(e.bag, e.slot)
    if id == e.id and not isBound and not locked and not worthAH(e.bag, e.slot, id) then
      useItem(e.bag, e.slot)
      job2.sold, job2.n = job2.sold + 1, job2.n + (n or 0)
    end
    C_Timer.After(VP.STEP, function() if not ns.safe("vente PNJ", nextOne) then selling = nil end end)
  end
  if not ns.safe("vente PNJ", nextOne) then selling = nil end
end

-- Fenêtre de confirmation (la vente ne part qu'à « Vendre »)
local function confirm()
  local plan = VP.Plan()
  if plan.count == 0 then ns.print("Rien à vendre au PNJ dans tes sacs.") return end
  if StaticPopupDialogs and StaticPopup_Show then
    StaticPopupDialogs.AHLEDGER_VENTE_PNJ = StaticPopupDialogs.AHLEDGER_VENTE_PNJ or {
      text = "%s", button1 = "Vendre", button2 = "Annuler", timeout = 0, whileDead = false,
      hideOnEscape = true, preferredIndex = 3,
      OnAccept = function() ns.safe("vente PNJ", VP.Sell) end,
    }
    local names = {}
    for id in pairs(plan.items) do names[#names + 1] = plain(id) end
    table.sort(names)
    local list = table.concat(names, ", ", 1, math.min(#names, 5)) .. (#names > 5 and (", … (+%d)"):format(#names - 5) or "")
    local snap = VP.Snap()
    local old = snap and snap.t and time() - snap.t > VP.MAX_AGE
    StaticPopup_Show("AHLEDGER_VENTE_PNJ", ("AHLedger : vendre au marchand %d objet(s) classés « Vendre au PNJ » pour environ %s ?\n%s%s"):format(
      plan.count, ns.money(plan.total), list, old and "\n(liste vieille de plus de 7 j : repasse à l'HV pour la refaire)" or ""))
  else
    VP.Sell()
  end
end
VP.Confirm = confirm

-- Bouton sur la fenêtre du marchand
local function tip(self)
  local plan, s = VP.Plan(), VP.Snap()
  GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
  GameTooltip:AddLine("AHLedger : vendre au PNJ")
  if s and s.t then
    local age = time() - s.t
    GameTooltip:AddLine(("Liste faite à ta dernière visite à l'HV, il y a %s%s."):format(ago(age),
      age > VP.MAX_AGE and " : un peu vieille, repasse à l'HV pour la refaire" or ""), 0.8, 0.8, 0.8, true)
  end
  local names = {}
  for id, n in pairs(plan.items) do names[#names + 1] = { plain(id), n } end
  table.sort(names, function(a, b) return a[1] < b[1] end)
  for k, e in ipairs(names) do
    if k > 20 then GameTooltip:AddLine(("… et %d autre(s)"):format(#names - 20), 0.8, 0.8, 0.8); break end
    GameTooltip:AddLine(("%s x%d"):format(e[1], e[2]), 1, 1, 1)
  end
  GameTooltip:AddLine(("Clic : vendre (avec confirmation). Ferme le marchand pour arrêter."), 0.5, 0.8, 1, true)
  GameTooltip:Show()
end

function VP.UpdateButton()
  local b = VP.button
  if not b then return end
  if not ns.merchantOpen then b:Hide() return end
  -- prix des suffixes calculés par morceaux d'abord : ouvrir un marchand ne doit pas figer l'image
  if ns.Suffix and not ns.Suffix.Ready() then ns.Suffix.Warm(VP.UpdateButton) return end
  local plan = VP.Plan()
  if plan.count == 0 or selling then b:Hide() return end
  b:SetText(("Vendre au PNJ : %d (%s)"):format(plan.count, ns.money(plan.total)))
  b:Show()
end

function VP.MakeButton()
  if VP.button then return VP.button end
  local parent = MerchantFrame
  if not parent then return nil end
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(200, 22)
  b:SetPoint("TOPRIGHT", parent, "BOTTOMRIGHT", 0, -2)
  b:SetScript("OnClick", function() ns.safe("vente PNJ", confirm) end)
  b:SetScript("OnEnter", function(self) ns.safe("vente PNJ", tip, self) end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  b:Hide()
  VP.button = b
  return b
end

ns.on("AUCTION_HOUSE_CLOSED", function() ns.safe("liste PNJ", VP.Snapshot) end)
ns.on("MERCHANT_SHOW", function()
  ns.safe("vente PNJ", function() VP.MakeButton(); VP.UpdateButton() end)
  if ns.BagMarks then C_Timer.After(0, function() ns.safe("pastilles", ns.BagMarks.Refresh) end) end
end)
ns.on("MERCHANT_CLOSED", function() if VP.button then VP.button:Hide() end end)
ns.on("BAG_UPDATE_DELAYED", function()
  if ns.merchantOpen and not selling then ns.safe("vente PNJ", VP.UpdateButton) end
end)
