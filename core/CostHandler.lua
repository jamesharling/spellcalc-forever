---@class AddonEnv
local _addon = select(2, ...);

local stats = _addon.stats;
local _, class = UnitClass("player");
local AEF = _addon.CONST.ADDON_EFFECT_FLAGS;
local GetSpellInfo = _addon.api.GetSpellInfo;

local HEALING_TOUCH = GetSpellInfo(5186);
local HEALING_WAVE = GetSpellInfo(332);
local LESSER_HEALING_WAVE = GetSpellInfo(8004);
local FLAME_SHOCK = GetSpellInfo(8053);
local HOLY_SHOCK = GetSpellInfo(20473);
local MAUL = GetSpellInfo(6807);
local HEROIC_STRIKE = GetSpellInfo(284);

local SPELL_EFFECT_TYPES = _addon.CONST.SPELL_EFFECT_TYPES;
local AURA_TYPES = _addon.CONST.SPELL_AURA_TYPES;

local CostHandler = {};

--- A spell modifier of the spell. Modifiers on Judgement have the class mask of the Judgement spell, not of
--- the seal's judgement damage spell the addon calculates.
---@param statTable table<integer, UniformStat>
---@param spellId integer
---@return UniformStat|nil
local function SpellMod(statTable, spellId)
    local mod = statTable[spellId];
    if mod == nil and spellId == _addon.judgementSpell then
        mod = statTable[_addon.CONST.JUDGEMENT_ID];
    end
    return mod;
end

--- Whether the spell deals damage that can be a critical strike: direct damage, or periodic damage that a
--- modifier allows to crit.
---@param spellInfo SpellInfo
---@param spellId integer
---@return boolean
local function CanCritDamage(spellInfo, spellId)
    for _, effectData in pairs(spellInfo.effects) do
        if effectData.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_SCHOOL_DAMAGE
        or effectData.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_HEALTH_LEECH then
            return true;
        end
        if (effectData.auraType == AURA_TYPES.SPELL_AURA_PERIODIC_DAMAGE or effectData.auraType == AURA_TYPES.SPELL_AURA_PERIODIC_LEECH)
        and stats.spellModAllowDotCrit[spellId] and stats.spellModAllowDotCrit[spellId].val > 0 then
            return true;
        end
    end
    return false;
end

--- Set vars for mana cost.
---@param calcedSpell CalcedSpell
---@param spellInfo SpellInfo
---@param spellName string
---@param spellId integer
function CostHandler.Mana(calcedSpell, spellInfo, spellName, spellId)
    -- mp5 known from the addon's aura/item data versus mp5 seen in GetManaRegen (manaRegAura).
    -- A client whose GetManaRegen includes mp5 (TBC and later behaviour) already counts the
    -- addon's sources there, one that excludes it (Classic Era) reports ~0; taking the larger
    -- value avoids counting the same mp5 twice in either case.
    local mps = math.max(stats.mp5.val / 5, stats.manaRegAura);
    local effCastTime = calcedSpell.effCastTime;

    calcedSpell.effectiveCost = calcedSpell.baseCost - math.min(5, effCastTime) * (stats.manaRegCasting + mps);
    if effCastTime > 5 then
        local ofsrRegen;
        -- Can't leave FSR while channeling, no base regen even after 5s!
        if bit.band(calcedSpell.effects[1].effectFlags, AEF.CHANNEL) > 0 then
            ofsrRegen = stats.manaRegCasting + mps;
        else
            ofsrRegen = stats.manaRegBase + mps;
        end
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - (effCastTime - 5) * ofsrRegen;
    end

    local clearCastChance = SpellMod(stats.spellModClearCastChance, spellId);
    if clearCastChance and clearCastChance.val > 0 then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - calcedSpell.baseCost * (clearCastChance.val / 100);
        calcedSpell:AddToBuffList(clearCastChance.buffs);
    elseif stats.clearCastChanceDmg.val > 0 and bit.band(calcedSpell.effects[1].effectFlags, AEF.HEAL + AEF.ABSORB) == 0 then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - calcedSpell.baseCost * (stats.clearCastChanceDmg.val / 100);
        calcedSpell:AddToBuffList(stats.clearCastChanceDmg.buffs);
    elseif stats.clearCastChance.val > 0 then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - calcedSpell.baseCost * (stats.clearCastChance.val / 100);
        calcedSpell:AddToBuffList(stats.clearCastChance.buffs);
    end

    local manaRestore = SpellMod(stats.spellModManaRestore, spellId);
    if manaRestore and manaRestore.val > 0 then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - manaRestore.val;
        calcedSpell:AddToBuffList(manaRestore.buffs);
    end

    if stats.castManaRestoreAvg.val > 0 then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - stats.castManaRestoreAvg.val;
        calcedSpell:AddToBuffList(stats.castManaRestoreAvg.buffs);
    end

    local critManaRestore = SpellMod(stats.spellModCritManaRestore, spellId);
    if critManaRestore and critManaRestore.val > 0 then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - (calcedSpell.critChance / 100) * critManaRestore.val;
        calcedSpell:AddToBuffList(critManaRestore.buffs);
    end

    local baseCost = 0;

    if spellInfo.baseCost then
        baseCost = spellInfo.baseCost;
    elseif spellInfo.baseCostPct then
        baseCost = stats.baseMana * spellInfo.baseCostPct/100;
    end

    if stats.illumination.val > 0 then
        if (class == "PALADIN" and (bit.band(calcedSpell.effects[1].effectFlags, AEF.HEAL) > 0 or spellName == HOLY_SHOCK))
        or (class == "MAGE" and (spellInfo.school == _addon.CONST.SCHOOL.FIRE or spellInfo.school == _addon.CONST.SCHOOL.FROST) and CanCritDamage(spellInfo, spellId))
        or (class == "DRUID" and spellName == HEALING_TOUCH)
        or (class == "SHAMAN" and bit.band(calcedSpell.effects[1].effectFlags, AEF.HEAL) == 0 and (spellInfo.school == _addon.CONST.SCHOOL.NATURE or spellInfo.school == _addon.CONST.SCHOOL.FROST or spellName == FLAME_SHOCK)) then
            calcedSpell.effectiveCost = calcedSpell.effectiveCost - baseCost * (stats.illumination.val/100) * (calcedSpell.critChance/100);
            calcedSpell:AddToBuffList(stats.illumination.buffs);
        end
    end

    if stats.earthfuryReturn.val > 0 and (spellName == HEALING_WAVE or spellName == LESSER_HEALING_WAVE) then
        calcedSpell.effectiveCost = calcedSpell.effectiveCost - baseCost * 0.0875;
        calcedSpell:AddToBuffList(stats.earthfuryReturn.buffs);
    end

    -- Mana Shield adds its drain to this (core/effectHandlers.lua).
    calcedSpell.effectiveCostRaw = calcedSpell.effectiveCost;
    if calcedSpell.effectiveCost <= 0 then
        -- Regeneration and returns cover the whole cost.
        calcedSpell.effectiveCost = 0;
        calcedSpell.castingData.castsToOom = -1;
        calcedSpell.castingData.timeToOom = -1;
        return;
    end

    calcedSpell.castingData.castsToOom = _addon:GetEffectiveManaPool() / calcedSpell.effectiveCost;
    if SpellCalc_settings.useRealToOom then
        calcedSpell.castingData.castsToOom = math.floor(calcedSpell.castingData.castsToOom);
    end
    calcedSpell.castingData.timeToOom = calcedSpell.castingData.castsToOom * effCastTime;
end

--- Set vars for rage cost.
---@param calcedSpell CalcedSpell
---@param spellInfo SpellInfo
---@param spellName string
---@param spellId integer
function CostHandler.Rage(calcedSpell, spellInfo, spellName, spellId)
    if spellName == MAUL or spellName == HEROIC_STRIKE then
        -- Some rough rage gained on hit estimate?
        local critChance = calcedSpell.critChance / 100;
        local levelFactor; ---@type number
        local playerLevel = UnitLevel("player");

        if playerLevel < 71 then
            local lvl2 = playerLevel * playerLevel;
            levelFactor = 0.0091107836 * lvl2 + 3.225598133 * playerLevel + 4.2652911;
        else
            -- This is just a guess, better than nothing.
            levelFactor = 453.3 - 17.86 * (80 - playerLevel);
        end

        local weaponLow, weaponHigh = _addon.GetWeaponDamage("mainhand");
        local avgHitDmg = (weaponLow + weaponHigh) / 2
        avgHitDmg = avgHitDmg * stats.schoolModPctDamageMult[_addon.CONST.SCHOOL_MASK.PHYSICAL].currentMult;
        avgHitDmg = (1 + critChance) * avgHitDmg;

        local rangeGainedFromAA = (avgHitDmg / levelFactor) * 7.5;
        calcedSpell.effectiveCost = calcedSpell.baseCost + rangeGainedFromAA;
    end
end

_addon.CostHandler = CostHandler;
