---@class AddonEnv
local _addon = select(2, ...);

local GetSpellInfo = _addon.api.GetSpellInfo;
local GetSpellPowerCost = _addon.api.GetSpellPowerCost;
local Unsecret = _addon.api.Unsecret;
local GetOverrideSpell = C_Spell and C_Spell.GetOverrideSpell or FindSpellOverrideByID;
local ADDON_EFFECT_FLAGS = _addon.CONST.ADDON_EFFECT_FLAGS;
local NewCalcedSpell = _addon.NewCalcedSpell;
local SCHOOL = _addon.CONST.SCHOOL;
local DEF_TYPE = _addon.CONST.DEF_TYPE;
local SPELL_EFFECT_TYPES = _addon.CONST.SPELL_EFFECT_TYPES;
local EFFECT_TYPE = _addon.CONST.EFFECT_TYPE;
local AURA_TYPES = _addon.CONST.SPELL_AURA_TYPES;
---@type table<integer, CalcedSpell>
local calcedSpells = {};
local currentState = 1;
local stats = _addon.stats;
local meleeCalc = _addon.MeleeCalc:New();
local magicCalc = _addon.MagicCalc:New();
local costHandler = _addon.CostHandler;
local scripting = _addon.scripting;

-- If a seal is currently active this will be the spell that should be used for Judgement.
---@type integer|nil
_addon.judgementSpell = nil;

-- Not to self: This annotation doesn't really work for this purpose anyways, see function call for parameters...
---@type table<number, EffectHandler>
local effectHandler = {};
_addon.effectHandler = effectHandler;

--- Is effect type a heal effect
---@param effectType SpellEffectType
---@param auraType SpellAuraType|nil
local function IsHealEffect(effectType, auraType)
    if (effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AURA and auraType == AURA_TYPES.SPELL_AURA_PERIODIC_HEAL)
    or (effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AREA_AURA_PARTY and auraType == AURA_TYPES.SPELL_AURA_PERIODIC_HEAL)
    or effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_HEAL then
        return true;
    end
    return false;
end

--- Is effect type an absorb effect
---@param effectType SpellEffectType
---@param auraType SpellAuraType|nil
local function IsAbsorbEffect(effectType, auraType)
    if effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AURA then
        if auraType == AURA_TYPES.SPELL_AURA_MANA_SHIELD
        or auraType == AURA_TYPES.SPELL_AURA_SCHOOL_ABSORB then
            return true;
        end
    end
    return false;
end

--- Is effect type a duration effect
---@param effectType SpellEffectType
---@param auraType SpellAuraType|nil
local function IsDurationEffect(effectType, auraType)
    if effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AURA
    or effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AREA_AURA_PARTY
    or effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_PERSISTENT_AREA_AURA then
        if auraType == AURA_TYPES.SPELL_AURA_PERIODIC_DAMAGE 
        or auraType == AURA_TYPES.SPELL_AURA_PERIODIC_HEAL 
        or auraType == AURA_TYPES.SPELL_AURA_PERIODIC_LEECH 
        or auraType == AURA_TYPES.SPELL_AURA_PERIODIC_TRIGGER_SPELL
        or auraType == AURA_TYPES.SPELL_AURA_PERIODIC_TRIGGER_SPELL_WITH_VALUE then
            return true;
        end
    end
    return false;
end

--- Is effect type a damage shield effect (actual dmg shields and stuff like shadowguard)
---@param effectType SpellEffectType
---@param auraType SpellAuraType|nil
local function IsDmgShieldEffect(effectType, auraType)
    if effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AURA
    or effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AREA_AURA_PARTY then
        if auraType == AURA_TYPES.SPELL_AURA_DAMAGE_SHIELD
        or auraType == AURA_TYPES.SPELL_AURA_PROC_TRIGGER_DAMAGE then
            return true;
        end
    end
    return false;
end

--- Generate effect modifiers (baseMod, bonusMod)
---@param isDmg boolean
---@param isHeal boolean
---@param spellId integer
---@param calcedSpell CalcedSpell
---@param isDuration boolean
---@param si SpellInfo
---@param calcedEffect CalcedEffect
---@param effectData SpellEffectData
---@param spellName string
---Multiplier for an additive percentage modifier (-30 => 0.7). Floored at 0: modifiers that sum below
----100% mean nothing is done, not negative damage or healing.
---@param pct number
---@return number
local function PctMult(pct)
    return math.max(0, (100 + pct) / 100);
end

-- A rank the player has outleveled gets less from spell power. Forever's spell data carries the full
-- coefficient on every rank (Classic's cut for spells learned below level 20 is gone) and the client applies
-- Wrath's rule with ten more levels of grace and a floor: (32 + the rank's max level - player level) / 20,
-- never less than 10%. The beta's tooltip measurements (levels 18 to 30) fit it to the point, including the
-- ranks whose max level is 4 instead of 5 above the level they are learned at; see the README.
local LOW_RANK_GRACE = 32;
local LOW_RANK_LEVELS = 20;
local LOW_RANK_FLOOR = 0.1;

---The share of its spell power bonus a rank keeps at the player's level.
---@param spellInfo SpellInfo
---@return number share 0.1 to 1
local function LowRankShare(spellInfo)
    local maxLevel = spellInfo.maxLevel;
    if not maxLevel or maxLevel <= 0 then
        return 1;
    end
    local share = (LOW_RANK_GRACE + maxLevel - UnitLevel("player")) / LOW_RANK_LEVELS;
    return math.max(LOW_RANK_FLOOR, math.min(1, share));
end
_addon.LowRankShare = LowRankShare;

---@type table<integer, SpellSchool[]>
local schoolsByMask = {};

---The schools of a spell's school mask. Frostfire Bolt counts as Fire and Frost: it gets the larger spell power,
---damage bonus and damage taken of the two, and the lower resistance (MagicCalc).
---@param spellInfo SpellInfo
---@return SpellSchool[]
local function SpellSchools(spellInfo)
    local mask = spellInfo.schoolMask or 0;
    local schools = schoolsByMask[mask];
    if not schools then
        schools = {};
        local maskBit = 1;
        for school = SCHOOL.PHYSICAL, SCHOOL.ARCANE do
            if bit.band(mask, maskBit) > 0 then
                table.insert(schools, school);
            end
            maskBit = maskBit * 2;
        end
        schoolsByMask[mask] = schools;
    end
    return schools;
end
_addon.SpellSchools = SpellSchools;

local function SetBaseModifiers(isDmg, isHeal, spellId, calcedSpell, isDuration, si, calcedEffect, effectData, spellName)
    local bonusMod = 1;
    local baseMod = 1;

    if isDmg then
        if stats.spellModPctEffect[spellId] ~= nil then
            baseMod = baseMod * PctMult(stats.spellModPctEffect[spellId].val);
            calcedSpell:AddToBuffList(stats.spellModPctEffect[spellId].buffs);
        end

        if not isDuration then
            if stats.spellModPctDamageHealing[spellId] ~= nil then
                bonusMod = bonusMod * PctMult(stats.spellModPctDamageHealing[spellId].val);
                calcedSpell:AddToBuffList(stats.spellModPctDamageHealing[spellId].buffs);
            end
        else
            if stats.spellModPctDoTHoT[spellId] ~= nil then
                bonusMod = bonusMod * PctMult(stats.spellModPctDoTHoT[spellId].val);
                calcedSpell:AddToBuffList(stats.spellModPctDoTHoT[spellId].buffs);
            end
        end

        -- The larger of each school's for a spell of two (Frostfire Bolt)
        local damageDone, damageTaken = stats.schoolModPctDamageMult[si.school], stats.targetSchoolModDamageTaken[si.school];
        for _, school in ipairs(SpellSchools(si)) do
            if stats.schoolModPctDamageMult[school].currentMult > damageDone.currentMult then
                damageDone = stats.schoolModPctDamageMult[school];
            end
            if stats.targetSchoolModDamageTaken[school].val > damageTaken.val then
                damageTaken = stats.targetSchoolModDamageTaken[school];
            end
        end

        --bonusMod = bonusMod * PctMult(stats.schoolModPctDamage[school].val);
        --calcedSpell:AddToBuffList(stats.schoolModPctDamage[school].buffs);
        bonusMod = bonusMod * damageDone.currentMult;
        calcedSpell:AddToBuffList(damageDone.buffs);

        if stats.versusModPctDamage[_addon.Target.creatureType] then
            bonusMod = bonusMod * PctMult(stats.versusModPctDamage[_addon.Target.creatureType].val);
            calcedSpell:AddToBuffList(stats.versusModPctDamage[_addon.Target.creatureType].buffs);
        end

        if damageTaken.val ~= 0 then
            bonusMod = bonusMod * PctMult(damageTaken.val);
            calcedSpell:AddToBuffList(damageTaken.buffs);
        end

        if stats.targetSpellModDmgTakenPersonal[spellId] ~= nil then
            bonusMod = bonusMod * stats.targetSpellModDmgTakenPersonal[spellId].currentMult;
            calcedSpell:AddToBuffList(stats.targetSpellModDmgTakenPersonal[spellId].buffs);
        end

        local mechanic = effectData.mechanic;
        if mechanic and stats.targetMechanicModDmgTakenPct[mechanic].val ~= 0 then
            local t = stats.targetMechanicModDmgTakenPct[mechanic];
            bonusMod = bonusMod * PctMult(t.val);
            calcedSpell:AddToBuffList(t.buffs);
        end
    else
        if stats.spellModPctEffect[spellId] ~= nil then
            baseMod = baseMod * PctMult(stats.spellModPctEffect[spellId].val);
            calcedSpell:AddToBuffList(stats.spellModPctEffect[spellId].buffs);
        end

        bonusMod = bonusMod * PctMult(stats.modhealingDone.val);
        calcedSpell:AddToBuffList(stats.modhealingDone.buffs);

        if isHeal then
            if not isDuration then
                if stats.spellModPctDamageHealing[spellId] ~= nil then
                    bonusMod = bonusMod * PctMult(stats.spellModPctDamageHealing[spellId].val);
                    calcedSpell:AddToBuffList(stats.spellModPctDamageHealing[spellId].buffs);
                end
            else
                if stats.spellModPctDoTHoT[spellId] ~= nil then
                    bonusMod = bonusMod * PctMult(stats.spellModPctDoTHoT[spellId].val);
                    calcedSpell:AddToBuffList(stats.spellModPctDoTHoT[spellId].buffs);
                end
            end

            if stats.targetHealingRecieved.val ~= 0 then
                bonusMod = bonusMod * PctMult(stats.targetHealingRecieved.val);
                calcedSpell:AddToBuffList(stats.targetHealingRecieved.buffs);
            end
        end
    end

    calcedEffect.modBase = baseMod;
    calcedEffect.modBonus = bonusMod;
    scripting.DoSpell(EFFECT_TYPE.SCRIPT_SPELLMOD_DONE_PCT, calcedSpell, calcedEffect, spellId, si, spellName);
    calcedEffect.modBase = calcedEffect.modBase * calcedEffect.modBonus;

    _addon.util.PrintDebug("Basemod: "..calcedEffect.modBase..", Bonusmod: "..calcedEffect.modBonus);
end

--- Regeneration while casting per second without the share the given buffs add while they are up. Innervate and
--- Evocation let the regeneration continue while casting (their buffs in auras.lua); what they give is counted
--- against the regeneration the player has without them.
---@param ... integer Spell IDs of the buffs
---@return number
function _addon:GetCastingRegenWithout(...)
    local pct = stats.fsrRegenMult.val;
    for i = 1, select("#", ...) do
        local auraId = select(i, ...);
        -- The name an applied buff effect is listed under ends with its spell ID (system/unitAuras.lua).
        local suffix = "-" .. auraId;
        for _, effect in ipairs(self.aurasPlayer[auraId] or {}) do
            if effect.type == EFFECT_TYPE.FSR_SPIRIT_REGEN and effect.value then
                for _, buffName in ipairs(stats.fsrRegenMult.buffs) do
                    if buffName:sub(-#suffix) == suffix then
                        pct = pct - effect.value;
                        break;
                    end
                end
            end
        end
    end
    -- The buffs' share is taken off before the 100% the regeneration while casting stops at (system/stats.lua):
    -- with Innervate up, a talent that keeps 15% of it still counts as the 15% the player has without Innervate.
    return stats.manaRegBase * math.max(0, math.min(100, pct)) / 100;
end

--- Get effective mana pool
-- Always starts from maximum mana: current mana is a secret value in combat on Forever, and out of
-- combat it is usually full, so a "current mana" option would almost never change anything.
function _addon:GetEffectiveManaPool()
    local mana = stats.manaMax;

    if SpellCalc_settings.calcEffManaRune then
        mana = mana + 1200;
    end

    if SpellCalc_settings.calcEffManaPotionTypeNew ~= "NONE" then
        local potVal = 0;
        if SpellCalc_settings.calcEffManaPotionTypeNew == "MAJOR" then
            potVal = 1800;
        elseif SpellCalc_settings.calcEffManaPotionTypeNew == "GREATER" then
            potVal = 800;
        elseif SpellCalc_settings.calcEffManaPotionTypeNew == "SUPERIOR" then
            potVal = 1200;
        elseif SpellCalc_settings.calcEffManaPotionTypeNew == "SUPER" then
            potVal = 2400;
        elseif SpellCalc_settings.calcEffManaPotionTypeNew == "RUNIC" then
            potVal = 4300;
        elseif SpellCalc_settings.calcEffManaPotionTypeNew == "RUNIC_ENGI" then
            potVal = 5375;
        end
        mana = mana + potVal;
    end

    if SpellCalc_settings.calcEffManaInnervate then
        -- Regen in 5sec rule is already accounted for in effective mana cost, we can't add it again here!
        -- Not counted against it: what Innervate's own buff adds to it while it is up.
        mana = mana + stats.manaRegBase * 100 - self:GetCastingRegenWithout(29166, 456195) * 20;
    end

    return mana;
end

--- Calculate spell values with current stats
---@param spellId integer
---@param calcedSpell CalcedSpell|nil
---@param parentSpellData CalcedSpell|nil
---@param parentValue number|nil
---@return CalcedSpell
local function CalcSpell(spellId, calcedSpell, parentSpellData, parentValue)
    local spellName, _, _, castTime = GetSpellInfo(spellId);
    spellName = Unsecret(spellName, "spell " .. spellId);
    castTime = Unsecret(castTime, 0);
    _addon.util.PrintDebug("Calculating spell " .. spellId .. " " .. spellName);
    local spellInfo = _addon.spellInfo[spellId];

    --------------------------
    -- Calculation objects

    if calcedSpell == nil then
        ---@type integer[]
        local effectFlags = {};

        for i = 1, 2, 1 do
            if spellInfo.effects[i] == nil then
                effectFlags[i] = nil;
            else
                local red = spellInfo.effects[i];
                effectFlags[i] = 0;

                if IsHealEffect(red.effectType, red.auraType) or spellInfo.forceHeal then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.HEAL;
                end

                if IsDmgShieldEffect(red.effectType, red.auraType) then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.DMG_SHIELD;
                end

                if IsDurationEffect(red.effectType, red.auraType) then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.DURATION;
                end

                if IsAbsorbEffect(red.effectType, red.auraType) then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.ABSORB;
                end

                if spellInfo.isChannel then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.CHANNEL;
                end

                if red.auraType and (red.auraType == AURA_TYPES.SPELL_AURA_PERIODIC_TRIGGER_SPELL
                or red.auraType == AURA_TYPES.SPELL_AURA_PERIODIC_TRIGGER_SPELL_WITH_VALUE) then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.TRIGGER_SPELL_AURA;
                end

                if red.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_ATTACK then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.AUTO_ATTACK;
                end

                if red.auraType and red.auraType == AURA_TYPES.SPELL_AURA_DUMMY then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.DUMMY_AURA;
                end

                if red.auraStacks and red.auraStacks > 1 then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.STACKABLE_AURA;
                end

                if red.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_ENERGIZE_PCT
                or red.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_ENERGIZE
                or red.auraType and (
                    red.auraType == AURA_TYPES.SPELL_AURA_OBS_MOD_MANA
                    or red.auraType == AURA_TYPES.SPELL_AURA_PERIODIC_ENERGIZE
                    or red.auraType == AURA_TYPES.SPELL_AURA_MOD_POWER_REGEN
                    or red.auraType == AURA_TYPES.SPELL_AURA_MOD_POWER_REGEN_PERCENT
                ) then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.MANA_RESTORE;
                end

                if red.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_TRIGGER_SPELL
                or (red.effectType == SPELL_EFFECT_TYPES.SPELL_EFFECT_APPLY_AURA and red.auraType == AURA_TYPES.SPELL_AURA_PROC_TRIGGER_SPELL) then
                    effectFlags[i] = effectFlags[i] + ADDON_EFFECT_FLAGS.TRIGGERED_SPELL;
                end
            end
        end

        _addon.util.PrintDebug("Has " .. #spellInfo.effects .. " effects with flags (" .. effectFlags[1] .. ", " .. tostring(effectFlags[2]) .. ")");
        calcedSpell = NewCalcedSpell(effectFlags, spellInfo.effects);
        calcedSpell.school = spellInfo.school;
    end

    calcedSpell:ResetBuffList();

    if spellInfo.school == SCHOOL.PHYSICAL or spellInfo.defType ~= DEF_TYPE.MAGIC then
        meleeCalc:Init(
            calcedSpell,
            false,
            bit.band(calcedSpell.effects[1].effectFlags, ADDON_EFFECT_FLAGS.AUTO_ATTACK) > 0,
            spellInfo.defType == DEF_TYPE.RANGED,
            spellInfo.cantDogeParryBlock
        );
    end

    if spellInfo.school ~= SCHOOL.PHYSICAL or spellInfo.defType == DEF_TYPE.MAGIC then
        magicCalc:Init(calcedSpell, spellInfo, spellId);
    end

    ---@type number
    local hasteMult;
    do
        local _, _, _, cast2000msBase = GetSpellInfo(31);
        cast2000msBase = Unsecret(cast2000msBase);
        hasteMult = cast2000msBase and cast2000msBase / 2000 or 1;
    end

    ----------------------------------------------------------------------------------------------------------------------
    -- Duration

    if spellInfo.duration then
        ---@type number
        local baseDuration = spellInfo.duration;
        calcedSpell.durationNoHaste = spellInfo.duration * 1000;

        if stats.spellModFlatDuration[spellId] ~= nil then
            baseDuration = baseDuration + stats.spellModFlatDuration[spellId].val / 1000;
            calcedSpell.durationNoHaste = calcedSpell.durationNoHaste + stats.spellModFlatDuration[spellId].val;
            calcedSpell:AddToBuffList(stats.spellModFlatDuration[spellId].buffs);
        end

        calcedSpell.duration = baseDuration;

        if spellInfo.usePeriodicHaste
        or stats.spellModAllowDotHaste[spellId] and stats.spellModAllowDotHaste[spellId].val > 0 then
            calcedSpell.duration = calcedSpell.duration * hasteMult;
        end
    end

    ----------------------------------------------------------------------------------------------------------------------
    -- Cast time and GCD

    if not parentSpellData then
        local GCD = spellInfo.GCD or 1.5;
        local effCastTime = 0;

        if stats.spellModGCDms[spellId] ~= nil then
            GCD = GCD + stats.spellModGCDms[spellId].val / 1000;
            calcedSpell:AddToBuffList(stats.spellModGCDms[spellId].buffs);
        end

        if spellInfo.onNextSwing then
            castTime = stats.attackSpeed.mainhand;
            effCastTime = castTime;
        else
            if spellInfo.isChannel then
                castTime = calcedSpell.duration;
            else
                castTime = castTime / 1000;
            end
            effCastTime = math.max(GCD, castTime);
            -- Instant off-GCD casts (item uses): per-second values are per standard GCD, not per 0 seconds.
            if effCastTime <= 0 then
                effCastTime = 1.5;
            end
        end

        calcedSpell.gcd = GCD;
        calcedSpell.effCastTime = effCastTime;
        calcedSpell.castTime = castTime;
    else
        -- A triggered spell is cast with its parent: the parent's cast time, in seconds.
        castTime = parentSpellData.castTime;
        calcedSpell.gcd = parentSpellData.gcd;
        calcedSpell.effCastTime = parentSpellData.effCastTime;
        calcedSpell.castTime = castTime;
    end

    ----------------------------------------------------------------------------------------------------------------------
    -- Crit

    if spellInfo.defType ~= DEF_TYPE.MAGIC then
        calcedSpell.critMult = 2;
        calcedSpell.critChance = meleeCalc:GetCrit();
    else
        calcedSpell.critMult = 1.5;
        calcedSpell.critChance = magicCalc:GetSchoolCritChance();
    end

    if calcedSpell.critChance > 0 and stats.spellModFlatCritChance[spellId] ~= nil then
        calcedSpell.critChance = calcedSpell.critChance + stats.spellModFlatCritChance[spellId].val;
        calcedSpell:AddToBuffList(stats.spellModFlatCritChance[spellId].buffs);
    end

    -- "has $s2% chance to crit against Demons and Undead" (Exorcism with the Exorcist passive). The creature
    -- type is only known while the target can be read.
    local versusCrit = spellInfo.versusCritChance and spellInfo.versusCritChance[_addon.Target.creatureType];
    if versusCrit and calcedSpell.critChance > 0 then
        calcedSpell.critChance = calcedSpell.critChance + versusCrit;
    end

    scripting.DoSpell(EFFECT_TYPE.SCRIPT_SPELLMOD_CRIT_CHANCE, calcedSpell, nil, spellId, spellInfo, spellName);

    if calcedSpell.critChance > 100 then
        calcedSpell.critChance = 100;
    end

    if stats.schoolCritBaseMult[spellInfo.school].val > 0 and bit.band(calcedSpell.effects[1].effectFlags, ADDON_EFFECT_FLAGS.HEAL + ADDON_EFFECT_FLAGS.ABSORB) == 0 then
        calcedSpell.critMult = calcedSpell.critMult * (1 + stats.schoolCritBaseMult[spellInfo.school].val/100);
        calcedSpell:AddToBuffList(stats.schoolCritBaseMult[spellInfo.school].buffs);
    end

    local cmbonus = calcedSpell.critMult - 1;

    if stats.schoolModPctCritMult[spellInfo.school].val > 0 then
        calcedSpell.critMult = calcedSpell.critMult + cmbonus * stats.schoolModPctCritMult[spellInfo.school].val/100;
        calcedSpell:AddToBuffList(stats.schoolModPctCritMult[spellInfo.school].buffs);
    end

    if stats.spellModPctCritMult[spellId] ~= nil then
        calcedSpell.critMult = calcedSpell.critMult + cmbonus * stats.spellModPctCritMult[spellId].val/100;
        calcedSpell:AddToBuffList(stats.spellModPctCritMult[spellId].buffs);
    end

    if stats.versusModPctCritDamage[_addon.Target.creatureType] then
        calcedSpell.critMult = calcedSpell.critMult + stats.versusModPctCritDamage[_addon.Target.creatureType].val / 100;
        calcedSpell:AddToBuffList(stats.versusModPctCritDamage[_addon.Target.creatureType].buffs);
    end

    if bit.band(calcedSpell.effects[1].effectFlags, ADDON_EFFECT_FLAGS.HEAL) > 0 and stats.modCriticalHealing.val ~= 0 then
        calcedSpell.critMult = calcedSpell.critMult + stats.modCriticalHealing.val / 100;
        calcedSpell:AddToBuffList(stats.modCriticalHealing.buffs);
    end

    if spellInfo.noCrit then
        calcedSpell.critChance = 0;
    end

    ----------------------------------------------------------------------------------------------------------------------
    -- Mitigation

    if spellInfo.school == SCHOOL.PHYSICAL then
        local mitigtation, armor = meleeCalc:GetArmorDR();
        calcedSpell.avgResist = mitigtation;
        calcedSpell.resistance = armor;
    else
        local avgResist, baseRes, pen, levelRes = magicCalc:GetAvgResist();
        calcedSpell.avgResist = avgResist;
        calcedSpell.resistance = baseRes;
        calcedSpell.resistancePen = pen;
        calcedSpell.resistanceFromLevel = levelRes;
    end

    if bit.band(calcedSpell.effects[1].effectFlags, ADDON_EFFECT_FLAGS.HEAL) == 0 then
        if spellInfo.defType == DEF_TYPE.MAGIC then
            local full, base, bonus, binaryLoss = magicCalc:GetHitChances(calcedSpell.avgResist);
            calcedSpell.hitChance = full;
            calcedSpell.hitChanceBase = base;
            calcedSpell.hitChanceBonus = bonus;
            if binaryLoss then
                calcedSpell.hitChanceBinaryLoss = binaryLoss;
            end
        elseif spellInfo.defType == DEF_TYPE.MELEE then
            local hit, dodge, parry, glancing, block, hitBonus, glancingDmg = meleeCalc:GetMDPGB(spellId);
            calcedSpell.hitChance = math.min(100, hit + hitBonus);
            calcedSpell.hitChanceBase = hit;
            calcedSpell.hitChanceBonus = hitBonus;

            calcedSpell.meleeMitigation = {
                dodge = dodge,
                parry = parry,
                block = block,
                glancing = 0,
                glancingDmg = 0,
            };

            if glancing and glancing > 0 then
                calcedSpell.meleeMitigation.glancing = glancing;
                calcedSpell.meleeMitigation.glancingDmg = glancingDmg;
            end
        elseif spellInfo.defType == DEF_TYPE.RANGED then
            local hit, _, _, _, block, hitBonus = meleeCalc:GetMDPGB(spellId);
            calcedSpell.hitChance = math.min(100, hit + hitBonus);
            calcedSpell.hitChanceBase = hit;
            calcedSpell.hitChanceBonus = hitBonus;

            calcedSpell.meleeMitigation = {
                dodge = 0,
                parry = 0,
                block = block,
                glancing = 0,
                glancingDmg = 0,
            };
        else
            calcedSpell.hitChance = 100;
            calcedSpell.hitChanceBase = 100;
        end
    end

    ----------------------------------------------------------------------------------------------------------------------
    -- Offhand part, just hacky auto attack for now

    if bit.band(calcedSpell.effects[1].effectFlags, ADDON_EFFECT_FLAGS.AUTO_ATTACK) > 0
    and _addon:IsDualWieldEquipped() then

        if calcedSpell.effects[1].offhandAttack == nil then
            calcedSpell.effects[1].offhandAttack = {
                critChance = 0,
                hitChance = -1,
                hitChanceBase = -1,
                hitChanceBonus = 0,
                meleeMitigation = {
                    dodge = 0,
                    parry = 0,
                    block = 0,
                    glancing = 0,
                    glancingDmg = 0,
                },
                min = 0,
                max = 0,
                avg = 0,
                minCrit = 0,
                maxCrit = 0,
                avgCrit = 0,
                avgCombined = 0,
                avgAfterMitigation = 0,
                perSec = 0,
                timeToOom = 0
            };
        end

        ---@type EffectOffhandData
        local ohd = calcedSpell.effects[1].offhandAttack;

        meleeCalc:Init(calcedSpell, true, bit.band(calcedSpell.effects[1].effectFlags, ADDON_EFFECT_FLAGS.AUTO_ATTACK) > 0, false, false);
        local hit, dodge, parry, glancing, block, hitBonus, glancingDmg = meleeCalc:GetMDPGB();

        ohd.hitChance = math.min(100, hit + hitBonus);
        ohd.hitChanceBase = hit;
        ohd.hitChanceBonus = hitBonus;
        ohd.meleeMitigation.dodge = dodge;
        ohd.meleeMitigation.parry = parry;
        ohd.meleeMitigation.block = block;
        ohd.meleeMitigation.glancing = 0;
        ohd.meleeMitigation.glancingDmg = 0;

        if glancing and glancing > 0 then
            ohd.meleeMitigation.glancing = glancing;
            ohd.meleeMitigation.glancingDmg = glancingDmg;
        end

        ohd.critChance = meleeCalc:GetCrit();
    end

    --------------------------
    -- Cast time mods

    if not parentSpellData then
        if stats.spellModMageNWR[spellId] ~= nil and stats.spellModMageNWR[spellId].val ~= 0 and castTime > 0 then
            -- E.g. with a 10% chance every 10th cast will proc, causing the next to be 1.5s (GCD).
            -- NWR has a 10sec ICD, therefore 1 instant + floor(8.5/castTime) casts can't proc it after a proc.
            -- So in reality you have 10 normal casts, 1 GCD and floor(8.5/castTime) additional normal casts.
            -- The effective cast time is then (10*castTime + 1.5 + floor(8.5/castTime)*castTime)/(10 + floor(8.5/castTime) + 1)
            local castsInICD = math.floor(8.5/calcedSpell.effCastTime);
            calcedSpell.effCastTime = (calcedSpell.gcd + (10 + castsInICD) * calcedSpell.effCastTime) / (11 + castsInICD);
            calcedSpell.effCastTime = math.max(calcedSpell.effCastTime, calcedSpell.gcd);
            calcedSpell:AddToBuffList(stats.spellModMageNWR[spellId].buffs);
        end
    end

    ----------------------------------------------------------------------------------------------------------------------
    -- Cost

    if parentSpellData == nil then
        ---@type table<number, SpellPowerEntry>
        local costs;
        local spellCost = 0;

        if spellId == _addon.judgementSpell then
            costs = GetSpellPowerCost(_addon.CONST.JUDGEMENT_ID);
        else
            costs = GetSpellPowerCost(spellId);
        end

        if costs and #costs > 0 then
            ---@type SpellPowerEntry
            local entry = costs[1];
            -- Resource values can be secret in combat on Forever; a secret cost would break the arithmetic below.
            -- The spell keeps the cost last read then, or the first time gets its rank's mana cost from the data
            -- (not a feral ability's: the data doesn't tell energy from rage).
            local cost, costType = Unsecret(entry.cost), Unsecret(entry.type);
            if cost == nil or costType == nil then
                if calcedSpell.updated > 0 then
                    cost, costType = calcedSpell.baseCost, calcedSpell.costType;
                elseif spellInfo.school ~= SCHOOL.PHYSICAL then
                    cost, costType = spellInfo.baseCost or stats.baseMana * (spellInfo.baseCostPct or 0) / 100, Enum.PowerType.Mana;
                end
            end
            spellCost = cost or 0;
            calcedSpell.costType = costType or 0;
        end

        calcedSpell.baseCost = spellCost;
        calcedSpell.effectiveCost = spellCost;

        if calcedSpell.costType == Enum.PowerType.Mana then
            costHandler.Mana(calcedSpell, spellInfo, spellName, spellId);
        elseif calcedSpell.costType == Enum.PowerType.Rage then
            costHandler.Rage(calcedSpell, spellInfo, spellName, spellId);
        elseif calcedSpell.costType == Enum.PowerType.Energy then
            -- TODO: energy??
        end

        -- Prevent div by 0 in case the spell has simply no cost at all
        if calcedSpell.effectiveCost == 0 then
            calcedSpell.effectiveCost = -1;
        end
    else
        calcedSpell.baseCost = parentSpellData.baseCost;
        calcedSpell.effectiveCost = parentSpellData.effectiveCost;
        calcedSpell.costType = parentSpellData.costType;
        calcedSpell.castingData.castsToOom = parentSpellData.castingData.castsToOom;
        calcedSpell.castingData.timeToOom = parentSpellData.castingData.timeToOom;
    end

    --------------------------
    -- Flat mods

    local flatMod = parentValue or 0;

    if stats.spellModFlatValue[spellId] ~= nil then
        flatMod = flatMod + stats.spellModFlatValue[spellId].val;
        calcedSpell:AddToBuffList(stats.spellModFlatValue[spellId].buffs);
    end

    local extraSpellPower = 0;
    local extraHealPower = 0;

    if stats.spellModFlatSpellpower[spellId] ~= nil then
        extraSpellPower = stats.spellModFlatSpellpower[spellId].val;
        extraHealPower = extraHealPower + stats.spellModFlatSpellpower[spellId].val;
        calcedSpell:AddToBuffList(stats.spellModFlatSpellpower[spellId].buffs);
    end

    -- Flat damage and spell power against the target's creature type raise the damage done to it only, not heals,
    -- absorbs and mana.
    local versusDamage = stats.versusModFlatDamage[_addon.Target.creatureType];
    local versusSpellPower = stats.versusModFlatSpellpower[_addon.Target.creatureType];

    -- Flat healing the target takes (Amplify Magic, or less with Dampen Magic and Wound Poison): heals only, not
    -- absorbs. A negative value can take a heal below its base, not below 0 (FillBaseValues).
    local targetHealPower = stats.targetModHealPower.val;
    -- Spell damage the target takes (Amplify Magic, Dampen Magic, Judgement of the Crusader): effects that damage
    -- it only, not heals, absorbs and mana.
    local targetSpellPower = stats.targetSchoolModSpellPower[spellInfo.school];

    --------------------------
    -- Handle add triggered spell effect

    do
        local triggerFromSpell = spellId;
        if spellId == _addon.judgementSpell then
            triggerFromSpell = _addon.CONST.JUDGEMENT_ID;
        end

        if stats.spellModAddTriggerSpell[triggerFromSpell] ~= nil then
            local triggeredSpellId = stats.spellModAddTriggerSpell[triggerFromSpell].val;
            if triggeredSpellId > 0 then
                _addon.util.PrintDebug("Add triggered spell "..triggeredSpellId.." on spell "..spellId);
                local triggeredId = _addon:GetHandledSpellID(triggeredSpellId);
                if not triggeredId then
                    _addon.util.PrintError("Spell "..spellId.." has added trigger effect "..triggeredSpellId.." but that spell isn't handled!");
                else
                    calcedSpell:SetTriggeredSpell(triggeredId, 2);
                end
            elseif calcedSpell.effects[2] and calcedSpell.effects[2].effectFlags == ADDON_EFFECT_FLAGS.TRIGGERED_SPELL then
                _addon.util.PrintDebug("Remove triggered effect from spell "..spellId);
                calcedSpell:UnsetTriggeredSpell(2);
            end
        end
    end

    --------------------------
    -- Effects

    for i, calcedEffect in ipairs(calcedSpell.effects) do
        _addon.util.PrintDebug("Calculating effect " .. i);

        -- An effect the data doesn't have is a triggered spell an item or aura adds (SetTriggeredSpell).
        local effectData = spellInfo.effects[i] or {};

        --------------------------
        -- Charges

        if parentSpellData and parentSpellData.charges then
            calcedSpell.charges = parentSpellData.charges;
        elseif spellInfo.charges then
            calcedSpell.charges = spellInfo.charges;
            if stats.spellModCharges[spellId] then
                calcedSpell.charges = calcedSpell.charges + stats.spellModCharges[spellId].val;
                calcedSpell:AddToBuffList(stats.spellModCharges[spellId].buffs);
            end
        end

        --------------------------
        -- Ticks

        if effectData.tickPeriod then
            local tpms = effectData.tickPeriod * 1000;

            if stats.spellModFlatTickperiod[spellId] ~= nil then
                tpms = tpms + stats.spellModFlatTickperiod[spellId].val;
                calcedSpell:AddToBuffList(stats.spellModFlatTickperiod[spellId].buffs);
            end

            calcedEffect.ticks = math.floor(calcedSpell.durationNoHaste / tpms);
            calcedEffect.tickPeriod = tpms / 1000;

            if spellInfo.usePeriodicHaste
            or stats.spellModAllowDotHaste[spellId] and stats.spellModAllowDotHaste[spellId].val > 0 then
                calcedEffect.tickPeriod = calcedEffect.tickPeriod * hasteMult;
            end
        end

        -- Trigger spell spell effect, update triggered spell data
        if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.TRIGGERED_SPELL + ADDON_EFFECT_FLAGS.TRIGGER_SPELL_AURA) > 0 then
            _addon.util.PrintDebug("Has trigger spell effect, updating triggered spell!");
            local triggerWithValue = effectData.auraType == AURA_TYPES.SPELL_AURA_PERIODIC_TRIGGER_SPELL_WITH_VALUE and effectData.valueBase or nil;
            calcedEffect.spellData = CalcSpell(calcedEffect.triggeredSpell, calcedEffect.spellData, calcedSpell, triggerWithValue);
            if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.TRIGGER_SPELL_AURA) > 0 then
                effectHandler[effectData.effectType](effectData.auraType, calcedSpell, i, spellInfo, spellName, spellId);
            end
        else
            --------------------------
            -- Effect specific modifier

            -- Each effect for itself: Contingency Plan's absorb is no heal, though its first effect is.
            local isHeal = bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.HEAL) > 0;
            local isDuration = bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.DURATION) > 0;
            local isNotHealLike = not isHeal and bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.ABSORB) == 0;
            local dealsDamage = isNotHealLike and bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.MANA_RESTORE) == 0;
            SetBaseModifiers(isNotHealLike, isHeal, spellId, calcedSpell, isDuration, spellInfo, calcedEffect, effectData, spellName);

            --------------------------
            -- Effect bonus power scaling

            calcedEffect.effectivePower = 0;
            calcedEffect.flatMod = flatMod;

            if dealsDamage and versusDamage then
                calcedEffect.flatMod = calcedEffect.flatMod + versusDamage.val;
                calcedSpell:AddToBuffList(versusDamage.buffs);
            end

            -- Spell power. Power Word: Shield (forceScaleWithHeal) scales with healing power like a heal, but
            -- without what the target's auras add to the healing it takes. What the target takes goes through the
            -- spell power coefficient: listed only for an effect that has one (not Swiftmend's heal).
            if isHeal then
                calcedEffect.spellPower = stats.spellHealing + extraHealPower + targetHealPower;
                if targetHealPower ~= 0 and effectData.coef > 0 then
                    calcedSpell:AddToBuffList(stats.targetModHealPower.buffs);
                end
            elseif effectData.forceScaleWithHeal then
                calcedEffect.spellPower = stats.spellHealing + extraHealPower;
            else
                local schoolPower = stats.spellPower[spellInfo.school];
                for _, school in ipairs(SpellSchools(spellInfo)) do
                    schoolPower = math.max(schoolPower, stats.spellPower[school]);
                end
                calcedEffect.spellPower = schoolPower + extraSpellPower;
                if dealsDamage and versusSpellPower then
                    calcedEffect.spellPower = calcedEffect.spellPower + versusSpellPower.val;
                end
                if dealsDamage and targetSpellPower.val ~= 0 then
                    calcedEffect.spellPower = calcedEffect.spellPower + targetSpellPower.val;
                    calcedSpell:AddToBuffList(targetSpellPower.buffs);
                end
            end

            -- "This spell gains additional Spell Damage equal to 5% of your maximum Mana" (Arcane Wrath).
            if effectData.spellPowerPctOfMana then
                calcedEffect.spellPower = calcedEffect.spellPower + stats.manaMax * effectData.spellPowerPctOfMana / 100;
            end

            if effectData.coef > 0 then
                local coef = effectData.coef;

                if stats.spellModFlatSpellScale[spellId] then
                    coef = coef + stats.spellModFlatSpellScale[spellId].val / 100;
                    calcedSpell:AddToBuffList(stats.spellModFlatSpellScale[spellId].buffs);
                end

                if stats.spellModPctSpellScale[spellId] then
                    coef = coef * (100 + stats.spellModPctSpellScale[spellId].val) / 100;
                    calcedSpell:AddToBuffList(stats.spellModPctSpellScale[spellId].buffs);
                end

                -- Outleveled ranks keep only a share of the bonus (not the dummy auras, whose own level data
                -- says nothing about the spell that deals the damage).
                local lowRankShare = 1;
                if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.DUMMY_AURA) == 0 then
                    lowRankShare = LowRankShare(spellInfo);
                end
                calcedEffect.lowRankShare = lowRankShare;
                coef = coef * lowRankShare;

                calcedEffect.effectiveSpCoef = coef * calcedEffect.modBonus;
                calcedEffect.effectivePower = calcedEffect.spellPower * calcedEffect.effectiveSpCoef;

                -- TODO: LB idol only uses base coef, if ever used for something else this probably needs to change
                if i == 1 and stats.spellModEff1FlatSpellpower[spellId] then
                    calcedEffect.spellPower = calcedEffect.spellPower + stats.spellModEff1FlatSpellpower[spellId].val;
                    calcedEffect.effectivePower = calcedEffect.effectivePower + stats.spellModEff1FlatSpellpower[spellId].val * effectData.coef * lowRankShare;
                    calcedSpell:AddToBuffList(stats.spellModEff1FlatSpellpower[spellId].buffs);
                end
            end

            -- Attack power
            local versusAttackPower; ---@type UniformStat|nil
            if spellInfo.defType == DEF_TYPE.RANGED then
                calcedEffect.attackPower = stats.attackPowerRanged;
                versusAttackPower = stats.versusModFlatAttackpowerRanged[_addon.Target.creatureType];
            else
                calcedEffect.attackPower = stats.attackPower;
                versusAttackPower = stats.versusModFlatAttackpower[_addon.Target.creatureType];
            end
            if versusAttackPower then
                calcedEffect.attackPower = calcedEffect.attackPower + versusAttackPower.val;
            end

            calcedEffect.effectiveApCoef = effectData.coefAP * calcedEffect.modBonus;

            if effectData.perResouce then
                local perPoint = effectData.perResouce;
                -- Combo points only exist in combat, when they are secret on Forever; use the assumed
                -- value from the settings (Target > Assumed combo points).
                local cp = SpellCalc_settings.assumedComboPoints or 5;
                calcedEffect.effectiveApCoef = calcedEffect.effectiveApCoef * cp;
                calcedEffect.flatMod = calcedEffect.flatMod + perPoint * cp;
            end

            calcedEffect.effectivePower = calcedEffect.effectivePower + calcedEffect.attackPower * calcedEffect.effectiveApCoef;

            --------------------------
            -- Effect values

            -- Pre process script hook
            scripting.DoSpell(EFFECT_TYPE.SCRIPT_SPELLMOD_EFFECT_PRE, calcedSpell, calcedEffect, spellId, spellInfo, spellName);

            assert(effectHandler[effectData.effectType] ~= nil, "No effect handler for effect #"..i..":"..effectData.effectType.." on spell ("..spellId..") "..spellName);

            effectHandler[effectData.effectType](effectData.auraType, calcedSpell, i, spellInfo, spellName, spellId);

            -- Spell power and attack power against the target's creature type are listed only for an effect that uses
            -- them. That is known now: the handler can set its own coefficients (Seal of Righteousness).
            if dealsDamage and versusSpellPower and calcedEffect.effectiveSpCoef ~= 0 then
                calcedSpell:AddToBuffList(versusSpellPower.buffs);
            end
            if versusAttackPower and (calcedEffect.effectiveApCoef ~= 0 or effectData.weaponCoef or effectData.weaponDpsMult
            or bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.AUTO_ATTACK) > 0) then
                calcedSpell:AddToBuffList(versusAttackPower.buffs);
            end

            --------------------------
            -- Aura stacking (Lacerate's bleed): kept at full stacks by a cast before the last tick, so a cast
            -- gets one tick less. It misses, is dodged or resisted like the effect itself.

            if bit.band(calcedEffect.effectFlags, ADDON_EFFECT_FLAGS.STACKABLE_AURA) > 0 then
                local stackCount = effectData.auraStacks;
                local stackData = calcedEffect.auraStack;
                assert(stackCount and stackData, "stackCount or stackData mising for aura stack handler!");
                local done = calcedEffect.avgCombined * calcedEffect.ticks;
                local mitigated = done > 0 and calcedEffect.avgAfterMitigation / done or 1;
                stackData.stacks = stackCount;
                stackData.ticks = calcedEffect.ticks - 1;
                stackData.min = calcedEffect.min * stackCount;
                stackData.max = calcedEffect.max * stackCount;
                stackData.avg = calcedEffect.avg * stackCount;
                stackData.avgCombined = stackData.avg;
                stackData.avgAfterMitigation = stackData.ticks * stackData.avgCombined * mitigated;
                stackData.perSec = stackData.avgAfterMitigation / calcedSpell.effCastTime;
                stackData.perSecDurOrCD = calcedEffect.perSecDurOrCD * stackCount;
                stackData.perResource = stackData.avgAfterMitigation / calcedSpell.effectiveCost;
                stackData.doneToOom = calcedSpell.castingData.castsToOom * stackData.avgAfterMitigation;
            end
        end
    end

    --------------------------
    -- Combined direct + HoT/DoT data

    if calcedSpell.combined ~= nil then
        ---@type CombinedData
        local cd = calcedSpell.combined;
        local eff1 = calcedSpell.effects[1];
        local eff2 = calcedSpell.effects[2];
        local effectData2 = spellInfo.effects[2];
        local totalEff2 = eff2.ticks * eff2.avg;

        cd.fullDuration.hitAvg = eff1.avg + totalEff2;
        cd.fullDuration.critAvg = eff1.avgCrit + totalEff2;
        cd.fullDuration.perResource = eff1.perResource + eff2.perResource;
        cd.fullDuration.perSecond = eff1.perSec + eff2.perSec;
        cd.fullDuration.doneToOom = eff1.doneToOom + eff2.doneToOom;

        local ticksPerCast = math.floor(castTime / effectData2.tickPeriod);
        cd.spam.ticksUsed = ticksPerCast;

        if ticksPerCast > 0 then
            local tickDonePerCast = ticksPerCast * eff2.avg;
            cd.spam.hitAvg = tickDonePerCast + eff1.avg;
            cd.spam.critAvg = tickDonePerCast + eff1.avgCrit;
            cd.spam.perSecond = eff1.perSec + tickDonePerCast / castTime;
            cd.spam.perResource = eff1.perResource + (eff2.perResource * (ticksPerCast / eff2.ticks));
            local hitCastsToOom = calcedSpell.castingData.castsToOom;
            if calcedSpell.hitChance > 0 then
                hitCastsToOom = hitCastsToOom * calcedSpell.hitChance / 100;
            end
            local ticksPerCastToOom = hitCastsToOom * ticksPerCast;
            cd.spam.doneToOom = eff1.doneToOom + ticksPerCastToOom * eff2.avg;
        end
    end

    --------------------------
    -- Dual wield data
    if calcedSpell.dualWield then
        ---@type DualWieldData
        local dw = calcedSpell.dualWield;
        local calcedEffectMH = calcedSpell.effects[1];
        local calcedEffectOH = calcedSpell.effects[2];
        if calcedEffectMH.spellData then calcedEffectMH = calcedEffectMH.spellData.effects[1] end
        if calcedEffectOH.spellData then calcedEffectOH = calcedEffectOH.spellData.effects[1] end

        dw.min.mh = calcedEffectMH.min;
        dw.min.oh = calcedEffectOH.min;
        dw.max.mh = calcedEffectMH.max;
        dw.max.oh = calcedEffectOH.max;
        dw.avg.mh = calcedEffectMH.avg;
        dw.avg.oh = calcedEffectOH.avg;

        dw.minCrit.mh = calcedEffectMH.minCrit;
        dw.minCrit.oh = calcedEffectOH.minCrit;
        dw.maxCrit.mh = calcedEffectMH.maxCrit;
        dw.maxCrit.oh = calcedEffectOH.maxCrit;
        dw.avgCrit.mh = calcedEffectMH.avgCrit;
        dw.avgCrit.oh = calcedEffectOH.avgCrit;

        dw.critChance.mh = calcedEffectMH.spellData and calcedEffectMH.spellData.critChance or calcedSpell.critChance;
        dw.critChance.oh = calcedEffectOH.spellData and calcedEffectOH.spellData.critChance or calcedSpell.critChance;

        dw.perSec = calcedEffectMH.perSec + calcedEffectOH.perSec;
        dw.perResource = calcedEffectMH.perResource + calcedEffectOH.perResource;
        dw.avgAfterMitigation = calcedEffectMH.avgAfterMitigation + calcedEffectOH.avgAfterMitigation;
    end

    calcedSpell.updated = currentState;

    -- _addon.util.PrintDebug("== Updated spell (".. spellId .. ") " .. spellName .. " ==");
    -- _addon.util.PrintDebug(calcedSpell);
    -- _addon.util.PrintDebug("===========================================");

    return calcedSpell;
end

do
    local updateStaggerFrame = CreateFrame("Frame");
    local timerDiff = 0;
    local waitForUpdate = false;

    ---Only update every 1/3 sec instead of possibly after every single change
    ---@param self any
    ---@param diff number
    local function UpdateUpdate(self, diff)
        timerDiff = timerDiff + diff;
        if timerDiff > 0.333 then
            currentState = currentState + 1;
            _addon.util.PrintDebug("Increment state! " .. currentState);
            updateStaggerFrame:SetScript("OnUpdate", nil);
            timerDiff = 0;
            waitForUpdate = false;
        end
    end

    --- Trigger full update
    function _addon:TriggerUpdate()
        if waitForUpdate then
            return;
        end
        self.util.PrintDebug("Update triggered!");
        updateStaggerFrame:SetScript("OnUpdate", UpdateUpdate);
    end
end

--- Handled spell ID of an item's use effect, or nil (not a use item, or its spell isn't handled).
-- The generated map first; an item the data doesn't know (a hotfix) may still use a known spell.
---@param itemID integer
---@return integer|nil
function _addon:GetItemUseSpellID(itemID)
    if type(itemID) ~= "number" or self.api.IsSecret(itemID) then return end
    local spellID = self.itemUseSpells[itemID];
    if not spellID and C_Item and C_Item.GetItemSpell then
        local _, id = C_Item.GetItemSpell(itemID);
        spellID = Unsecret(id);
    end
    if not spellID then return end
    return self:GetHandledSpellID(spellID);
end

--- Return the handled spell ID (if different) or nil if spell is not handled by the addon
---@param spellID integer
---@return integer|nil
function _addon:GetHandledSpellID(spellID)
    if self.CONST.JUDGEMENT_IDS[spellID] then
        if not self.judgementSpell then
            return;
        end
        spellID = self.judgementSpell;
    end

    -- A passive can replace a spell with another one (Exorcist: every rank of Exorcism). Tooltips and action
    -- buttons may still report the spell that was learned; calculate the one that is cast.
    if GetOverrideSpell then
        local override = GetOverrideSpell(spellID);
        override = Unsecret(override);
        if override and override ~= spellID and self.spellInfo[override] then
            spellID = override;
        end
    end

    if self.spellInfo[spellID] == nil then
        return;
    end

    return spellID;
end

--- Get calculated spell if it is handled by the addon, updates or creates spell data if needed
---@param spellID integer
---@return CalcedSpell|nil
function _addon:GetCalcedSpell(spellID)
    local handledSpellId = self:GetHandledSpellID(spellID);

    if not handledSpellId then
        return;
    end

    if calcedSpells[handledSpellId] == nil or calcedSpells[handledSpellId].updated < currentState then
        calcedSpells[handledSpellId] = CalcSpell(handledSpellId, calcedSpells[handledSpellId]);
    end

    return calcedSpells[handledSpellId];
end

--- Return current calculated spell data if there is any
---@param spellID integer
---@return CalcedSpell|nil
function _addon:GetCurrentSpellData(spellID)
    return calcedSpells[spellID];
end

--- Get the current incrementing internal update state
function _addon:GetCurrentState()
    return currentState;
end

_G["SpellCalc"] = {
    GetSpell = function (spellId)
        return _addon:GetCalcedSpell(spellId);
    end
}