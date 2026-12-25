-- AHLedger - Tes sacs et ta banque : ce que tu as, et pour chaque objet la décision de Decide.lua
-- (vendre à l'HV, au PNJ, tester, fabriquer, attendre).
--
-- Les sacs sont relus à l'HV et à la banque ; la banque est relue à chaque visite (et quand son
-- contenu change, banque ouverte), puis garde sa dernière photo. /ahl banque la relit à la demande.
local _, ns = ...

local Bags = {}
ns.Bags = Bags


-- C_Container lu à chaque appel (pas figé au chargement)
local function numSlots(bag)
  local C = C_Container
  if C and C.GetContainerNumSlots then return C.GetContainerNumSlots(bag) or 0 end
  return GetContainerNumSlots and GetContainerNumSlots(bag) or 0
end
local function slotItem(bag, slot)
  local C = C_Container
  if C and C.GetContainerItemInfo then
    local i = C.GetContainerItemInfo(bag, slot)
    if i then return i.itemID, i.stackCount, i.isBound, i.hyperlink end
    return nil
  end
  if GetContainerItemInfo then
    local _, count, _, _, _, _, link, _, _, id, isBound = GetContainerItemInfo(bag, slot)
    return id or ns.itemIdFromLink(link), count, isBound, link
  end
end

-- Contenu des sacs donnés : { [id] = nombre } (objets liés exclus), le nombre de cases lues, et les
-- variantes d'équipement { [id] = { [suffixe] = nombre } } (Decide leur donne leur propre prix)
local function read(bagList)
  local out, slots, sfx = {}, 0, {}
  for _, bag in ipairs(bagList) do
    local n = numSlots(bag)
    slots = slots + n
    for slot = 1, n do
      local id, count, bound, link = slotItem(bag, slot)
      if id and not bound then
        out[id] = (out[id] or 0) + (count or 1)
        local sid = ns.Suffix and ns.Suffix.FromLink(link)
        if sid then
          sfx[id] = sfx[id] or {}
          sfx[id][sid] = (sfx[id][sid] or 0) + 1
        end
      end
    end
  end
  return out, slots, sfx
end

-- Sacs portés : 0 (sac à dos) à 4, plus le sac de composants (5) sur les clients récents comme
-- Forever (NUM_TOTAL_EQUIPPED_BAG_SLOTS = 5). La banque : -1, puis ses sacs, qui suivent les tiens.
local function lastBag() return NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4 end
local function range(a, b, t)
  t = t or {}
  for i = a, b do t[#t + 1] = i end
  return t
end
local function bagList() return range(0, lastBag()) end
-- La banque du personnage. Sur Forever, elle est en onglets (Enum.BagIndex.CharacterBankTab_1, _2…),
-- comme les clients récents ; les anciens clients ont -1 puis les sacs de banque qui suivent les tiens.
-- On lit les deux (une case absente compte 0), sans jamais les sacs portés ni la banque de compte
-- (partagée entre tes personnages : elle serait comptée chez chacun).
local function bankList()
  local idx = type(Enum) == "table" and type(Enum.BagIndex) == "table" and Enum.BagIndex or {}
  local skip, seen, out = {}, {}, {}
  for i = 0, lastBag() do skip[i] = true end
  for i = 1, 10 do
    local a = idx["AccountBankTab_" .. i]
    if a then skip[a] = true end
  end
  local function add(b)
    if b and not skip[b] and not seen[b] then seen[b], out[#out + 1] = true, b end
  end
  add(idx.Bank or -1)
  for i = 1, 10 do add(idx["CharacterBankTab_" .. i]) end
  local first = lastBag() + 1
  for b = first, first + (NUM_BANKBAGSLOTS or 7) - 1 do add(b) end
  return out
end
Bags.BagList, Bags.BankList = bagList, bankList
-- Lecture d'une case avec repli sur les anciennes fonctions (BagMarks s'en sert aussi)
Bags.NumSlots, Bags.SlotItem = numSlots, slotItem

function Bags.ScanBags(silent)
  local c = ns.Prof.Char()
  local _
  c.bags, _, c.bagSfx = read(bagList())
  -- Avant la 0.9, le sac de composants était lu avec la banque : on retire une fois son contenu de
  -- l'ancienne photo de la banque (refaite proprement à ta prochaine visite)
  if c.bank and (c.bankLayout or 1) < 2 and lastBag() >= 5 then
    for id, n in pairs((read(range(5, lastBag())))) do
      local b = c.bank[id]
      if b then c.bank[id] = b > n and b - n or nil end
    end
  end
  c.bankLayout = 2
  ns.bagVersion = (ns.bagVersion or 0) + 1
  for id in pairs(c.bags) do ns.rememberItem(id) end
  if ns.UI and not silent then ns.UI.OnData() end
end

-- Relit la banque (ouverte). Retourne faux sans rien changer si aucune case n'est lisible : à
-- l'ouverture, le serveur envoie les onglets un instant après BANKFRAME_OPENED, et une photo vide
-- effacerait la bonne.
function Bags.ScanBank(silent)
  local c = ns.Prof.Char()
  local bank, slots, sfx = read(bankList())
  if slots == 0 then return false end
  -- cases annoncées mais encore vides alors que la photo précédente avait des objets : les onglets
  -- ne sont sans doute pas encore arrivés (un nouvel essai suit)
  if next(bank) == nil and c.bank and next(c.bank) ~= nil and (ns.bankEmptyTries or 0) < 3 then
    ns.bankEmptyTries = (ns.bankEmptyTries or 0) + 1
    return false
  end
  ns.bankEmptyTries = 0
  c.bank, c.bankSfx = bank, sfx
  c.bankLayout = 2
  ns.bagVersion = (ns.bagVersion or 0) + 1
  c.bankTime = time()
  for id in pairs(c.bank) do ns.rememberItem(id) end
  if ns.UI and not silent then ns.UI.OnData() end
  return true
end

local pending = false
local function scheduleBags()
  if pending then return end
  pending = true
  C_Timer.After(1, function()
    pending = false
    ns.safe("sacs", Bags.ScanBags)
  end)
end
-- Banque : relue 1 s après l'ouverture (puis jusqu'à 5 essais si ses onglets ne sont pas encore
-- arrivés), et quand son contenu change pendant la visite. Les sacs avec, puisqu'on déplace des
-- objets de l'un à l'autre. BANKFRAME_OPENED arrive aussi avec la fenêtre de banque de Daylight UI
-- (qui l'écoute elle-même).
local bankPending, bankTries = false, 0
local function scheduleBank(delay)
  if bankPending then return end
  bankPending = true
  C_Timer.After(delay or 1, function()
    bankPending = false
    if not ns.bankOpen then return end
    local done
    if not ns.safe("banque", function() done = Bags.ScanBank(true) end) then return end
    -- les sacs une fois la banque lue : un seul rafraîchissement, avec les deux photos à jour
    if done then ns.safe("sacs", Bags.ScanBags) end
    if done then bankTries = 0
    elseif bankTries < 5 then
      bankTries = bankTries + 1
      scheduleBank(1)
    end
  end)
end
Bags.ScheduleBank = scheduleBank

-- Hors de l'HV et de la banque, AHLedger ne lit rien : les sacs sont relus à l'ouverture de l'HV ou
-- de la banque, et quand ils changent pendant qu'elle est ouverte.
ns.on("AUCTION_HOUSE_SHOW", scheduleBags)
ns.on("BAG_UPDATE_DELAYED", function()
  if ns.bankOpen then scheduleBank(1) elseif ns.ahOpen then scheduleBags() end
end)
ns.on("BANKFRAME_OPENED", function() bankTries, ns.bankEmptyTries = 0, 0; scheduleBank(1) end)
-- Filet : le banquier passe aussi par le gestionnaire d'interactions des clients récents
local function isBanker(kind)
  local k = type(Enum) == "table" and Enum.PlayerInteractionType
  return type(k) == "table" and kind ~= nil and (kind == k.Banker or kind == k.CharacterBanker)
end
ns.on("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", function(kind)
  if isBanker(kind) then ns.bankOpen = true; bankTries, ns.bankEmptyTries = 0, 0; scheduleBank(1) end
end)
ns.on("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", function(kind)
  if isBanker(kind) then ns.bankOpen = false end
end)
for _, e in ipairs({ "PLAYERBANKSLOTS_CHANGED", "BANK_TABS_CHANGED", "PLAYERREAGENTBANKSLOTS_CHANGED" }) do
  ns.on(e, function() if ns.bankOpen then bankTries = 0; scheduleBank(1) end end)
end

-- Conseil pour un objet possédé en n exemplaires : la décision de Decide, sous la forme qu'attendent
-- l'vue « Sacs et banque » et le rapport. nil : moins de 1 pa en tout, ou rien à en faire.
function Bags.Advise(id, n)
  local d = ns.Decide.For(id, n)
  if not d or (d.value or 0) < ns.Decide.MIN_VALUE then return nil end
  return { id = id, s = d.s, count = n, vendor = d.vendor, d = d, action = d.action,
           post = (d.action == "HV" or d.action == "Tester") and d.post or nil, postQty = d.qty,
           unit = d.unit, value = d.value, why = ns.Decide.Why(d), craftUp = d.craft }
end

-- Combien tu en as (sacs + banque)
function Bags.Count(id)
  local c = ns.Prof.Char()
  return ((c.bags or {})[id] or 0) + ((c.bank or {})[id] or 0)
end

-- Variantes à suffixe que tu as de cet objet : { [suffixe] = nombre }, ou nil
function Bags.Suffixes(id)
  local c = ns.Prof.Char()
  local a, b = (c.bagSfx or {})[id], (c.bankSfx or {})[id]
  if not (a and b) then return a or b end
  local out = {}
  for _, t in ipairs({ a, b }) do for sid, n in pairs(t) do out[sid] = (out[sid] or 0) + n end end
  return out
end

-- Pastille d'un objet des sacs : { kind = décision } ou nil (garder, attendre, rien à dire)
Bags.COLORS = ns.Decide.COLORS
function Bags.Compare(id)
  local d = ns.Decide.For(id, math.max(Bags.Count(id), 1))
  if d and ns.Decide.MARKS[d.action] then return { kind = d.action, d = d } end
end

function Bags.Advice()
  local c = ns.Prof.Char()
  local all = {}
  for id, n in pairs(c.bags or {}) do all[id] = { n, "sacs" } end
  for id, n in pairs(c.bank or {}) do
    if all[id] then all[id][1], all[id][2] = all[id][1] + n, "sacs+banque" else all[id] = { n, "banque" } end
  end
  local out = {}
  for id, v in pairs(all) do
    local e = Bags.Advise(id, v[1])
    if e then
      e.where, e.bags, e.bank = v[2], (c.bags or {})[id] or 0, (c.bank or {})[id] or 0
      out[#out + 1] = e
    end
  end
  return out
end
