---@class AddonEnv
local _addon = select(2, ...);
local GetItemInfo = _addon.api.GetItemInfo;

local ITEM_SLOTS = {
    [1] = "head",
    [2] = "neck",
    [3] = "shoulder",
    [5] = "chest",
    [6] = "waist",
    [7] = "legs",
    [8] = "feet",
    [9] = "wrist",
    [10] = "hands",
    [11] = "finger 1",
    [12] = "finger 2",
    [13] = "trinket 1",
    [14] = "trinket 2",
    [15] = "back",
    [16] = "main hand",
    [17] = "off hand",
    [18] = "ranged",
};

---@type table<integer,boolean|integer,nil>
local missingItems = { _count = 0 };
---@type table<integer, integer>
local items = {};
---@type table<integer, integer>
local sets = {};
---@type table<string, integer|nil>
local weaponSubClass = {
    mainhand = nil,
    offhand = nil,
    ranged = nil
};
---A weapon slot changed since UpdateItems last looked.
local weaponChanged = false;

---Set weapon attack speed and base damage from the item's tooltip data.
-- Uses the structured tooltip API (C_TooltipInfo) instead of scanning a hidden GameTooltip's font
-- strings, which is fragile on the Mainline client. Falls back to 2.0 speed / 1-1 damage when the
-- item data isn't available (yet) or the text is restricted.
---@param itemId integer|nil
---@param key string mainhand, offhand or ranged
local function SetWeaponBaseDmgAndSpeed(itemId, key)
    local speed = 2;
    local dmgLow = 1;
    local dmgHigh = 1;

    local data = itemId and C_TooltipInfo and C_TooltipInfo.GetItemByID and C_TooltipInfo.GetItemByID(itemId);
    if data and data.lines then
        for _, line in ipairs(data.lines) do
            local textl, textr = line.leftText, line.rightText;
            if type(textl) == "string" and type(textr) == "string"
                and not _addon.api.IsSecret(textl) and not _addon.api.IsSecret(textr) then
                local dl = tonumber(strmatch(textl, "(%d+) %- %d+"));
                local dh = tonumber(strmatch(textl, "%d+ %- (%d+)"));
                -- A decimal comma on German, French, Spanish, Russian, ... clients ("Tempo 2,60").
                local s = strmatch(textr, " (%d[%.,]%d%d)");
                s = s and tonumber((s:gsub(",", ".")));
                if dl and dh and s then
                    speed = s;
                    dmgLow = dl;
                    dmgHigh = dh;
                    break;
                end
            end
        end
    end

    local stats = _addon.stats;
    stats.baseAttackSpeed[key] = speed;
    stats.weaponBaseDamage[key].min = dmgLow;
    stats.weaponBaseDamage[key].max = dmgHigh;
end

-- Empty slots until items are read, the same values as after taking a weapon off (an empty main hand is unarmed,
-- 2.0 speed; Seal of Righteousness scales with it).
for _, key in ipairs({ "mainhand", "offhand", "ranged" }) do
    SetWeaponBaseDmgAndSpeed(nil, key);
end

--- Update set item count and add/remove buffs as needed
---@param setId integer
---@param change integer
local function UpdateSet(setId, change)
    if sets[setId] == nil then
        sets[setId] = change;
    else
        sets[setId] = sets[setId] + change;
    end

    local newCount, oldCount = sets[setId], sets[setId] - change;
    local setData = _addon.itemSetData[setId];

    _addon.util.PrintDebug(("Updating set: %s (%d -> %d)"):format(setData.name, oldCount, newCount));

    local changed = false;
    for k, effectData in ipairs(setData.effects) do
        local bname = string.format("%s%d-%dp", setData.name, k, effectData.need);
        if effectData.need <= newCount then
            if effectData.need > oldCount then
                _addon.util.PrintDebug(("Add set bonus %s"):format(bname));
                _addon:ApplyAuraEffect(bname, effectData, effectData.value, -1, true);
                changed = true;
            end
        else
            if effectData.need <= oldCount then
                _addon.util.PrintDebug(("Remove set bonus %s"):format(bname));
                _addon:RemoveAuraEffect(bname, effectData, effectData.value, -1, true);
                changed = true;
            end
        end
    end

    -- The item itself may have no effects of its own, so this is the only recalculation for a set bonus.
    if changed then
        _addon:TriggerUpdate();
    end
end

--- Equip item for slot
---@param itemId integer
---@param slotId integer
local function EquipItem(itemId, slotId)
    _addon.util.PrintDebug("Item " .. itemId .. " -> Slot " .. slotId);
    local itemName, _, _, _, _, _, itemSubTypeName, _, _, _, _, classID, subclassID = GetItemInfo(itemId);
    local setId                                                                     = _addon.setItemData[itemId];

    if itemName == nil then
        if not missingItems[itemId] then
            missingItems[itemId] = true;
            missingItems._count = missingItems._count + 1;
            _addon.util.PrintDebug("Don't have data for item " .. itemId .. " slot " .. slotId .. ", waiting for data");
        end
        return;
    end

    if slotId >= 16 and slotId <= 18 then
        weaponChanged = true;
        if classID == Enum.ItemClass.Weapon then
            _addon.util.PrintDebug(ITEM_SLOTS[slotId] .. " is now " .. itemSubTypeName);
            if slotId == 16 then
                weaponSubClass.mainhand = subclassID;
                SetWeaponBaseDmgAndSpeed(itemId, "mainhand");
            elseif slotId == 17 then
                weaponSubClass.offhand = subclassID;
                SetWeaponBaseDmgAndSpeed(itemId, "offhand");
            elseif slotId == 18 then
                weaponSubClass.ranged = subclassID;
                SetWeaponBaseDmgAndSpeed(itemId, "ranged");
            end
        else
            _addon.util.PrintDebug(ITEM_SLOTS[slotId] .. " is not a weapon, leaving empty");
            if slotId == 16 then
                weaponSubClass.mainhand = nil;
                SetWeaponBaseDmgAndSpeed(nil, "mainhand");
            elseif slotId == 17 then
                weaponSubClass.offhand = nil;
                SetWeaponBaseDmgAndSpeed(nil, "offhand");
            elseif slotId == 18 then
                weaponSubClass.ranged = nil;
                SetWeaponBaseDmgAndSpeed(nil, "ranged");
            end
        end
    end

    if _addon.itemEffects[itemId] then
        for _, effect in ipairs(_addon.itemEffects[itemId]) do
            _addon:ApplyAuraEffect(itemName, effect, effect.value, -1, true);
        end
        _addon:TriggerUpdate();
    end

    if setId then
        _addon.util.PrintDebug("Item is in a set");
        UpdateSet(setId, 1);
    end

    items[slotId] = itemId;
end

--- Unequip previously equipped item
---@param slotId integer
local function UnequipItem(slotId)
    local itemName = GetItemInfo(items[slotId]);
    local setId = _addon.setItemData[items[slotId]];

    if _addon.itemEffects[items[slotId]] then
        for _, effect in ipairs(_addon.itemEffects[items[slotId]]) do
            _addon:RemoveAuraEffect(itemName, effect, effect.value, -1, true);
        end
        _addon:TriggerUpdate();
    end

    if setId then
        _addon.util.PrintDebug("Item was in a set");
        UpdateSet(setId, -1);
    end

    items[slotId] = nil;

    if slotId >= 16 and slotId <= 18 then
        weaponChanged = true;
        _addon.util.PrintDebug(ITEM_SLOTS[slotId] .. " is now unarmed");
        if slotId == 16 then
            weaponSubClass.mainhand = nil;
            SetWeaponBaseDmgAndSpeed(nil, "mainhand");
        elseif slotId == 17 then
            weaponSubClass.offhand = nil;
            SetWeaponBaseDmgAndSpeed(nil, "offhand");
        elseif slotId == 18 then
            weaponSubClass.ranged = nil;
            SetWeaponBaseDmgAndSpeed(nil, "ranged");
        end
    end

    _addon.util.PrintDebug("Slot " .. slotId .. " empty");
end

--- Update all item slots
local function UpdateItems()
    -- A secret item ID, durability or link (combat restrictions, see system/combat.lua; not known to happen) can't
    -- be compared or looked up: keep the current items and read again once the restriction lifts.
    local IsSecret = _addon.api.IsSecret;
    for slot in pairs(ITEM_SLOTS) do
        if IsSecret(GetInventoryItemID("player", slot)) or IsSecret(GetInventoryItemDurability(slot)) then
            _addon.combat.MarkStale();
            return;
        end
    end
    if IsSecret(GetInventoryItemLink("player", 1)) then
        _addon.combat.MarkStale();
        return;
    end

    _addon.util.PrintDebug("Update items");
    for slot, slotName in pairs(ITEM_SLOTS) do
        local itemId = GetInventoryItemID("player", slot);
        if itemId ~= nil then
            local durability = GetInventoryItemDurability(slot);
            if items[slot] ~= itemId then
                if items[slot] ~= nil then
                    _addon.util.PrintDebug("Unequip old item from slot " .. slotName);
                    UnequipItem(slot);
                end
                if durability == nil or durability > 0 then
                    _addon.util.PrintDebug("Equip new item " .. itemId .. " in slot " .. slotName);
                    EquipItem(itemId, slot);
                end
            else
                if durability ~= nil and durability == 0 then
                    _addon.util.PrintDebug("Unequip item " .. itemId .. " in slot " .. slotName .. " because it is broken");
                    UnequipItem(slot);
                end
            end
        else
            if items[slot] ~= nil then
                _addon.util.PrintDebug("Unequip old item from slot " .. slotName);
                UnequipItem(slot);
            end
        end
    end

    -- Handle meta gems.
    -- 99 is used for meta gem item slot ID internally.
    if items[1] then
        local gem1p, gem2p, gem3p = strmatch(GetInventoryItemLink("player", 1), "Hitem:%d+:%d*:(%d*):(%d*):(%d*):");
        local gem1 = tonumber(gem1p)--[[@as integer]];
        local gem2 = tonumber(gem2p)--[[@as integer]];
        local gem3 = tonumber(gem3p)--[[@as integer]];
        local gemId;
        -- Only meta gems should ever have item effects defined.
        if _addon.itemEffects[gem1] then
            gemId = gem1;
        elseif _addon.itemEffects[gem2] then
            gemId = gem2;
        elseif _addon.itemEffects[gem3] then
            gemId = gem3;
        end
        if items[99] ~= gemId then
            if items[99] ~= nil then
                UnequipItem(99);
            end
            if gemId then
                EquipItem(gemId, 99);
            end
        end
    elseif items[99] then
        UnequipItem(99);
    end

    -- Weapon-restricted talents (Two-Handed Weapon Specialization) and the weapon's speed and damage (Seal of
    -- Righteousness) follow the weapon, also when it changes without UNIT_INVENTORY_CHANGED: its data arriving
    -- late, or it breaking or being repaired.
    if weaponChanged then
        weaponChanged = false;
        _addon.UpdateWeaponRestrictedAuras();
        _addon:TriggerUpdate();
    end
end

_addon.events.Register("UPDATE_INVENTORY_DURABILITY", function () UpdateItems() end);
_addon.events.Register("PLAYER_ENTERING_WORLD", function() UpdateItems() end);
_addon.events.Register("UNIT_INVENTORY_CHANGED", function(unit) if unit == "player" then UpdateItems() end end);
_addon.combat.OnResync(UpdateItems);
---Handle item update after received item data. The event fires for every item whose data arrives, and
---again for the same item when something queried it meanwhile; only the first arrival of an item still
---waited for counts, or _count would go negative and never reach 0 again.
---@param itemId integer
_addon.events.Register("GET_ITEM_INFO_RECEIVED", function (itemId)
    if missingItems[itemId] ~= true then return end
    missingItems[itemId] = nil;
    missingItems._count = missingItems._count - 1;
    if missingItems._count == 0 then
        _addon.util.PrintDebug("Data for all items received, updating items");
        UpdateItems();
    end
end);

--- Return true if a two handed weapon is in the main hand slot
function _addon:IsTwoHandEquipped()
    return weaponSubClass.mainhand and
        bit.band(bit.lshift(1, weaponSubClass.mainhand), self.CONST.WEAPON_TYPES_MASK.TWO_HAND) > 0;
end

--- Return true if a one handed weapon is in the main hand slot
function _addon:IsOneHandEquipped()
    return weaponSubClass.mainhand and
        bit.band(bit.lshift(1, weaponSubClass.mainhand), self.CONST.WEAPON_TYPES_MASK.ONE_HAND) > 0;
end

--- Return true if a weapon is in the mainhand slot
function _addon:IsMainHandWeaponEquipped()
    return weaponSubClass.mainhand and bit.band(bit.lshift(1, weaponSubClass.mainhand), self.CONST.WEAPON_TYPES_MASK.MELEE) > 0;
end

--- Return true if a weapon is in the offhand slot
function _addon:IsOffHandWeaponEquipped()
    return weaponSubClass.offhand and bit.band(bit.lshift(1, weaponSubClass.offhand), self.CONST.WEAPON_TYPES_MASK.MELEE) > 0;
end

--- Return true if the given weapon class is equipped
---@param weaponSubClassId integer
---@param slot string mainhand, offhand or ranged
function _addon:IsWeaponTypeEquipped(weaponSubClassId, slot)
    assert(slot == "mainhand" or slot == "offhand" or slot == "ranged", "Invalid weapon slot!");
    return weaponSubClass[slot] == weaponSubClassId;
end

---Check if weapon types are equipped.
---@param weaponSubClassMask integer The mask of possible weapontypes
---@param slot string mainhand, offhand or ranged
---@return boolean
function _addon:IsWeaponTypeMaskEquipped(weaponSubClassMask, slot)
    if slot then
        assert(slot == "mainhand" or slot == "offhand" or slot == "ranged", "Invalid weapon slot!");
        return weaponSubClass[slot] ~= nil and bit.band(bit.lshift(1, weaponSubClass[slot]), weaponSubClassMask) > 0;
    end

    for _, subClass in pairs(weaponSubClass) do
        if bit.band(bit.lshift(1, subClass), weaponSubClassMask) > 0 then
            return true;
        end
    end
    return false;
end

--- Return true if both weapon slots have a weapon equipped
function _addon:IsDualWieldEquipped()
    return self:IsMainHandWeaponEquipped() and self:IsOffHandWeaponEquipped();
end

--- Return WEAPON_SUBCLASS for weapon in given slot if a weapon is equipped
---@param slot string @mainhand, offhand or ranged
---@return integer|nil
function _addon:GetWeaponType(slot)
    assert(slot == "mainhand" or slot == "offhand" or slot == "ranged", "Invalid weapon slot!");
    return weaponSubClass[slot];
end

--- Return WEAPON_TYPES_MASK for weapon in given slot if a weapon is equipped
---@param slot string @mainhand, offhand or ranged
---@return integer|nil
function _addon:GetWeaponTypeMask(slot)
    assert(slot == "mainhand" or slot == "offhand" or slot == "ranged", "Invalid weapon slot!");
    if not weaponSubClass[slot] then return end
    return bit.lshift(1, weaponSubClass[slot]);
end

--- (DEBUG) Equip item to test effects. It will just overwrite the slot!
---@param itemId integer
---@param slotId integer
function _addon:DebugEquipItem(itemId, slotId)
    EquipItem(itemId, slotId)
end
