---@class AddonEnv
local _addon = select(2, ...);
local L = _addon:GetLocalization();
local GetSpellInfo = _addon.api.GetSpellInfo;

local TTC_LABEL = "|cFFAAAAFF";
local TTC_DEFAULT = "|cFFEEEEEE";

local ADDON_EFFECT_FLAGS = _addon.CONST.ADDON_EFFECT_FLAGS;

---What the tooltip calls the game state the addon could not read yet (combat.Unread).
local UNREAD_LABELS = {
    stats = L["spell power and crit"],
    talents = L["talents"],
    auras = L["buffs"],
};

---@class SCTooltip
local SCTooltip = {};
_addon.SCTooltip = SCTooltip;

local tt = GameTooltip;

---@alias TooltipHandlerFunction fun(calcedSpell:CalcedSpell, effectNum:integer, isHeal:boolean, spellId:integer):boolean
---@type TooltipHandlerFunction[]
local tooltipHandler = {};
---@alias TooltipDummyFunction fun(calcedSpell:CalcedSpell, effectNum:integer, spellId:integer):boolean
---@type table<string, TooltipDummyFunction>
local dummyHandler = {};

--- Add tooltip handler
---@param func function:boolean
function SCTooltip:AddHandler(func)
    table.insert(tooltipHandler, func);
end

--- Add tooltip handler for dummy spell
---@param spellName string
---@param func TooltipDummyFunction
function SCTooltip:AddDummyHandler(spellName, func)
    -- Spells that don't exist on this client resolve to nil; ignore those instead of erroring.
    if not spellName then return end
    dummyHandler[spellName] = func;
end

--- Round number to full.
---@param f number
function SCTooltip:Round(f)
    return math.floor(f + 0.5);
end

---Format string and remove trailing zeros.
---@param str string
---@return string
function SCTooltip:FormatNoTrailing0(str, ...)
    -- oh no
    local r = str:format(...):gsub("%.0+$", ""):gsub("(%.0*[1-9]+)0*$", "%1"):gsub("%.0+(%D)", "%1"):gsub("(%.0*[1-9]+)0*(%D)"
        , "%1%2");
    return r;
end

--- Add heading to tooltip
---@param text string @The heading text
function SCTooltip:HeaderLine(text)
    tt:AddLine(text, 0.5, 1, 0.5);
end

--- Add single line to tooltip
---@param label string|nil
---@param text string|integer
function SCTooltip:SingleLine(label, text)
    local t1 = text and TTC_DEFAULT .. text;
    if label then
        t1 = TTC_LABEL .. label .. ": " .. t1;
    end

    tt:AddLine(t1);
end

--- Add double line to tooltip
---@param label string|nil
---@param text string|integer|nil
---@param labelr string|nil
---@param textr string|integer|nil
function SCTooltip:DoubleLine(label, text, labelr, textr)
    local t1 = text and TTC_DEFAULT .. text or "";
    if label then
        t1 = TTC_LABEL .. label .. ": " .. t1;
    end
    if t1 == "" then
        t1 = "-";
    end

    local t2 = TTC_DEFAULT .. textr;
    if labelr then
        t2 = TTC_LABEL .. labelr .. ": " .. t2;
    end

    tt:AddDoubleLine(t1, t2);
end

--- Append "label: min[ - max [(avg)]] [lr: ][tr]",
---@param label string
---@param min number
---@param max number
---@param avg number
---@param prefix string|nil
---@param lr string|nil
---@param tr string|nil
---@param showMinDecimal boolean|nil Show decimal if only min value exist.
function SCTooltip:AppendMinMaxAvgLine(label, min, max, avg, prefix, lr, tr, showMinDecimal)
    local outstr;

    if max > min then
        if SpellCalc_settings.ttAverages then
            outstr = ("%.0f - %.0f (%.0f)"):format(min, max, avg);
        else
            outstr = ("%.0f - %.0f"):format(min, max);
        end
    else
        if showMinDecimal then
            outstr = ("%.1f"):format(min);
        else
            outstr = ("%.0f"):format(min);
        end
    end

    if prefix then
        outstr = prefix .. outstr;
    end

    if tr then
        self:DoubleLine(label, outstr, lr, tr);
    else
        self:SingleLine(label, outstr);
    end
end

--- Append SP/heal scaling data
---@param calcedSpell CalcedSpell
---@param calcedEffect CalcedEffect
---@param coefMult number|nil @Multiply coef and sp output with this number
---@param tickOverride number|nil @Use this amount of ticks, ignore default
---@param noCharge boolean|nil @Ignore charges and just output raw coef and used bonus
function SCTooltip:AppendCoefData(calcedSpell, calcedEffect, coefMult, tickOverride, noCharge)
    if not SpellCalc_settings.ttPower or (calcedEffect.effectiveSpCoef == 0 and calcedEffect.effectiveApCoef == 0) then
        return;
    end

    local completeBonus = calcedEffect.effectivePower;
    local coefPct = calcedEffect.effectiveSpCoef * 100;
    local coefAPPct = calcedEffect.effectiveApCoef * 100;
    local ticks = tickOverride or calcedEffect.ticks or (not noCharge and calcedSpell.charges);

    if coefMult then
        completeBonus = completeBonus * coefMult;
        coefPct = coefPct * coefMult;
        coefAPPct = coefAPPct * coefMult;
    end

    local tickPart = "";
    if ticks and ticks > 0 then
        -- completeBonus = completeBonus * ticks;
        tickPart = ticks .. "x ";
    end

    if completeBonus > 0 then
        if coefPct > 0 and coefAPPct > 0 then
            -- SP and AP
            self:SingleLine(L["Bonus"], self:FormatNoTrailing0("%s%.0f | %.1f%% * %d SP + %.1f%% * %d AP",
                tickPart,
                completeBonus,
                coefPct,
                calcedEffect.spellPower,
                coefAPPct,
                calcedEffect.attackPower));
        elseif coefPct > 0 then
            -- SP only
            self:SingleLine(L["Bonus"], self:FormatNoTrailing0("%s%.0f | %.1f%% * %d SP",
                tickPart,
                completeBonus,
                coefPct,
                calcedEffect.spellPower));
        else
            -- AP only
            self:SingleLine(L["Bonus"], self:FormatNoTrailing0("%s%.0f | %.1f%% * %d AP",
                tickPart,
                completeBonus,
                coefAPPct,
                calcedEffect.attackPower));
        end
    end

    -- An outleveled rank: the coefficient above is already cut to this share.
    local lowRankShare = calcedEffect.lowRankShare;
    if coefPct > 0 and lowRankShare and lowRankShare < 1 then
        self:SingleLine(L["Low rank"], L["%d%% of the spell power bonus"]:format(math.floor(lowRankShare * 100 + 0.5)));
    end
end

--- Append efficiency stuff
---@param calcedSpell CalcedSpell
---@param effectNum integer
---@param isHeal boolean|nil
---@param showToOomTime boolean|nil
---@param auraStack AuraStackData|nil
function SCTooltip:AppendEfficiency(calcedSpell, effectNum, isHeal, showToOomTime, auraStack)
    local calcedEffect = auraStack and auraStack or calcedSpell.effects[effectNum];

    if not auraStack and effectNum == 1 and SpellCalc_settings.ttEffCost and calcedSpell.baseCost ~= 0 and
        calcedSpell.effectiveCost ~= calcedSpell.baseCost then
        -- 0 when regeneration covers the cost (stored as -1, which keeps the per mana values from dividing by 0).
        self:SingleLine(L["Effective cost"], ("%.1f"):format(math.max(0, calcedSpell.effectiveCost)));
    end

    if SpellCalc_settings.ttPerMana and calcedEffect.perResource > 0 then
        -- No line for a cost there is no label for: health (Health Funnel), a heal for rage or energy.
        local str;
        if calcedSpell.costType == Enum.PowerType.Mana then
            str = isHeal and L["HPM"] or L["DPM"];
        elseif not isHeal and calcedSpell.costType == Enum.PowerType.Rage then
            str = L["DPR"];
        elseif not isHeal and calcedSpell.costType == Enum.PowerType.Energy then
            str = L["DPE"];
        end
        if str then
            self:SingleLine(str, ("%.2f"):format(calcedEffect.perResource));
        end
    end

    if SpellCalc_settings.ttToOom and calcedEffect.doneToOom > 0 then
        local outstr = tostring(self:Round(calcedEffect.doneToOom));
        if showToOomTime then
            outstr = outstr ..
                (" (%.1fs, %.1f casts)"):format(calcedSpell.castingData.timeToOom, calcedSpell.castingData.castsToOom)
        end
        self:SingleLine((isHeal and L["HOOM"] or L["DOOM"]), outstr);
    end
end

--- Return a title for effect flags
---@param flags integer
local function GetEffectTitle(flags)
    if bit.band(flags, ADDON_EFFECT_FLAGS.HEAL) > 0 then
        if bit.band(flags, ADDON_EFFECT_FLAGS.DURATION) > 0 then
            return L["HoT"];
        end

        return L["Heal"];
    end

    if bit.band(flags, ADDON_EFFECT_FLAGS.DURATION) > 0 then
        return L["DoT"];
    end

    if bit.band(flags, ADDON_EFFECT_FLAGS.ABSORB) > 0 then
        return L["Absorb"];
    end

    if bit.band(flags, ADDON_EFFECT_FLAGS.MANA_RESTORE) > 0 then
        return L["Restore"];
    end

    return L["Damage"];
end

---Try to show a tooltip for an effect.
---@param calcedSpell CalcedSpell
---@param effNum integer
---@param isHeal boolean
---@param spellID integer
---@return boolean @True if effect could be handled.
function SCTooltip:ShowEffectTooltip(calcedSpell, effNum, isHeal, spellID)
    for _, func in ipairs(tooltipHandler) do
        if func(calcedSpell, effNum, isHeal, spellID) then
            return true;
        end
    end
    return false;
end

---x.xx% chance
---@param critChance number
---@return string
function SCTooltip:CritStr(critChance)
    return self:FormatNoTrailing0("%.2f%% %s", critChance, L["chance"]);
end

--- Append data to tooltip if spell is known to the addon.
---@param toolTipFrame GameTooltip
---@param spellID integer
local function TooltipHandlerUnsafe(toolTipFrame, spellID)
    local calcedSpell = _addon:GetCalcedSpell(spellID);

    if calcedSpell == nil then return end

    tt = toolTipFrame;

    -- The UI was loaded where the game hides this (in combat, in some instances) and it could not be read
    -- since: the numbers below are calculated without it.
    local unread = _addon.combat.Unread();
    if unread then
        for k, what in ipairs(unread) do
            unread[k] = UNREAD_LABELS[what];
        end
        toolTipFrame:AddLine(L["Not counted, hidden by the game since the UI was loaded: %s"]:format(table.concat(unread, ", ")),
            1, 0.3, 0.3, true);
    end

    for i, calcedEffect in ipairs(calcedSpell.effects) do
        local isTriggerEffect = false;
        local effectFlags = calcedEffect.effectFlags;

        if bit.band(effectFlags, ADDON_EFFECT_FLAGS.TRIGGERED_SPELL) > 0 then
            isTriggerEffect = true;
            effectFlags = calcedEffect.spellData.effects[1].effectFlags;
        elseif bit.band(effectFlags, ADDON_EFFECT_FLAGS.TRIGGER_SPELL_AURA) > 0 then
            effectFlags = calcedEffect.spellData.effects[1].effectFlags;
        end

        local isHeal = bit.band(effectFlags, ADDON_EFFECT_FLAGS.HEAL) > 0;
        local isHandled = false;
        local sname = GetSpellInfo(spellID) or tostring(spellID);

        if not dummyHandler[sname] and #calcedSpell.effects > 1 and (i == 2 or calcedSpell.combined == nil) then
            SCTooltip:HeaderLine(GetEffectTitle(effectFlags) .. ":");
        end

        if isTriggerEffect then
            if calcedEffect.spellData.effects[2] ~= nil then
                _addon.util.PrintError("Triggered spell on " ..
                    sname .. " has 2 effects, this is not supported for tooltips! Please report.");
                return;
            end
            calcedEffect.spellData.effects[2] = calcedEffect.spellData.effects[1];
            for _, func in ipairs(tooltipHandler) do
                if func(calcedEffect.spellData, i, isHeal, spellID) then
                    isHandled = true;
                    break;
                end
            end
            calcedEffect.spellData.effects[2] = nil;
        elseif dummyHandler[sname] ~= nil then
            dummyHandler[sname](calcedSpell, i, spellID);
            isHandled = true;
        elseif bit.band(effectFlags, ADDON_EFFECT_FLAGS.DUMMY_AURA) > 0 then
            _addon.util.PrintError("No dummy tooltip handler for spell " ..
                sname .. "! Please report this to the addon author!");
        else
            isHandled = SCTooltip:ShowEffectTooltip(calcedSpell, i, isHeal, spellID);
        end

        if not isHandled then
            _addon.util.PrintError("No tooltip handler for spell " .. sname ..
                "! Please report this to the addon author!");
        end
    end

    if SpellCalc_settings.ttShowBuffs then
        -- The spell's buffs and those of the spells its effects trigger, each once; nothing when there are none.
        local buffs, listed = {}, {};
        local function AddBuffs(list)
            for _, buffName in ipairs(list) do
                if not listed[buffName] then
                    listed[buffName] = true;
                    buffs[#buffs + 1] = buffName;
                end
            end
        end
        AddBuffs(calcedSpell.buffs);
        for i = 1, 2 do
            local calcedEffect = calcedSpell.effects[i];
            if calcedEffect and calcedEffect.spellData then
                AddBuffs(calcedEffect.spellData.buffs);
            end
        end
        if #buffs > 0 then
            toolTipFrame:AddLine(L["Considered buffs:"], 0.5, 1, 0.5);
            toolTipFrame:AddLine(TTC_DEFAULT .. table.concat(buffs, ", "));
        end
    end
end

--- TooltipHandlerUnsafe, with errors reported instead of raised. The post call runs inside Blizzard's tooltip
--- processing; an error there leaves the tooltip half built or hidden, so report it (BugSack still shows it)
--- and let the tooltip finish without the addon's lines.
---@param toolTipFrame GameTooltip
---@param spellID integer
local function TooltipHandler(toolTipFrame, spellID)
    local ok, err = pcall(TooltipHandlerUnsafe, toolTipFrame, spellID);
    if not ok then
        geterrorhandler()(err);
    end
end

-- The Mainline client (and therefore Forever) has no OnTooltipSetSpell script: spell tooltips
-- arrive through the tooltip data system. The post call fires for every GameTooltip-derived
-- frame, which covers the default tooltip, chat links and ElvUI's spellbook tooltip.
---@param tooltip GameTooltip
---@param data table TooltipData
local function OnSpellTooltip(tooltip, data)
    if not tooltip or (tooltip.IsForbidden and tooltip:IsForbidden()) then return end
    if not tooltip.AddLine or not tooltip.AddDoubleLine then return end

    local spellID = data and data.id;
    if not spellID and TooltipUtil and TooltipUtil.GetDisplayedSpell then
        local _, id = TooltipUtil.GetDisplayedSpell(tooltip);
        spellID = id;
    end
    if type(spellID) ~= "number" or _addon.api.IsSecret(spellID) then return end

    TooltipHandler(tooltip, spellID);
end

--- Spell a macro tooltip shows. Macro buttons get Macro tooltips (data.id is the macro), not Spell ones.
---@param tooltip GameTooltip
---@param data table TooltipData
---@return integer|nil
local function MacroTooltipSpell(tooltip, data)
    local IsSecret = _addon.api.IsSecret;
    -- The action on the button the tooltip belongs to: a macro reports its current spell, same as the bar value.
    local owner = tooltip.GetOwner and tooltip:GetOwner();
    local slot = owner and (owner.action or owner._state_action);
    if type(slot) == "number" and not IsSecret(slot) then
        local actionType, id, subType = GetActionInfo(slot);
        -- A secret action can't be compared (combat restrictions): the macro's current spell below then.
        if not (IsSecret(actionType) or IsSecret(id) or IsSecret(subType)) then
            if actionType == "macro" and subType == "spell" and type(id) == "number" then
                return id;
            end
            if actionType == "macro" and subType == "item" then
                return _addon:GetItemUseSpellID(id);
            end
        end
    end
    -- Anywhere else (macro frame, action bar addons without an action field): the macro's current spell.
    local macroId = data and data.id;
    if macroId ~= nil and not IsSecret(macroId) then
        local spellID = GetMacroSpell(macroId);
        if type(spellID) == "number" and not IsSecret(spellID) then
            return spellID;
        end
    end
end

--- Item tooltips (bags, bars, vendors, links): the item's use effect, if it heals or deals damage.
---@param tooltip GameTooltip
---@param data table TooltipData
local function OnItemTooltip(tooltip, data)
    if not tooltip or (tooltip.IsForbidden and tooltip:IsForbidden()) then return end
    if not tooltip.AddLine or not tooltip.AddDoubleLine then return end

    local spellID = _addon:GetItemUseSpellID(data and data.id);
    if spellID then TooltipHandler(tooltip, spellID) end
end

---@param tooltip GameTooltip
---@param data table TooltipData
local function OnMacroTooltip(tooltip, data)
    if not tooltip or (tooltip.IsForbidden and tooltip:IsForbidden()) then return end
    if not tooltip.AddLine or not tooltip.AddDoubleLine then return end

    local spellID = MacroTooltipSpell(tooltip, data);
    if spellID then TooltipHandler(tooltip, spellID) end
end

if TooltipDataProcessor and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Spell, OnSpellTooltip);
    if Enum.TooltipDataType.Item then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, OnItemTooltip);
    end
    if Enum.TooltipDataType.Macro then
        TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Macro, OnMacroTooltip);
    end
else
    _addon.util.PrintError("TooltipDataProcessor is missing, spell tooltips can't be extended.");
end
