---@class AddonEnv
local _addon = select(2, ...);

local ADDON_EFFECT_FLAGS = _addon.CONST.ADDON_EFFECT_FLAGS;
local GetSpellInfo = _addon.api.GetSpellInfo;
local IsSecret = _addon.api.IsSecret;
local SEAL_OF_RIGHTEOUSNESS = GetSpellInfo(20154);
local SEAL_OF_COMMAND = GetSpellInfo(20375);
local SEAL_OF_FURY = GetSpellInfo(1311649);
local PRAYER_OF_MENDING = GetSpellInfo(401859);

local ActionBarValues = {};
---@type table<integer, integer>
local spellsInBar = {};
---@type table<integer, boolean|nil>
local needsUpdate = {};
---@type table<integer, table<integer, boolean|nil>>
local slotMap = {};
local actionbarSupport = "STOCK";
--- Action slots: pages 1-10 (1-120: bars 1-5 and the main bar's stance pages), 11-12 (121-144),
--- 13-15 (145-180: bars 6-8).
local NUM_ACTION_SLOTS = 180;
---@type ActionButtonText
local buttonText;

_addon.ActionBarValues = ActionBarValues;

for i = 1, 216 do
    slotMap[i] = {
        [i] = true
    }
end

----------------------------------------------------------------
-- Value Handlers
----------------------------------------------------------------

--- Get value to show for a dummy effect
---@param calcedEffect CalcedEffect
---@param spellName string
local function GetDummyValue(calcedEffect, spellName)
    if spellName == SEAL_OF_RIGHTEOUSNESS or spellName == SEAL_OF_COMMAND or spellName == SEAL_OF_FURY then
        local k = "avg" -- SpellCalc_settings.abSealValue;
        if calcedEffect[k] then
            return calcedEffect[k];
        end
    elseif spellName == PRAYER_OF_MENDING then
        local k = SpellCalc_settings.abDirectValue;
        if calcedEffect[k] then
            return calcedEffect[k];
        end
    end

    return "DMY!";
end

--- Get value to show for a direct or duration effect.
---@param critChance number
---@param calcedSpell CalcedSpell
---@param valueKey string
local function GetBasicValue(calcedSpell, critChance, valueKey)
    local calcedEffect = calcedSpell.effects[1];
    assert(calcedEffect, "Spell has no effect attached?");

    if valueKey == "allTicks" then
        if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.DMG_SHIELD) > 0 then
            if calcedSpell.charges and calcedSpell.charges > 1 then
                return calcedEffect.avgCombined * calcedSpell.charges;
            end
            return calcedEffect.avgCombined;
        else
            local total = calcedEffect.avgCombined * (calcedEffect.ticks or 1);
            if calcedEffect.hitExtra then total = total + calcedEffect.hitExtra.avg end
            return total;
        end
    end

    if valueKey == "casts" then
        if calcedSpell.castingData.castsToOom <= -1 then
            return "∞";
        end
        return calcedSpell.castingData.castsToOom - 0.5;
    end

    if valueKey == "castsTime" then
        if calcedSpell.castingData.timeToOom <= -1 then
            return "∞";
        end
        return calcedSpell.castingData.timeToOom - 0.5;
    end

    -- Also for effects that can't crit (absorbs): their crit value is 0 whatever the crit chance.
    if valueKey == "avgCrit" and (critChance == 0 or not calcedEffect.avgCrit or calcedEffect.avgCrit == 0) then
        valueKey = "avg";
    end

    if calcedEffect[valueKey] then
        return calcedEffect[valueKey];
    end

    return "ERR!";
end

----------------------------------------------------------------
-- Slot Update
----------------------------------------------------------------

local UpdateLoop;

do
    local lastSyncState = 0;

    --- Checks if buttons need an update, updates one button per frame.
    UpdateLoop = function()
        if not SpellCalc_settings.abShow then
            return;
        end

        if lastSyncState < _addon:GetCurrentState() then
            for slot in pairs(spellsInBar) do
                needsUpdate[slot] = true;
            end
            lastSyncState = _addon:GetCurrentState();
        end

        for slot, _ in pairs(needsUpdate) do
            _addon.util.PrintDebug("Update button slot " .. slot);
            -- Done before calculating: should the calculation raise an error, the other buttons still update
            -- and the error isn't repeated every frame.
            needsUpdate[slot] = nil;
            local spellId = spellsInBar[slot];
            local calcedSpell = _addon:GetCalcedSpell(spellId);

            if calcedSpell ~= nil then
                local calcedEffect = calcedSpell.effects[1];
                assert(calcedEffect, "Spell has no effect attached?");

                if (bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.TRIGGERED_SPELL) > 0 and not calcedSpell.dualWield) then
                    calcedSpell = calcedEffect.spellData;
                    assert(calcedSpell and calcedSpell.effects[1] ~= nil, "Triggere effect is missing spell or effect data!");
                    ---@type CalcedEffect
                    calcedEffect = calcedSpell.effects[1];
                end

                local isHeal = false;
                if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.HEAL + ADDON_EFFECT_FLAGS.ABSORB) > 0
                or bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.TRIGGER_SPELL_AURA) > 0
                and bit.band(calcedEffect.spellData.effects[1].effectFlags, ADDON_EFFECT_FLAGS.HEAL + ADDON_EFFECT_FLAGS.ABSORB) > 0 then
                    isHeal = true;
                end
                local isMana = bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.MANA_RESTORE) > 0;
                local showValue;

                if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.DUMMY_AURA) > 0 then
                    local spellName = GetSpellInfo(spellId);
                    local directKey = SpellCalc_settings.abDirectValue;
                    if spellName == PRAYER_OF_MENDING and (directKey == "casts" or directKey == "castsTime") then
                        -- Casts and time to OOM come from the spell's casting data, not from the effect.
                        showValue = GetBasicValue(calcedSpell, calcedSpell.critChance, directKey);
                    else
                        showValue = GetDummyValue(calcedEffect, spellName);
                    end
                elseif calcedSpell.dualWield then
                    local key = SpellCalc_settings.abDirectValue;
                    if key == "avgCrit" then
                        showValue = calcedSpell.dualWield.avgCrit.mh + calcedSpell.dualWield.avgCrit.oh;
                    elseif key == "avgAfterMitigation" then
                        showValue = calcedSpell.dualWield.avgAfterMitigation;
                    else
                        showValue = calcedSpell.dualWield.avg.mh + calcedSpell.dualWield.avg.oh;
                    end
                elseif bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.DMG_SHIELD) > 0 then
                    showValue = GetBasicValue(calcedSpell, calcedSpell.critChance, SpellCalc_settings.abDmgShieldValue);
                elseif bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.DURATION) > 0 then
                    showValue = GetBasicValue(calcedSpell, calcedSpell.critChance, SpellCalc_settings.abDurationValue);
                elseif bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.MANA_RESTORE) > 0 then
                    showValue = GetBasicValue(calcedSpell, calcedSpell.critChance, SpellCalc_settings.abManaRestoreValue);
                else
                    showValue = GetBasicValue(calcedSpell, calcedSpell.critChance, SpellCalc_settings.abDirectValue);
                end

                if type(showValue) == "number" then
                    showValue = math.floor(showValue + 0.5);
                end

                buttonText.SetButtonText(slot, tostring(showValue), isHeal, isMana);
            else
                buttonText.SetButtonText(slot, "");
            end

            return;
        end
    end
end

--- Set spell ID for given action slot
---@param slot integer
---@param spellId integer|nil
local function SetSlotSpell(slot, spellId)
    if spellsInBar[slot] == spellId or not buttonText.HasButtonText(slot) then
        return;
    end

    if spellId == nil or (not _addon.CONST.JUDGEMENT_IDS[spellId] and not _addon:GetHandledSpellID(spellId)) then
        _addon.util.PrintDebug("Set slot " .. slot .. " nil because spell " .. tostring(spellId) .. " is nil or not handled");
        spellsInBar[slot] = nil;
        needsUpdate[slot] = nil;
        buttonText.SetButtonText(slot, "");
        return;
    end

    _addon.util.PrintDebug("Set slot " .. slot .. " to spell " .. spellId);

    spellsInBar[slot] = spellId;
    needsUpdate[slot] = true;
end

--- A slot was skipped because its action was secret: the slots are read again when the restrictions end.
local slotsStale = false;

--- Update action slot
---@param slot integer
local function SlotUpdate(slot)
    _addon.util.PrintDebug("Action slot update " .. slot);

    local aType, aId, aSubType = GetActionInfo(slot);
    -- Should the action come back secret (combat restrictions), keep what the slot shows until it can be read.
    if IsSecret(aType) or IsSecret(aId) or IsSecret(aSubType) then
        slotsStale = true;
        _addon.combat.MarkStale();
        return;
    end

    for mappedSlot, _ in pairs(slotMap[slot]) do
        _addon.util.PrintDebug("Slot is mapped to " .. mappedSlot);
        if aType == "spell" then
            SetSlotSpell(mappedSlot, aId);
        elseif aType == "item" then
            SetSlotSpell(mappedSlot, _addon:GetItemUseSpellID(aId));
        elseif aType == "macro" then
            -- Mainline reports a macro's current spell or item itself (subType "spell"/"item"), not the macro index.
            if aSubType == "spell" then
                SetSlotSpell(mappedSlot, aId);
            elseif aSubType == "item" then
                SetSlotSpell(mappedSlot, _addon:GetItemUseSpellID(aId));
            else
                SetSlotSpell(mappedSlot, nil);
            end
        else
            SetSlotSpell(mappedSlot, nil);
        end
    end
end

--- Update every action slot
local function FullSlotUpdate()
    for i = 1, NUM_ACTION_SLOTS do
        SlotUpdate(i);
    end
end

-- After combat (system/combat.lua): the slots changed while their actions were secret. Nothing to do before the
-- bars are set up.
_addon.combat.OnResync(function()
    if slotsStale and buttonText then
        slotsStale = false;
        FullSlotUpdate();
    end
end);

----------------------------------------------------------------
-- Actionbar Paging
----------------------------------------------------------------

local SetupPagingSupport;

do
    ---@type table<string, {origOffset:integer, updateOffset:integer}>
    local barPageData = {};
    ---@type string
    local pageAttribute;

    --- Remap action bar for paging.
    ---@param barData table
    ---@param updateOffset integer
    local function PageActionbar(barData, updateOffset)
        if barData.updateOffset == updateOffset then
            return;
        end

        -- Unmap the page shown so far, whichever it was (a druid goes from cat to bear form directly), then map
        -- the new one. Only this bar's own buttons: another bar's buttons keep showing their own slots.
        for i = 1, 12, 1 do
            slotMap[barData.updateOffset + i][barData.origOffset + i] = nil;
            slotMap[updateOffset + i][barData.origOffset + i] = true;
            SlotUpdate(updateOffset + i);
        end

        barData.updateOffset = updateOffset;
    end

    --- Add page data entry to enable paging support.
    ---@param barName string
    ---@param barNum integer
    local function AddPagingBar(barName, barNum)
        local defaultOffset = (barNum - 1) * 12;
        ---@type integer
        local currentPage = _G[barName]:GetAttribute(pageAttribute);

        _G[barName]:HookScript("OnAttributeChanged", function(self, attr, value)
            if attr == pageAttribute then
                local barData = barPageData[self:GetName()];
                local paged = (value and value ~= 0) and value or barNum;
                local pagedOffset = (paged - 1) * 12;
                PageActionbar(barData, pagedOffset);
            end
        end);

        barPageData[barName] = {
            origOffset = defaultOffset,
            updateOffset = defaultOffset
        }

        if currentPage and currentPage ~= barNum and currentPage ~= 0 then
            PageActionbar(barPageData[barName], (currentPage - 1) * 12);
        end
    end

    --- Setup paging support for all bars.
    SetupPagingSupport = function()
        if actionbarSupport == "STOCK" then
            pageAttribute = "actionpage";
            -- Mainline (Forever) names the main bar MainActionBar; classic clients used MainMenuBarArtFrame.
            local mainBar = (_G["MainActionBar"] and "MainActionBar") or (_G["MainMenuBarArtFrame"] and "MainMenuBarArtFrame");
            if not mainBar then
                return false;
            end
            AddPagingBar(mainBar, 1);
            return true;
        elseif actionbarSupport == "ELVUI" then
            pageAttribute = "state-page";
            for _, i in ipairs({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 13, 14, 15 }) do
                if _G["ElvUI_Bar" .. i] then
                    AddPagingBar("ElvUI_Bar" .. i, i);
                end
            end
            return true;
        elseif actionbarSupport == "DOMINOS" then
            pageAttribute = "state-page";
            for i = 1, 10 do
                AddPagingBar("DominosFrame" .. i, i);
            end
            return true;
        elseif actionbarSupport == "BT4" then
            pageAttribute = "state-page";
            -- BT4 creates bars on-demand only
            for i = 1, 15 do
                if _G["BT4Bar" .. i] then
                    AddPagingBar("BT4Bar" .. i, i);
                end
            end
            hooksecurefunc(Bartender4.Bar, "Create", function(_, id)
                local barNum = tonumber(id)--[[@as integer]];
                if barNum then
                    AddPagingBar(("BT4Bar%s"):format(id), barNum);
                end
            end);
            return true;
        end

        return false;
    end
end

----------------------------------------------------------------
-- Functions and Setup
----------------------------------------------------------------

--- Clear every shown action button value.
function ActionBarValues:Clear()
    if buttonText then
        buttonText.ClearAll();
    end
end

--- Update style and position with current settings.
function ActionBarValues:UpdateStyle()
    if buttonText then
        buttonText.UpdateStyle();
    end
end

--- Text shown on an action slot, for debugging and tests.
---@param slot integer
---@return string|nil
function ActionBarValues:GetSlotText(slot)
    local fs = buttonText and buttonText.GetFontString(slot);
    return fs and fs:GetText() or nil;
end

--- Setup action button values.
_addon.events.Register("PLAYER_LOGIN", function ()
    if buttonText then
        return;
    end

    buttonText = _addon:SetupActionButtonText();
    actionbarSupport = buttonText.detectedBars;

    if actionbarSupport == "NONE DETECTED" then
        _addon.util.PrintError("Actionbar addon is not supported!");
        return;
    end

    ActionBarValues:UpdateStyle();

    if not SetupPagingSupport() then
        _addon.util.PrintError("Paging support missing for used actionbar addon (" .. actionbarSupport .. ")!");
    end

    local delayedButtonUpdate = 3;
    local frame = CreateFrame("Frame", "SCABUpdateFrame");
    frame:SetScript("OnUpdate", function(self, diff)
        delayedButtonUpdate = delayedButtonUpdate - diff;
        if delayedButtonUpdate <= 0 then
            _addon.util.PrintDebug("Doing delayed full actionbar slot update")
            FullSlotUpdate();
            frame:SetScript("OnUpdate", UpdateLoop);
        end
    end);

    _addon.util.PrintDebug("Action bar setup complete");
end)

local function DelayedFullSlotUpdate()
    -- There's no slot update event and slots still have wrong value at this point.
    C_Timer.After(2, FullSlotUpdate);
end
_addon.events.Register("ACTIVE_TALENT_GROUP_CHANGED", DelayedFullSlotUpdate);
_addon.events.Register("TRAIT_CONFIG_UPDATED", DelayedFullSlotUpdate);

_addon.events.Register("PLAYER_ENTERING_WORLD", function (isLogin, isReload)
    if isLogin or isReload then
        -- Also fires when a macro's spell changes with its conditions; slot 0 means every slot.
        _addon.events.Register("ACTIONBAR_SLOT_CHANGED", function (slot)
            if slot == 0 then
                FullSlotUpdate();
            elseif slot >= 1 and slot <= NUM_ACTION_SLOTS then
                SlotUpdate(slot);
            end
        end);
        -- A macro was created, edited or deleted.
        _addon.events.Register("UPDATE_MACROS", FullSlotUpdate);
    end
end);