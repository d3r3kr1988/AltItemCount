-- AltItemCount: shows on item tooltips how many of that item your other characters own.
-- Design goals: near-zero idle cost.
--   * No OnUpdate running while idle (a throttle frame shows itself only after a change).
--   * Inventory is only rescanned after bag/equipment changes, at most once per THROTTLE seconds.
--   * Tooltip work is a few table lookups per other character, no allocations beyond AddDoubleLine.

local match, format, tonumber, pairs = string.match, string.format, tonumber, pairs
local wipe = wipe or function(t) for k in pairs(t) do t[k] = nil end end

local THROTTLE = 0.5
local realm, me -- set at PLAYER_LOGIN; UnitName can return "Unknown" at file load
local DB, mine
local bankOpen = false

-- Container API differs between client generations; pick once at load.
local GetNumSlots, GetSlot
if C_Container and C_Container.GetContainerItemInfo then
    GetNumSlots = C_Container.GetContainerNumSlots
    GetSlot = function(bag, slot)
        local info = C_Container.GetContainerItemInfo(bag, slot)
        if info then return info.hyperlink, info.stackCount end
    end
else
    GetNumSlots = GetContainerNumSlots
    GetSlot = function(bag, slot)
        local _, count, _, _, _, _, link = GetContainerItemInfo(bag, slot)
        return link, count
    end
end

local NUM_BAGS = NUM_BAG_SLOTS or 4
local NUM_BANK = NUM_BANKBAGSLOTS or 6

local function ScanBag(bag, t)
    for slot = 1, (GetNumSlots(bag) or 0) do
        local link, count = GetSlot(bag, slot)
        if link then
            local id = tonumber(match(link, "item:(%d+)"))
            if id then t[id] = (t[id] or 0) + (count or 1) end
        end
    end
end

local function Scan()
    -- Carried: backpack, bags, and equipped gear. Tables are reused, not recreated.
    local bags = mine.bags
    wipe(bags)
    for bag = 0, NUM_BAGS do ScanBag(bag, bags) end
    for slot = 1, 19 do
        local link = GetInventoryItemLink("player", slot)
        if link then
            local id = tonumber(match(link, "item:(%d+)"))
            if id then bags[id] = (bags[id] or 0) + 1 end
        end
    end
    -- Bank is only readable while the bank window is open.
    if bankOpen then
        local bank = mine.bank
        wipe(bank)
        ScanBag(-1, bank)
        for bag = NUM_BAGS + 1, NUM_BAGS + NUM_BANK do ScanBag(bag, bank) end
    end
end

-- Throttle: hidden frame that only runs OnUpdate for one tick after something changes.
local timer, elapsed = CreateFrame("Frame"), 0
timer:Hide()
timer:SetScript("OnShow", function() elapsed = 0 end)
timer:SetScript("OnUpdate", function(self, e)
    elapsed = elapsed + e
    if elapsed >= THROTTLE then
        self:Hide()
        Scan()
    end
end)

-- Tooltip
local function AddCounts(tt, id)
    local added
    for name, c in pairs(DB) do
        if c ~= mine then
            local n = (c.bags[id] or 0) + (c.bank[id] or 0)
            if n > 0 then
                if not added then
                    tt:AddLine(" ")
                    added = true
                end
                tt:AddDoubleLine(c.label or name, n, 1, 1, 1, 1, 1, 1)
            end
        end
    end
    if added then tt:Show() end -- Show() recalculates the tooltip size
end

local function HookTooltips()
    if TooltipDataProcessor and Enum and Enum.TooltipDataType then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tt, data)
            if data and data.id and (tt == GameTooltip or tt == ItemRefTooltip) then
                AddCounts(tt, data.id)
            end
        end)
        return
    end
    for _, name in pairs({ "GameTooltip", "ItemRefTooltip" }) do
        local tt = _G[name]
        if tt then
            tt:HookScript("OnTooltipSetItem", function(self)
                if self.aicDone then return end -- some tooltips fire this twice
                self.aicDone = true
                local _, link = self:GetItem()
                local id = link and tonumber(match(link, "item:(%d+)"))
                if id then AddCounts(self, id) end
            end)
            tt:HookScript("OnTooltipCleared", function(self) self.aicDone = nil end)
        end
    end
end

-- Best available display name: prefer a variant that contains a space (first + last name).
local function FullName()
    local first = UnitName("player")
    local cands = {
        UnitFullName and (UnitFullName("player")) or nil,
        GetUnitName and (GetUnitName("player")) or nil,
        UnitPVPName and (UnitPVPName("player")) or nil,
    }
    for i = 1, 3 do
        local n = cands[i]
        if n and n ~= "" and n:find(" ", 1, true) then return n end
    end
    return first
end

-- Events
local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function(self, event)
    if event == "PLAYER_LOGIN" then
        realm, me = GetRealmName(), UnitName("player")
        AltItemCountDB = AltItemCountDB or {}
        AltItemCountDB[realm] = AltItemCountDB[realm] or {}
        DB = AltItemCountDB[realm]
        -- Key characters by GUID: names can collide (e.g. servers with first+last names
        -- where UnitName may return only the first name).
        local guid = UnitGUID("player")
        for k, c in pairs(DB) do
            if not c.guid then DB[k] = nil end -- purge older name-keyed entries
        end
        mine = DB[guid] or {}
        DB[guid] = mine
        mine.guid = guid
        mine.bags = mine.bags or {}
        mine.bank = mine.bank or {}

        local name = FullName()
        local _, class = UnitClass("player")
        local col = RAID_CLASS_COLORS and RAID_CLASS_COLORS[class]
        mine.label = col and format("|cff%02x%02x%02x%s|r", col.r * 255, col.g * 255, col.b * 255, name) or name

        HookTooltips()
        self:UnregisterEvent("PLAYER_LOGIN")
        self:RegisterEvent("BAG_UPDATE")
        self:RegisterEvent("PLAYER_EQUIPMENT_CHANGED")
        self:RegisterEvent("BANKFRAME_OPENED")
        self:RegisterEvent("BANKFRAME_CLOSED")
        timer:Show() -- initial scan
    elseif event == "BANKFRAME_OPENED" then
        bankOpen = true
        timer:Show()
    elseif event == "BANKFRAME_CLOSED" then
        -- Flush a pending scan while bank data is still readable, then stop touching the bank.
        if timer:IsShown() then
            timer:Hide()
            Scan()
        end
        bankOpen = false
    else
        timer:Show()
    end
end)

-- /aic        : list recorded characters
-- /aic names  : show what the name APIs return (for diagnosing name problems)
SLASH_ALTITEMCOUNT1 = "/aic"
SlashCmdList["ALTITEMCOUNT"] = function(msg)
    if msg == "names" then
        print("UnitName: " .. tostring(UnitName("player")))
        if UnitFullName then print("UnitFullName: " .. tostring((UnitFullName("player")))) end
        if GetUnitName then print("GetUnitName: " .. tostring((GetUnitName("player")))) end
        if UnitPVPName then print("UnitPVPName: " .. tostring((UnitPVPName("player")))) end
        print("UnitGUID: " .. tostring(UnitGUID("player")))
        return
    end
    if not DB then print("AltItemCount: not loaded yet") return end
    print("AltItemCount: recorded characters on " .. realm .. ":")
    for _, c in pairs(DB) do
        local n = 0
        for _ in pairs(c.bags) do n = n + 1 end
        for _ in pairs(c.bank) do n = n + 1 end
        print("  " .. (c.label or "?") .. (c == mine and " (this character)" or "") .. ": " .. n .. " item types")
    end
end
