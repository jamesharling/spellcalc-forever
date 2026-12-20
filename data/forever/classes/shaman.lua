---@class AddonEnv
local _addon = select(2, ...);
local _, playerClass = UnitClass("player");
if playerClass ~= "SHAMAN" then
    return;
end

--------------------------------------------------------------------------
-- Player auras
--------------------------------------------------------------------------

-- Nature's Swiftness dummy
_addon.aurasPlayer[16188] = {
    {
        type = _addon.CONST.EFFECT_TYPE.TRIGGER_UPDATE,
        value = 0
    }
};

-- Lightning Mastery's buff dummy: shorter cast times, which come from the game
_addon.aurasPlayer[16166] = {
    {
        type = _addon.CONST.EFFECT_TYPE.TRIGGER_UPDATE,
        value = 0
    }
};

-- Water Shield
_addon.aurasPlayer[408510] = {
    {
        type = _addon.CONST.EFFECT_TYPE.SCRIPT_AURASCRIPT,
        value = 0, -- the script works out the mana itself; aura effects need a value or a scriptValue
        scriptKey = "Water_Shield",
    }
};

-- Improved Stormstrike: "Regenerating $s1% of your normal Mana regeneration while casting spells."
_addon.aurasPlayer[1238931] = {
    {
        type = _addon.CONST.EFFECT_TYPE.FSR_SPIRIT_REGEN,
        value = 50,
    }
};

-- TODO: Convert T3 effect to new system
--[[ local T3LightningShieldEffect = {
    condition = _addon.CONST.BUFF_CONDITIONS.EARTHSHATTERER_8PCS,
    effect = _addon.EFFECT_TYPE.MOD_MANA_PER_5,
    value = 15,
}
_addon.aurasPlayer[324] = T3LightningShieldEffect;
_addon.aurasPlayer[325] = T3LightningShieldEffect;
_addon.aurasPlayer[905] = T3LightningShieldEffect;
_addon.aurasPlayer[945] = T3LightningShieldEffect;
_addon.aurasPlayer[8134] = T3LightningShieldEffect;
_addon.aurasPlayer[10431] = T3LightningShieldEffect;
_addon.aurasPlayer[10432] = T3LightningShieldEffect;
 ]]

 --------------------------------------------------------------------------
-- Scripts
--------------------------------------------------------------------------

---@type AuraEffectBase
local wsAura = {
    type = _addon.CONST.EFFECT_TYPE.MOD_MANA_PER_5,
}
_addon.scripting.RegisterAuraScript("Water_Shield", function (apply, auraId, fromPlayer, scriptType, cacheValue)
    local name = "WaterShield";
    if apply then
        local mana = _addon.api.Unsecret(UnitPowerMax("player", 0), _addon.stats.manaMax);
        local restorePer5 = (1 / 500) * mana;
        _addon:ApplyAuraEffect(name, wsAura, restorePer5, auraId, fromPlayer);
        return restorePer5;
    else
        assert(cacheValue, "Water Shield aura removed while cacheValue is nil!");
        _addon:RemoveAuraEffect(name, wsAura, cacheValue, auraId, fromPlayer);
    end
end);

-- Maelstrom Weapon's buff: "increases its damage by $w3%" per application. The buff spell carries the value of
-- 5/5 (15%); the talent stores its rank's own value (3% per rank, modules/talentDummies.ts), which is applied
-- again when the talent changes while the buff is up. Without a stored value the aura data's value applies.
do
    local scripting = _addon.scripting;
    local EFFECT_TYPE = _addon.CONST.EFFECT_TYPE;
    local talentKey = "Shaman_Maelstrom_Weapon";
    local effects = _addon.aurasPlayer[408505] or {};
    for k, generated in ipairs(effects) do
        if generated.type == EFFECT_TYPE.SPELLMOD_PCT_DAMAGE_HEALING and generated.value then
            ---@type AuraEffectBase
            local damage = { type = generated.type, affectSpell = generated.affectSpell };
            local fallback = generated.value;
            ---Applications while the buff is up, with the number of stacks and the percentage applied.
            local active = {};
            local function Pct(stacks)
                local perStack = scripting.GetValue(talentKey);
                if perStack <= 0 then
                    perStack = fallback;
                end
                return perStack * stacks;
            end
            -- The aura data multiplies the value 1 by the stacks: the script gets their number.
            effects[k] = { type = EFFECT_TYPE.SCRIPT_AURASCRIPT, scriptKey = "Maelstrom_Weapon", value = 1, hasStacks = true };
            scripting.RegisterAuraScript("Maelstrom_Weapon", function(apply, id, fromPlayer, _, _, stacks)
                if apply then
                    local pct = Pct(stacks);
                    _addon:ApplyAuraEffect("Maelstrom Weapon", damage, pct, id, fromPlayer);
                    table.insert(active, { id = id, fromPlayer = fromPlayer, stacks = stacks, pct = pct });
                    return pct;
                end
                for i, a in ipairs(active) do
                    if a.id == id then
                        _addon:RemoveAuraEffect("Maelstrom Weapon", damage, a.pct, a.id, a.fromPlayer);
                        table.remove(active, i);
                        return;
                    end
                end
            end);
            scripting.OnValueChanged(talentKey, function()
                for _, a in ipairs(active) do
                    local pct = Pct(a.stacks);
                    if pct ~= a.pct then
                        _addon:RemoveAuraEffect("Maelstrom Weapon", damage, a.pct, a.id, a.fromPlayer);
                        _addon:ApplyAuraEffect("Maelstrom Weapon", damage, pct, a.id, a.fromPlayer);
                        a.pct = pct;
                    end
                end
            end);
        end
    end
end
