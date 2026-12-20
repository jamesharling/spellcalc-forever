import { SpellData, SpellEffect, SpellMisc, SpellLevel, SpellCategory, SpellCooldown, SpellPower, SpellEquippedItems, SpellAuraOptions } from "./SpellData";
import * as fs from "fs";
import { getListedSealProc, isSeal, SealType } from "./paladinCrap";
import { ItemSetCreator } from "./ItemSetCreator";
import { ClassSpellLists } from "./ClassSpellLists";
import { ClassSpellSets } from "./ClassSpellSets";
import { ItemEffectsCreator } from "./ItemEffectsCreator";
import { cfg, getBuildInfo } from "./config";
import { TalentsCreator } from "./modules/TalentCreator";
import { AuraHandlers } from "./ItemAuraHandlers";
import { isPlayerClass } from "./helper";
import { SpellLevelScaling } from "./modules/SpellLevelScaling/SpellLevelScaling";
import { applyHotfixes } from "./modules/hotFix";
import { PlayerAuras } from "./modules/PlayerAuras";
import { TargetAuras } from "./modules/TargetAuras";
import { ItemSpells } from "./modules/ItemSpells";
import { SkillData } from "./modules/SkillData";
import { TraitData } from "./modules/TraitData";
import { fillBaseAndRange, getEffectBase } from "./effectValues";
import { createFileHead } from "./itemFunctions";
import { report, reportSection, writeReport } from "./report";
import { stunnedDamagePct } from "./spellDataFixes";
import path from "path";

console.log(`SpellCalc Forever data generator, client build ${getBuildInfo().product} ${getBuildInfo().version}`);

const DO_CLASSES: PlayerClass[] = [
    PlayerClass.DRUID,
    PlayerClass.PRIEST,
    PlayerClass.WARLOCK,
    PlayerClass.MAGE,
    PlayerClass.PALADIN,
    PlayerClass.SHAMAN,
    //PlayerClass.HUNTER,
    //PlayerClass.WARRIOR,
    //PlayerClass.ROGUE,
];

const SCHOOL_MASK_TO_ENUM = {
    [SCHOOL_MASK.NONE]: 0,
    [SCHOOL_MASK.PHYSICAL]: 1,
    [SCHOOL_MASK.HOLY]: 2,
    [SCHOOL_MASK.FIRE]: 3,
    [SCHOOL_MASK.NATURE]: 4,
    [SCHOOL_MASK.FROST]: 5,
    [SCHOOL_MASK.SHADOW]: 6,
    [SCHOOL_MASK.ARCANE]: 7,
}

const USEFUL_SPELL_MECHANICS: {[sm: number]: boolean} = {
    [SpellMechanic.BLEED]: true,
    [SpellMechanic.INFECTED]: true
}

/** Effects that put an aura on a unit, which aura charges (SpellAuraOptions.ProcCharges) can belong to. */
const AURA_APPLYING_EFFECTS = new Set<number>([
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AURA,
    EFFECT_TYPE.SPELL_EFFECT_PERSISTENT_AREA_AURA,
    EFFECT_TYPE.SPELL_EFFECT_APPLY_AREA_AURA_PARTY,
    EFFECT_TYPE.SPELL_EFFECT_HEALTH_FUNNEL,
]);

const spellData = new SpellData();
applyHotfixes(spellData);
const skillData = new SkillData();
const traitData = new TraitData(skillData);
const classSpellLists = new ClassSpellLists(spellData, skillData, traitData, DO_CLASSES);
const classSpellSets = new ClassSpellSets(spellData);
const auraHandlers = new AuraHandlers(spellData, classSpellLists, classSpellSets);
const talentCreator = new TalentsCreator(spellData, auraHandlers, classSpellSets, traitData, classSpellLists);
const spellLevelScaling = new SpellLevelScaling(spellData, classSpellLists);
const playerAuras = new PlayerAuras(spellData, auraHandlers);
const targetAuras = new TargetAuras(spellData);

const SpellClassSet = {
    MAGE: 3,
    WARRIOR: 4,
    WARLOCK: 5,
    PRIEST: 6,
    DRUID: 7,
    ROGUE: 8,
    HUNTER: 9,
    PALADIN: 10,
    SHAMAN: 11,
}

/**
 * Should class be handled?
 * @param pclass
 * @returns
 */
function shouldDoClass(pclass: string)
{
    return isPlayerClass(pclass) && DO_CLASSES.indexOf(pclass) !== -1;
}

/**
 * The proc spell that deals a Seal of Fury rank's damage: the aura's trigger spell, or, where the data has
 * none (rank 5), the spell its tooltip takes the damage from ("$20416s1").
 */
function getSealOfFuryProc(effect: SpellEffect)
{
    let procId = effect.EffectTriggerSpell;
    if (!procId)
    {
        const spell = spellData.getSpell(effect.SpellID);
        const m = (spell.AuraDescription_lang || spell.Description_lang || "").match(/\$(\d+)s1/);
        if (m) procId = Number(m[1]);
    }
    if (!procId) throw new Error("No proc spell found for Seal of Fury " + effect.SpellID);
    if (spellData.getSpellName(procId).Name_lang != spellData.getSpellName(effect.SpellID).Name_lang)
    {
        throw new Error(`Proc ${procId} of Seal of Fury ${effect.SpellID} has a different name`);
    }
    return procId;
}

function handleDummyAura(effect: SpellEffect, ei: EffectInfo, ri: RankInfo) {
    const sealType = isSeal(effect.SpellID);
    if (sealType !== false)
    {
        if (sealType == SealType.SOR) {
            // Base points that scale with weapon speed (core/effectHandlers.lua); the damage itself is dealt by
            // a proc spell, which is what talents like Improved Seals modify.
            fillBaseAndRange(ei, effect);
            const procId = getListedSealProc(effect.SpellID);
            if (!procId) throw new Error("No proc spell listed in sealData.json for Seal of Righteousness " + effect.SpellID);
            ei.procSpell = procId;
            return;
        }
        if (sealType == SealType.SOF) {
            // Constant damage per swing, the proc spell's own value (the seal's tooltip shows it as $<proc>s1).
            // The aura's own base points and coefficient aren't used, and its coefficient differs between ranks.
            const procId = getSealOfFuryProc(effect);
            const proc = spellData.getSpellEffects(procId)[0];
            if (proc.Effect != EFFECT_TYPE.SPELL_EFFECT_SCHOOL_DAMAGE) throw new Error("Seal of Fury proc " + procId + " isn't school damage");
            fillBaseAndRange(ei, proc);
            ei.valuePerLevel = proc.EffectRealPointsPerLevel;
            ei.coef = proc.EffectBonusCoefficient;
            ei.coefAP = proc.BonusCoefficientFromAP;
            ei.procSpell = procId;
            return;
        }
    }

    const spellName = spellData.getSpellName(effect.SpellID).Name_lang;

    // Prayer of Mending
    if (spellName == "Prayer of Mending")
    {
        ri.charges = 5;
        fillBaseAndRange(ei, effect);
        ei.coef = effect.EffectBonusCoefficient;
        ri.forceHeal = true;
        ri.defenseType = DEFENSE_TYPE.MAGIC;
        return;
    }

    throw new Error("Dummy aura effect not supported!");
}

function handleDummyEffect(_rankInfo: RankInfo, _effect: SpellEffect, _effectNum: number, spellName: string)
{
    // Judgement of Righteousness and Judgement of Fury carry their seal's values in dummy effects; their
    // damage is the school damage effect.
    if (spellName == "Judgement of Righteousness" || spellName == "Judgement of Fury") return;

    throw new Error("Dummy effect not handled!");
}

/**
 * SPELL_EFFECT_APPLY_AURA and SPELL_EFFECT_PERSISTENT_AREA_AURA
 */
function applyAuraAreaAura(rankInfo: RankInfo, effect: SpellEffect, effectNum: number, spellName: string) {
    const saopts = spellData.getSpellAuraOptions(effect.SpellID);

    rankInfo.effects[effectNum] = {
        effectType: effect.Effect,
        auraType: effect.EffectAura,
        coef: effect.EffectBonusCoefficient,
        coefAP: effect.BonusCoefficientFromAP,
        valueBase: 0,
        valueRange: 0,
        valuePerLevel: effect.EffectRealPointsPerLevel,
        forceScaleWithHeal: false,
        period: 0,
        weaponCoef: 0,
        mechanic: effect.EffectMechanic,
        perResource: effect.EffectPointsPerResource,
        triggeredSpell: 0,
    };
    fillBaseAndRange(rankInfo.effects[effectNum], effect);

    if (saopts && saopts.CumulativeAura > 1) rankInfo.effects[effectNum].auraStacks = saopts.CumulativeAura;

    switch (effect.EffectAura) {
        case AURA_TYPE.SPELL_AURA_PERIODIC_HEAL:
            rankInfo.effects[effectNum].period = effect.EffectAuraPeriod / 1000;
            break;
        case AURA_TYPE.SPELL_AURA_PERIODIC_DAMAGE:
        case AURA_TYPE.SPELL_AURA_PERIODIC_LEECH:
            rankInfo.effects[effectNum].period = effect.EffectAuraPeriod / 1000;
            break;
        case AURA_TYPE.SPELL_AURA_SCHOOL_ABSORB:
        case AURA_TYPE.SPELL_AURA_MANA_SHIELD:
            if (spellName == "Power Word: Shield") rankInfo.effects[effectNum].forceScaleWithHeal = true;
            // "Drains $e mana per damage absorbed": $e is the effect's amplitude.
            if (effect.EffectAura === AURA_TYPE.SPELL_AURA_MANA_SHIELD && effect.EffectAmplitude > 0)
            {
                rankInfo.effects[effectNum].manaPerDamage = effect.EffectAmplitude;
            }
            break;
        case AURA_TYPE.SPELL_AURA_DAMAGE_SHIELD:
            break;
        case AURA_TYPE.SPELL_AURA_PROC_TRIGGER_SPELL:
            {
                rankInfo.effects[effectNum].triggeredSpell = effect.EffectTriggerSpell;
            } break;
        case AURA_TYPE.SPELL_AURA_PERIODIC_TRIGGER_SPELL:
        case AURA_TYPE.SPELL_AURA_PERIODIC_TRIGGER_SPELL_WITH_VALUE:
            {
                rankInfo.effects[effectNum].triggeredSpell = effect.EffectTriggerSpell;
                rankInfo.effects[effectNum].period = effect.EffectAuraPeriod / 1000;
            } break;
        case AURA_TYPE.SPELL_AURA_DUMMY:
            handleDummyAura(effect, rankInfo.effects[effectNum], rankInfo);
            break;
        case AURA_TYPE.SPELL_AURA_PROC_TRIGGER_DAMAGE:
        case AURA_TYPE.MOD_POWER_REGEN_PERCENT:
            break;
        case AURA_TYPE.SPELL_AURA_PERIODIC_ENERGIZE:
            rankInfo.effects[effectNum].period = effect.EffectAuraPeriod / 1000;
            break;
        case AURA_TYPE.SPELL_AURA_OBS_MOD_MANA:
            // A percentage of maximum mana per tick; a period of 0 means the default 5 seconds.
            rankInfo.effects[effectNum].period = effect.EffectAuraPeriod ? effect.EffectAuraPeriod / 1000 : 5;
            break;
        case AURA_TYPE.SPELL_AURA_MOD_POWER_REGEN:
            // Mana per 5 seconds for the duration (drinks); stored per 2-second regen tick.
            rankInfo.effects[effectNum].valueBase = rankInfo.effects[effectNum].valueBase * 0.4;
            rankInfo.effects[effectNum].valueRange = rankInfo.effects[effectNum].valueRange * 0.4;
            rankInfo.effects[effectNum].period = 2;
            break;
        default:
            if (effect.EffectMechanic != 0) {
                const misc = spellData.getSpellMisc(effect.SpellID);
                if (rankInfo.school != 1
                    && (misc["Attributes_6"] & SPELL_ATTR6.SPELL_ATTR_NO_BINARY_OR_MAYBE_NOT_IDK_WHAT_THIS_DOES) === 0) {
                    rankInfo.isBinary = true;
                }
                rankInfo.effects.splice(effectNum);
            } else {
                throw new Error("Aura type not supported! " + effect.EffectAura);
            }
    }
}

/**
 * SPELL_EFFECT_SCHOOL_DAMAGE and SPELL_EFFECT_HEALTH_LEECH
 */
function directDmg(rankInfo: RankInfo, effect: SpellEffect, effectNum: number) {
    rankInfo.effects[effectNum] = {
        effectType: effect.Effect,
        coef: effect.EffectBonusCoefficient,
        coefAP: effect.BonusCoefficientFromAP,
        valueBase: 0,
        valueRange: 0,
        valuePerLevel: effect.EffectRealPointsPerLevel,
        forceScaleWithHeal: false,
        period: 0,
        weaponCoef: 0,
        mechanic: effect.EffectMechanic,
        perResource: effect.EffectPointsPerResource,
        triggeredSpell: 0,
    };
    fillBaseAndRange(rankInfo.effects[effectNum], effect);

    if (effect.EffectChainTargets > 1 && effect.EffectChainAmplitude < 1)
    {
        rankInfo.effects[effectNum].chainInfo = {
            chains: effect.EffectChainTargets,
            mult: effect.EffectChainAmplitude
        };
    }
}

function summonTotemSlot(rankInfo: RankInfo, effect: SpellEffect, effectNum: number, spellName: string) {
    const totemSpell = spellData.getTotemSpell(effect.SpellID);
    if (!totemSpell) throw new Error("Totem spell not found!");
    const totemEffects = spellData.getSpellEffects(totemSpell);
    const totemSpellCat = spellData.getSpellCategory(totemSpell);
    const totemSpellLevel = spellData.getSpellLevel(totemSpell);

    if (!totemSpellCat) throw new Error("Totem spell category not found!");

    rankInfo.maxLevel = totemSpellLevel.MaxLevel;

    switch(spellName) {
        case "Searing Totem":
            throw new Error("Searing Totem should be handled in spell fixes!");
        case "Magma Totem":
            throw new Error("Magma Totem should be handled in spell fixes!");
        case "Healing Stream Totem":
            applyAuraAreaAura(rankInfo, totemEffects[0], effectNum, spellName);
            break;
        case "Fire Nova Totem":
            directDmg(rankInfo, totemEffects[0], effectNum);
            break;
        default:
            throw new Error("Totem with defined spells is not implemented!");
    }
}

/**
 * Functions to fill effect info
 */
const effectInfoHandler: {[index: number]: (rankInfo: RankInfo, effect: SpellEffect, effectNum: number, spellName: string) => void} = {
    [EFFECT_TYPE.SPELL_EFFECT_HEAL]: (rankInfo, effect, effectNum) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coef: effect.EffectBonusCoefficient,
            coefAP: effect.BonusCoefficientFromAP,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: effect.EffectRealPointsPerLevel,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 0,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };
        fillBaseAndRange(rankInfo.effects[effectNum], effect);

        if (effect.EffectChainTargets > 1 && effect.EffectChainAmplitude < 1)
        {
            rankInfo.effects[effectNum].chainInfo = {
                chains: effect.EffectChainTargets,
                mult: effect.EffectChainAmplitude
            };
        }
    },

    [EFFECT_TYPE.SPELL_EFFECT_APPLY_AURA]: applyAuraAreaAura,
    [EFFECT_TYPE.SPELL_EFFECT_HEALTH_FUNNEL]: applyAuraAreaAura,
    [EFFECT_TYPE.SPELL_EFFECT_PERSISTENT_AREA_AURA]: applyAuraAreaAura,
    [EFFECT_TYPE.SPELL_EFFECT_APPLY_AREA_AURA_PARTY]: applyAuraAreaAura,

    [EFFECT_TYPE.SPELL_EFFECT_SCHOOL_DAMAGE]: directDmg,
    [EFFECT_TYPE.SPELL_EFFECT_HEALTH_LEECH]: directDmg,

    [EFFECT_TYPE.SPELL_EFFECT_SUMMON_TOTEM_SLOT_CLASSIC]: summonTotemSlot,

    [EFFECT_TYPE.SPELL_EFFECT_WEAPON_DAMAGE]: (rankInfo, effect, effectNum, _spellName) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coef: effect.EffectBonusCoefficient,
            coefAP: effect.BonusCoefficientFromAP,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: effect.EffectRealPointsPerLevel,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 1,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };
        fillBaseAndRange(rankInfo.effects[effectNum], effect);
    },

    [EFFECT_TYPE.SPELL_EFFECT_NORMALIZED_WEAPON_DMG]: (rankInfo, effect, effectNum, _spellName) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coef: effect.EffectBonusCoefficient,
            coefAP: effect.BonusCoefficientFromAP,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: effect.EffectRealPointsPerLevel,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 1,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };
        fillBaseAndRange(rankInfo.effects[effectNum], effect);
    },

    [EFFECT_TYPE.SPELL_EFFECT_WEAPON_PERCENT_DAMAGE]: (rankInfo, effect, effectNum, spellName) => {
        const weaponCoef = getEffectBase(effect) / 100;

        if (effectNum > 0) {
            if (rankInfo.effects[0].effectType != EFFECT_TYPE.SPELL_EFFECT_WEAPON_DAMAGE
                && rankInfo.effects[0].effectType != EFFECT_TYPE.SPELL_EFFECT_NORMALIZED_WEAPON_DMG) {
                throw new Error("E1/2 is SPELL_EFFECT_WEAPON_PERCENT_DAMAGE but E0 isn't SPELL_EFFECT_WEAPON_DAMAGE!");
            }
            rankInfo.effects[0].weaponCoef = weaponCoef;
            return;
        }

        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coefAP: effect.BonusCoefficientFromAP,
            coef: effect.EffectBonusCoefficient,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: effect.EffectRealPointsPerLevel,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: weaponCoef,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };

        // SoC "fix"
        if (spellName == "Seal of Command") {
            rankInfo.effects[effectNum].effectType = EFFECT_TYPE.SPELL_EFFECT_APPLY_AURA;
            rankInfo.effects[effectNum].auraType = AURA_TYPE.SPELL_AURA_DUMMY;
        }
    },

    [EFFECT_TYPE.SPELL_EFFECT_ATTACK]: (rankInfo, effect, effectNum, _spellName) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coef: 0,
            coefAP: 0,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: 0,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 0,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };
    },

    [EFFECT_TYPE.SPELL_EFFECT_TRIGGER_SPELL]: (rankInfo, effect, effectNum, _spellName) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coef: 0,
            coefAP: 0,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: 0,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 0,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: effect.EffectTriggerSpell,
        };
    },

    [EFFECT_TYPE.SPELL_EFFECT_DUMMY]: handleDummyEffect,

    [EFFECT_TYPE.SPELL_EFFECT_ENERGIZE]: (rankInfo, effect, effectNum, _spellName) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coefAP: effect.BonusCoefficientFromAP,
            coef: effect.EffectBonusCoefficient,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: effect.EffectRealPointsPerLevel,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 0,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };
        fillBaseAndRange(rankInfo.effects[effectNum], effect);
    },

    [EFFECT_TYPE.SPELL_EFFECT_ENERGIZE_PCT]: (rankInfo, effect, effectNum, _spellName) => {
        rankInfo.effects[effectNum] = {
            effectType: effect.Effect,
            coefAP: effect.BonusCoefficientFromAP,
            coef: effect.EffectBonusCoefficient,
            valueBase: 0,
            valueRange: 0,
            valuePerLevel: effect.EffectRealPointsPerLevel,
            forceScaleWithHeal: false,
            period: 0,
            weaponCoef: 0,
            mechanic: effect.EffectMechanic,
            perResource: effect.EffectPointsPerResource,
            triggeredSpell: 0,
        };
        fillBaseAndRange(rankInfo.effects[effectNum], effect);
    },
}

function schoolMaskToLegacyEnum(mask: number)
{
    let school = SCHOOL_MASK_TO_ENUM[SCHOOL_MASK.ARCANE];
    while (school > 0)
    {
        if (mask & 1 << (school - 1)) return school;
        school--;
    }
    throw new Error(`No valid school in mask ${mask}!`);
}

/**
 * Build the rank info of one spell. Throws when the data is incomplete or not handled.
 */
function buildRankInfo(spellId: number, effects: SpellEffect[]): RankInfo
{
    const spellMisc: SpellMisc = spellData.getSpellMisc(spellId);
    const spellName: string = spellData.getSpellName(spellId).Name_lang;
    const spellcd: SpellCooldown = spellData.getSpellCooldown(spellId);
    const spellCosts: SpellPower[] = spellData.getSpellPowerCosts(spellId);
    const spellEquippedItems: SpellEquippedItems | undefined = spellData.getSpellEquipeedItems(spellId);
    const spellAuraOptions: SpellAuraOptions | undefined = spellData.getSpellAuraOptions(spellId);
    const nameWithRank = spellData.getSpellNameWithRank(spellId);

    let spellLevel: SpellLevel | undefined = spellData.getSpellLevel(spellId, true);
    if (!spellLevel)
    {
        report(`${nameWithRank} [${spellId}]: no SpellLevels entry, using level 0 (no per-level scaling)`);
        spellLevel = SpellData.emptySpellLevel(spellId);
    }

    let spellcat: SpellCategory | undefined = spellData.getSpellCategory(spellId);
    if (!spellcat)
    {
        report(`${nameWithRank} [${spellId}]: no SpellCategories entry, defense type set to none`);
        spellcat = { DefenseType: DEFENSE_TYPE.NONE, DifficultyID: 0, Mechanic: 0 };
    }

    let dur = (spellMisc.DurationIndex) ? spellData.getSpellDuration(spellMisc.DurationIndex).Duration / 1000 : 0;
    if (dur < 1 ) dur = 0;

    const rankInfo: RankInfo = {
        school: schoolMaskToLegacyEnum(spellMisc.SchoolMask),
        schoolMask: spellMisc.SchoolMask,
        isChannel: ((spellMisc["Attributes_1"] & SPELL_ATTR1.SPELL_ATTR_EX_CHANNELED_ANY) > 0),
        isBinary: false,
        gcd: spellcd.StartRecoveryTime / 1000,
        defenseType: spellcat.DefenseType,
        cantDogeParryBlock: ((spellMisc["Attributes_0"] & SPELL_ATTR0.SPELL_ATTR_IMPOSSIBLE_DODGE_PARRY_BLOCK) > 0),
        equippedWeaponMask: (spellEquippedItems && spellEquippedItems.EquippedItemClass === ItemClass.ITEM_CLASS_WEAPON) ? spellEquippedItems.EquippedItemSubclass : 0,
        noCrit: (spellMisc["Attributes_2"] & SPELL_ATTR2.SPELL_ATTR_EX2_CANT_CRIT) === SPELL_ATTR2.SPELL_ATTR_EX2_CANT_CRIT,
        forceHeal: false,
        // Charges of an aura the spell applies (Lightning Shield's orbs). A spell whose aura is not kept has none
        // that count: a bomb's 2 belong to its stun, which damage breaks, and it hits once.
        charges: (spellAuraOptions && spellAuraOptions.ProcCharges > 0 && effects.some(e => AURA_APPLYING_EFFECTS.has(e.Effect)))
            ? spellAuraOptions.ProcCharges : 0,
        spellnamecomment: nameWithRank,
        spellLevel: spellLevel.SpellLevel,
        maxLevel: spellLevel.MaxLevel,
        duration: dur,
        baseCost: 0,
        baseCostPct: 0,
        usePeriodicHaste: (spellMisc["Attributes_5"] & SPELL_ATTR5.SPELL_ATTR_SPELL_HASTE_AFFECTS_PERIODIC) === SPELL_ATTR5.SPELL_ATTR_SPELL_HASTE_AFFECTS_PERIODIC,
        extraTickAtApplication: (spellMisc["Attributes_5"] & SPELL_ATTR5.EXTRA_INITIAL_PERIOD) > 0,
        onNextAttack: (spellMisc["Attributes_0"] & SPELL_ATTR0.SPELL_ATTR_ON_NEXT_SWING_NO_DAMAGE) > 0,
        isOffhandAttack: (spellMisc["Attributes_3"] & SPELL_ATTR3.SPELL_ATTR_EX3_REQUIRES_OFFHAND_WEAPON) > 0,
        useScalingFormula: spellLevelScaling.getVariableKeyForSpell(spellId),
        effects: []
    };

    for (const cinfo of spellCosts) {
        if (cinfo.PowerType == PowerType.MANA || cinfo.PowerType == PowerType.RAGE || cinfo.PowerType == PowerType.ENERGY) {
            rankInfo.baseCost = cinfo.ManaCost;
            rankInfo.baseCostPct = cinfo.PowerCostPct;
            break;
        }
    }

    // Handle effects
    for (let i = 0; i < effects.length; i++) {
        const handler = effectInfoHandler[effects[i].Effect];
        if (!handler) throw new Error(`No handler for effect type ${effects[i].Effect} (effect index ${effects[i].EffectIndex})`);
        handler(rankInfo, effects[i], i, spellName);

        // Make sure maxlevel is defined for spells with level scaling
        if (rankInfo.effects[i]
            && rankInfo.effects[i].valuePerLevel != 0
            && rankInfo.maxLevel == 0) report(`${rankInfo.spellnamecomment} [${spellId}]: effect ${i} has per-level scaling but the spell's max level is 0`);
    }

    // Fix empty 2nd effect slot due to stupid SPELL_EFFECT_WEAPON_PERCENT_DAMAGE implementation...
    if (rankInfo.effects.length == 3 && !rankInfo.effects[1])
    {
        rankInfo.effects.splice(1, 1);
    }

    // "This spell gains additional Spell Damage equal to $s2% of your maximum Mana." (Arcane Wrath): the
    // percentage is a dummy effect next to the damage effect.
    const manaScaling = spellData.getSpell(spellId, true)?.Description_lang.match(/Spell Damage equal to \$s(\d)% of your maximum Mana/i);
    if (manaScaling && rankInfo.effects[0])
    {
        const pctEffect = spellData.getSpellEffects(spellId, true)?.find(e => e.EffectIndex === parseInt(manaScaling[1]) - 1);
        const pct = pctEffect ? getEffectBase(pctEffect) : 0;
        if (pct > 0) rankInfo.effects[0].spellPowerPctOfMana = pct;
        else report(`${nameWithRank} [${spellId}]: tooltip names effect ${manaScaling[1]} as a percentage of maximum mana, but it has no value`);
    }

    // "Deals $s2% increased damage to Frozen targets." (Ice Lance): another dummy effect.
    const frozenBonus = spellData.getSpell(spellId, true)?.Description_lang.match(/\$s(\d)% increased damage to Frozen targets/i);
    if (frozenBonus)
    {
        const pctEffect = spellData.getSpellEffects(spellId, true)?.find(e => e.EffectIndex === parseInt(frozenBonus[1]) - 1);
        const pct = pctEffect ? getEffectBase(pctEffect) : 0;
        if (pct > 0) rankInfo.frozenDamagePct = pct;
        else report(`${nameWithRank} [${spellId}]: tooltip names effect ${frozenBonus[1]} as the bonus against frozen targets, but it has no value`);
    }

    const description = spellData.getSpell(spellId, true)?.Description_lang ?? "";
    /** The rank info effect made from the spell effect a tooltip calls $s<n>. */
    const effectForToken = (n: number) => rankInfo.effects[effects.findIndex(e => e.EffectIndex === n - 1)];
    const baseOfToken = (n: number) =>
    {
        const effect = spellData.getSpellEffects(spellId, true)?.find(e => e.EffectIndex === n - 1);
        return effect ? getEffectBase(effect) : 0;
    };

    // "grants you an absorb shield equal to $s1% of your maximum health" (Templar's Bulwark).
    const healthShield = description.match(/absorb shield equal to \$s(\d)% of your maximum health/i);
    if (healthShield)
    {
        const effect = effectForToken(parseInt(healthShield[1]));
        if (effect) effect.pctOfMaxHealth = true;
        else report(`${nameWithRank} [${spellId}]: tooltip names effect ${healthShield[1]} as a percentage of maximum health, but it is not generated`);
    }

    // "causing Holy damage to each equal to $s3 times the damage per second of your main hand weapon" (Hammer of
    // the Righteous): the multiplier is a dummy effect next to the damage effect.
    const weaponDps = description.match(/equal to \$s(\d) times the damage per second of your main hand weapon/i);
    if (weaponDps && rankInfo.effects[0])
    {
        const mult = baseOfToken(parseInt(weaponDps[1]));
        if (mult > 0) rankInfo.effects[0].weaponDpsMult = mult;
        else report(`${nameWithRank} [${spellId}]: tooltip names effect ${weaponDps[1]} as a multiple of weapon damage per second, but it has no value`);
    }

    // "has $s2% chance to crit against Demons and Undead" (the Exorcism ranks the Exorcist passive casts).
    const versusCrit = description.match(/\$s(\d)% (?:increased )?(?:chance to crit|critical strike chance) against (\w+) and (\w+)/i);
    if (versusCrit)
    {
        const CREATURE_TYPES: { [name: string]: number } = { Beasts: 1, Dragonkin: 2, Demons: 3, Elementals: 4, Giants: 5, Undead: 6, Humanoids: 7 };
        const pct = baseOfToken(parseInt(versusCrit[1]));
        const types = [CREATURE_TYPES[versusCrit[2]], CREATURE_TYPES[versusCrit[3]]];
        if (pct > 0 && types[0] && types[1]) rankInfo.versusCritChance = { [types[0]]: pct, [types[1]]: pct };
        else report(`${nameWithRank} [${spellId}]: critical strike chance against "${versusCrit[2]} and ${versusCrit[3]}" not understood, not applied`);
    }

    // "Deals $s1 Fire damage to your target and an additional $m2% damage if the target is afflicted by Immolate."
    // (Incinerate): the percentage is a dummy effect.
    const immolateBonus = description.match(/additional \$m(\d)% damage if the target is afflicted by Immolate/i);
    if (immolateBonus)
    {
        const pct = baseOfToken(parseInt(immolateBonus[1]));
        if (pct > 0) rankInfo.immolateDamagePct = pct;
        else report(`${nameWithRank} [${spellId}]: tooltip names effect ${immolateBonus[1]} as the bonus against targets with Immolate, but it has no value`);
    }

    // "to gain ${$o2+$SPI} Mana" (Dark Sacrifice): the periodic mana gain's total, plus the caster's Spirit.
    // "Converts ${($m1+$SPI*1)*(1+$18182m1/100)} Health into ... Mana" (Life Tap): the same on a single gain.
    const plusSpirit = description.match(/\$\{\$o(\d)\+\$SPI\} Mana/) ?? description.match(/\(\$m(\d)\+\$SPI\*1\)/);
    if (plusSpirit)
    {
        const effect = effectForToken(parseInt(plusSpirit[1]));
        if (effect) effect.totalPlusSpirit = true;
        else report(`${nameWithRank} [${spellId}]: tooltip adds Spirit to effect ${plusSpirit[1]}, but it is not generated`);
    }

    // Judgement of Command: stored with the damage against a target that is not stunned (spellDataFixes.ts).
    if (stunnedDamagePct.has(spellId)) rankInfo.stunnedDamagePct = stunnedDamagePct.get(spellId);

    for (const effect of rankInfo.effects)
    {
        if (!effect) throw new Error("Effect list has a hole!");
        // Physical abilities (Claw, Maul, Swipe, Ferocious Bite) carry the table's default coefficient of 1; they
        // do not scale with spell power. No physical spell has another value.
        if (spellMisc.SchoolMask === SCHOOL_MASK.PHYSICAL) effect.coef = 0;
        if (effect.effectType === EFFECT_TYPE.SPELL_EFFECT_WEAPON_DAMAGE
            && effect.weaponCoef === 0) throw new Error("Effect is SPELL_EFFECT_WEAPON_DAMAGE but no weapon coef is defined!");
    }

    return rankInfo;
}

/**
 * Build spell info data for class
 * @param pclass
 */
function buildSpellInfo(pclass: string) {
    console.log("Building spell data for class " + pclass);
    reportSection(`Spell data: ${pclass}`);
    const list = classSpellLists.getListForClass(pclass);
    let classInfo: ClassInfo = {
        rankInfo: {},
    };

    for (const [spellId, spellEffects] of list) {
        try
        {
            classInfo.rankInfo[spellId] = buildRankInfo(spellId, spellEffects);
        }
        catch (error)
        {
            const msg = error instanceof Error ? error.message : String(error);
            report(`${spellData.getSpellNameWithRank(spellId)} [${spellId}] skipped: ${msg}`);
        }
    }

    console.log(`${pclass}: ${Object.keys(classInfo.rankInfo).length} spells written`);

    return classInfo;
}

/**
 * Lua for one spell's rank info: a `[id] = { ... },` block, tab indented one level.
 */
function rankInfoToLua(sid: string | number, ri: RankInfo): string {
    let str = "";
    str += `\t[${sid}] = { -- ${ri.spellnamecomment}\n`;
    str += `\t\tspellLevel = ${ri.spellLevel},\n`;
    str += `\t\tmaxLevel = ${ri.maxLevel},\n`;
    if (ri.duration) str += `\t\tduration = ${ri.duration},\n`;
    if (ri.baseCost > 0) str += `\t\tbaseCost = ${ri.baseCost},\n`;
    if (ri.baseCostPct > 0) str += `\t\tbaseCostPct = ${ri.baseCostPct},\n`;
    str += `\t\tschool = ${ri.school},\n`;
    str += `\t\tschoolMask = ${ri.schoolMask},\n`;
    if (ri.isChannel) str += `\t\tisChannel = true,\n`;
    if (ri.isBinary) str += `\t\tisBinary = true,\n`;
    if (ri.gcd != 1.5) str += `\t\tGCD = ${ri.gcd},\n`;
    str += `\t\tdefType = ${ri.defenseType},\n`;
    if (ri.cantDogeParryBlock) str += `\t\tcantDogeParryBlock = true,\n`;
    if (ri.equippedWeaponMask != 0) str += `\t\tequippedWeaponMask = ${ri.equippedWeaponMask},\n`;
    if (ri.noCrit) str += `\t\tnoCrit = ${ri.noCrit},\n`;
    if (ri.forceHeal) str += `\t\tforceHeal = ${ri.forceHeal},\n`;
    if (ri.charges != 0) str += `\t\tcharges = ${ri.charges},\n`;
    if (ri.usePeriodicHaste) str += `\t\tusePeriodicHaste = true,\n`;
    if (ri.extraTickAtApplication) str += `\t\textraTickAtApplication = true,\n`;
    if (ri.onNextAttack) str += `\t\tonNextSwing = true,\n`;
    if (ri.isOffhandAttack) str += `\t\tisOffhandAttack = true,\n`;
    if (ri.useScalingFormula) str += `\t\tuseScalingFormula = { id = ${ri.useScalingFormula.id}, label = "${ri.useScalingFormula.label}" },\n`;
    if (ri.frozenDamagePct) str += `\t\tfrozenDamagePct = ${ri.frozenDamagePct},\n`;
    if (ri.stunnedDamagePct) str += `\t\tstunnedDamagePct = ${ri.stunnedDamagePct},\n`;
    if (ri.immolateDamagePct) str += `\t\timmolateDamagePct = ${ri.immolateDamagePct},\n`;
    if (ri.versusCritChance)
    {
        str += `\t\tversusCritChance = { ${Object.keys(ri.versusCritChance).map(type => `[${type}] = ${ri.versusCritChance![Number(type)]}`).join(", ")} },\n`;
    }

    str += `\t\teffects = {\n`;

    for (let i = 0; i < ri.effects.length; i++) {
        let eff = ri.effects[i];
        str += `\t\t\t[${i + 1}] = {\n`;
        str += `\t\t\t\teffectType = ${eff.effectType},\n`;
        if (eff.auraType) str += `\t\t\t\tauraType = ${eff.auraType},\n`;
        if (eff.forceScaleWithHeal) str += `\t\t\t\tforceScaleWithHeal = true,\n`;
        if (eff.period > 0) str += `\t\t\t\ttickPeriod = ${eff.period},\n`;
        if (eff.weaponCoef) str += `\t\t\t\tweaponCoef = ${eff.weaponCoef},\n`;
        str += `\t\t\t\tvalueBase = ${eff.valueBase},\n`;
        str += `\t\t\t\tvalueRange = ${eff.valueRange},\n`;
        if (eff.valuePerLevel) str += `\t\t\t\tvaluePerLevel = ${eff.valuePerLevel},\n`;
        if (eff.perResource) str += `\t\t\t\tperResouce = ${eff.perResource},\n`;
        if (eff.triggeredSpell) str += `\t\t\t\ttriggeredSpell = ${eff.triggeredSpell},\n`;
        if (eff.procSpell) str += `\t\t\t\tprocSpell = ${eff.procSpell},\n`;
        str += `\t\t\t\tcoef = ${eff.coef},\n`;
        str += `\t\t\t\tcoefAP = ${eff.coefAP},\n`;
        if (eff.chainInfo)
        {
            str += `\t\t\t\tchains = ${eff.chainInfo.chains},\n`;
            str += `\t\t\t\tchainMult = ${eff.chainInfo.mult},\n`;
        }
        if (eff.spellPowerPctOfMana) str += `\t\t\t\tspellPowerPctOfMana = ${eff.spellPowerPctOfMana},\n`;
        if (eff.manaPerDamage) str += `\t\t\t\tmanaPerDamage = ${eff.manaPerDamage},\n`;
        if (eff.pctOfMaxHealth) str += `\t\t\t\tpctOfMaxHealth = true,\n`;
        if (eff.weaponDpsMult) str += `\t\t\t\tweaponDpsMult = ${eff.weaponDpsMult},\n`;
        if (eff.totalPlusSpirit) str += `\t\t\t\ttotalPlusSpirit = true,\n`;
        if (eff.auraStacks) str += `\t\t\t\tauraStacks = ${eff.auraStacks},\n`;
        if (USEFUL_SPELL_MECHANICS[eff.mechanic]) str += `\t\t\t\tmechanic = ${eff.mechanic},\n`;
        str += `\t\t\t},\n`;
    }

    str += `\t\t}\n`;
    str += `\t},\n`;
    return str;
}

/**
 * Create lua file with data for class
 * @param pclass
 */
function createLua(pclass: string) {
    console.log("Creating Lua for " + pclass);
    let str = createFileHead(pclass);
    let classInfo = buildSpellInfo(pclass);

    str += "---@type SpellInfoTable\n_addon.spellInfo = {\n";
    for (let sid in classInfo.rankInfo) {
        str += rankInfoToLua(sid, classInfo.rankInfo[sid]);
    }
    str += "};\n\n";

    if (pclass == "paladin") {
        for (const [sealId, remapId] of classSpellLists.getJudgementRemap()) {
            str += `_addon.aurasPlayer[${sealId}] = { -- ${spellData.getSpellNameWithRank(sealId)}\n`;
            str += "\t{\n";
            str += "\t\ttype = _addon.CONST.EFFECT_TYPE.JUDGEMENT_SPELL,\n";
            str += `\t\tvalue = ${remapId}\n`;
            str += "\t}\n";
            str += "};\n\n";
        }
    }

    // @ts-ignore
    const classSetNum: number = SpellClassSet[pclass.toUpperCase()];
    const classSpellSet = classSpellSets.getClassSets(classSetNum);

    str += "---@type SpellClassSet\n_addon.spellClassSet = {\n";
    for (let i = 0; i < 4; i++) {
        let sset = classSpellSet[i];
        str += `\t[${i + 1}] = {\n`;

        for (let bit in sset) {
            let setEntry = sset[bit];
            // Lua 1 << 31 is 2147483648 and not -2147483648
            str += `\t\t[${Math.abs(parseInt(bit))}] = {\n`;

            for (let spellId in setEntry) {
                const spellIdNum = parseInt(spellId);
                str += `\t\t\t${spellId}, -- ${spellData.getSpellNameWithRank(spellIdNum)}\n`;
            }

            str += `\t\t},\n`;
        }

        str += `\t},\n`;
    }
    str += "};\n\n";

    str = str.replace(/\t/gm, "    ");

    fs.writeFileSync(cfg.outputDir + "classes/" + pclass + "_spell.lua", str);
}

/**
 * Create lua files for item effect and set data
 */
async function createItemLua() {
    reportSection("Item sets");
    const isc = new ItemSetCreator(spellData, classSpellLists, classSpellSets);
    const setLua = await isc.getItemSetLua();
    fs.writeFileSync(cfg.outputDir + "itemSetData.lua", setLua.GENERAL);
    for (const classname in setLua)
    {
        if (classname == "GENERAL" || !shouldDoClass(classname)) continue;
        fs.writeFileSync(cfg.outputDir + "classes/" + classname + "_itemSetData.lua", setLua[classname as keyof typeof setLua]);
    }

    reportSection("Item effects");
    const iec = new ItemEffectsCreator(spellData, classSpellLists, classSpellSets);
    const itemLua = await iec.getItemEffectLua();
    fs.writeFileSync(cfg.outputDir + "itemEffects.lua", itemLua.GENERAL);
    for (const classname in itemLua)
    {
        if (classname == "GENERAL" || !shouldDoClass(classname)) continue;
        fs.writeFileSync(cfg.outputDir + "classes/" + classname + "_itemEffects.lua", itemLua[classname as keyof typeof itemLua]);
    }
}

async function main()
{
    for (let i = 0; i < DO_CLASSES.length; i++) {
        createLua(DO_CLASSES[i]);

        const ctlua = talentCreator.buildTalentLua(DO_CLASSES[i]);
        fs.writeFileSync(cfg.outputDir + "classes/" + DO_CLASSES[i] + "_talents.lua", ctlua);
    }

    // Level scaling variable sets, written into system/variableScaling.lua below its magic line
    {
        const pathToLua = path.join(cfg.outputDir, "../../system/variableScaling.lua");
        const origcontent = fs.readFileSync(pathToLua, "utf-8");
        let magicStart = origcontent.indexOf("-- MAGIC LINE WEEEEEEEEEEEEEEEEEEEE");
        if (magicStart === -1) throw new Error("Magic failed.");
        magicStart = origcontent.indexOf("\n", magicStart);
        if (magicStart === -1) throw new Error("Magic failed #2.");
        let newContent = origcontent.substring(0, magicStart + 1);
        newContent += "\n" + spellLevelScaling.getVarSetsLua("spellScalingVariables");
        fs.writeFileSync(pathToLua, newContent);
    }

    await createItemLua();

    reportSection("Player auras");
    fs.writeFileSync(cfg.outputDir + "auras.lua", playerAuras.getAuraLua());
    reportSection("Target auras");
    fs.writeFileSync(cfg.outputDir + "aurasTarget.lua", targetAuras.getAuraLua());
    reportSection("Item use spells");
    const itemSpells = new ItemSpells(spellData, buildRankInfo, rankInfoToLua);
    fs.writeFileSync(cfg.outputDir + "itemSpells.lua", itemSpells.getLua());

    writeReport();
    console.log("Done.");
}

main().catch(error =>
{
    console.error(error);
    process.exit(1);
});
