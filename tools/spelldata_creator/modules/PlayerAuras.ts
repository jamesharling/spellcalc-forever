import { AuraHandlers } from "./../ItemAuraHandlers";
import { createEffectLua, createFileHead } from "./../itemFunctions";
import { SpellData, SpellEffect } from "./../SpellData";
import { report } from "../report";

const DO_AURAS: { [index: number]: true | undefined } = {
    [AURA_TYPE.SPELL_AURA_PERIODIC_ENERGIZE]: true,
    [AURA_TYPE.SPELL_AURA_MOD_HIT_CHANCE]: true,
    [AURA_TYPE.SPELL_AURA_MOD_SPELL_HIT_CHANCE]: true,
    [AURA_TYPE.SPELL_AURA_MOD_DAMAGE_DONE_CREATURE]: true,
    [AURA_TYPE.SPELL_AURA_MOD_DAMAGE_PERCENT_DONE]: true,
    [AURA_TYPE.SPELL_AURA_MOD_POWER_REGEN]: true,
    [AURA_TYPE.SPELL_AURA_MOD_MANA_REGEN_INTERRUPT]: true,
    [AURA_TYPE.SPELL_AURA_MOD_MELEE_ATTACK_POWER_VERSUS]: true,
    [AURA_TYPE.SPELL_AURA_MOD_FLAT_SPELL_DAMAGE_VERSUS]: true,
    [AURA_TYPE.SPELL_AURA_MOD_DAMAGE_DONE_VERSUS]: true,
    [AURA_TYPE.SPELL_AURA_MOD_TARGET_RESISTANCE]: true,
    [AURA_TYPE.MOD_HEALING_DONE_PERCENT]: true,
    [AURA_TYPE.SPELL_AURA_ADD_FLAT_MODIFIER]: true,
    [AURA_TYPE.SPELL_AURA_ADD_PCT_MODIFIER]: true,
}

/**
 * Effects that put an aura on the player: their own auras, and area auras that reach the player from a
 * party member, the player's pet (Master Demonologist, Soul Link), a friendly caster or the pet's owner.
 */
const PLAYER_AURA_EFFECTS = new Set<number>([
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AURA,
    EFFECT_TYPE.SPELL_EFFECT_PERSISTENT_AREA_AURA,
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AREA_AURA_PARTY,
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AREA_AURA_PET,
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AREA_AURA_FRIEND,
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AREA_AURA_OWNER,
]);

export class PlayerAuras
{
    private readonly spellData: SpellData;
    private readonly auraHandlers: AuraHandlers;

    constructor(spellData: SpellData, auraHandlers: AuraHandlers)
    {
        this.spellData = spellData;
        this.auraHandlers = auraHandlers;
    }

    /**
     * Process spell and return addon effect data if spell has a valid effect.
     * @param spellId 
     */
    private processEffects(spellEffects: SpellEffect[]): AddonEffectData[]
    {
        const aedarr: AddonEffectData[] = [];

        if (!spellEffects) return aedarr;

        const misc = this.spellData.getSpellMisc(spellEffects[0].SpellID, true);
        if (!misc) return aedarr;

        //if (misc.Attributes_0 & SPELL_ATTR0.SPELL_ATTR_PASSIVE) return aedarr;
        if (misc.Attributes_0 & SPELL_ATTR0.SPELL_ATTR_DO_NOT_DISPLAY) return aedarr;

        // A buff can carry the same effect twice, once for its target and once for its caster (Forever's Power
        // Infusion buffs the priest as well as the target). Whoever has the buff got one of the two.
        const isRepeatForOtherUnit = (effect: SpellEffect) => spellEffects.some(other => other.EffectIndex < effect.EffectIndex
            && other.ImplicitTarget_0 !== effect.ImplicitTarget_0
            && other.Effect === effect.Effect
            && other.EffectAura === effect.EffectAura
            && other.EffectBasePointsF === effect.EffectBasePointsF
            && other.EffectMiscValue_0 === effect.EffectMiscValue_0
            && other.EffectMiscValue_1 === effect.EffectMiscValue_1
            && other.EffectSpellClassMask_0 === effect.EffectSpellClassMask_0
            && other.EffectSpellClassMask_1 === effect.EffectSpellClassMask_1
            && other.EffectSpellClassMask_2 === effect.EffectSpellClassMask_2
            && other.EffectSpellClassMask_3 === effect.EffectSpellClassMask_3);

        for (let spellEffect of spellEffects)
        {
            if (!PLAYER_AURA_EFFECTS.has(spellEffect.Effect)) continue;
            if (!DO_AURAS[spellEffect.EffectAura]) continue;
            if (isRepeatForOtherUnit(spellEffect)) continue;
            if (!this.auraHandlers.handlers[spellEffect.EffectAura])
            {
                throw new Error("Aura type " + spellEffect.EffectAura + " not handled! spellId: " + spellEffect.SpellID);
            }

            try
            {
                const aed = this.auraHandlers.handlers[spellEffect.EffectAura](spellEffect);
                if (aed) aedarr.push(aed);
            }
            catch (error)
            {
                report(`${this.spellData.getSpellNameWithRank(spellEffect.SpellID)} [${spellEffect.SpellID}] effect ${spellEffect.EffectIndex} skipped: ${error}`);
            }
        }

        return aedarr;
    }

    private getSpellData()
    {
        const filteredSpells = new Map<number, AddonEffectData[]>();

        console.log("Building spell aura data...");

        const spells = this.spellData.spellEffectsBySpellId;

        for (const [spellId, effects] of spells)
        {
            const addonEffects = this.processEffects(effects);
            if (addonEffects.length === 0) continue;

            if (!filteredSpells.has(spellId)) filteredSpells.set(spellId, []);
            const flistentry = filteredSpells.get(spellId)!;
            for (const aeff of addonEffects)
            {
                flistentry.push(aeff);
            }
        }

        return filteredSpells;
    }

    getAuraLua()
    {
        console.log("Creating Lua for spell aura data...");

        const auraData = this.getSpellData();

        let luaStr = ""

        luaStr = createFileHead();
        luaStr += "---@type table<integer, UnitAuraEffect[]>\n"
        luaStr += "_addon.aurasPlayer = {\n";

        for (const [spellId, effects] of auraData)
        {
            luaStr += `    [${spellId}] = { -- ${this.spellData.getSpellName(spellId).Name_lang}\n`;
            for (let i = 0; i < effects.length; i++)
            {
                luaStr += createEffectLua("        ", effects[i]);
            }
            luaStr += `    },\n`;
        }

        luaStr += `}\n`;

        console.log("Aura data created!");
        return luaStr;
    }
}
