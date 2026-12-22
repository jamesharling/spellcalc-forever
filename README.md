# SpellCalc Forever

A World of Warcraft: Forever port of [SpellCalc](https://github.com/coolmodi/SpellCalc) by coolmodi.
It shows calculated numbers for your spells in tooltips and on action bars: damage and healing with your
current spell power, crit and hit chance, average resisted damage, DPS/HPS, damage or healing per mana and
"done until out of mana", taking your talents, buffs, debuffs on the target and equipped items into account.

This is NOT a combat simulation tool. Values are for the current stats and buffs of your character and
target. Not all effects in the game are implemented, numbers won't be correct in all situations.

**Status: pre-release, not yet tested in-game.** The addon API port to the Forever client is done and the
spell, talent, item and aura tables under `data/forever` are generated from the Forever client database
(build 1.60.1.70532, the last beta build before launch; see *Regenerating data*). Warrior, hunter and rogue
are not supported, same as upstream.

## Installing

Copy or clone this repository into the Forever client's `Interface\AddOns` folder as `SpellCalc_Forever`
(the folder name must match `SpellCalc_Forever.toc`), for example
`World of Warcraft\_forever_\Interface\AddOns\SpellCalc_Forever`. For development, a directory junction
from that path to your clone works too. `/sc` or `/spellcalc` opens the options.

## What the Forever port changed

Forever runs on the Mainline (retail-style) client with Midnight's combat restrictions, so this fork differs
from upstream SpellCalc in more than the TOC:

- **Forever only.** The Wrath and Season of Discovery code paths, data sets and rune handling were removed.
  Classic-era combat rules are assumed everywhere (flat hit percentages, spirit-only mana regen, no haste on
  the GCD, classic glancing/armor formulas).
- **Removed APIs.** `GetSpellInfo`, `GetSpellPowerCost`, `GetSpellSubtext`, `GetItemInfo` and the spellbook
  lookups go through thin wrappers in `compat.lua` (`_addon.api.*`) over `C_Spell`, `C_Item` and `C_SpellBook`.
- **Tooltips** hook `TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Spell, ...)` instead of
  the removed `OnTooltipSetSpell` script.
- **Macros.** A macro button's tooltip is of type `Macro`, not `Spell`, so a second hook resolves the macro's
  current spell: from the button's action, or from `GetMacroSpell` anywhere else. `GetActionInfo` reports a
  macro's current spell itself (`"macro", spellId, "spell"`), not the macro index, and fires
  `ACTIONBAR_SLOT_CHANGED` (slot 0 for every slot) when macro conditions switch the spell.
- **Player buffs** are scanned with `C_UnitAuras.GetAuraDataByIndex` instead of `UnitAura`, only while aura
  data is readable (see *Combat restrictions*).
- **Target auras are assumed, not scanned.** Aura data is secret in combat, and debuffs on a target almost
  only exist in combat, so the addon doesn't read the target's auras. Settings > Target Auras lists the
  class debuffs and heal-target buffs the calculator models (Curse of the Elements, Sunder Armor, Faerie
  Fire, Judgement of the Crusader, Mortal Strike, Amplify Magic, ...). The ones you pick apply to every
  target. Debuffs that only boost their caster's own damage (Shadow Weaving, Improved Scorch, Stormstrike,
  Winter's Chill, Improved Shadow Bolt) are only offered to that class, and a spell the client doesn't know
  (removed from Forever) is not offered at all. The settings are shared by every character of the account, so
  such a debuff left selected by another class is not applied either. The other debuffs are offered to every
  class, whether or not they change one of its spells: Judgement of the Crusader only adds spell power to Holy
  damage, so it changes nothing for a druid, mage, shaman or warlock. Some entries stand for a state of the
  target instead of one debuff: "Frozen target" and "Your Fire effects on the target" (see *Mage* below),
  "Stunned or incapacitated target" and "One of the first enemies in your Consecration" (see *Paladin*),
  "Your Holy Fire or Shadow Word: Pain on the target" and "Target at or below 20% health" (see *Priest*),
  "Your Corruption, Siphon Life and Bane of Agony on the target" and "Target below 35% health" (see *Warlock*).
- **Fixed assumptions instead of live state** where the live value is only readable when it doesn't matter:
  the mana pool always starts full (current mana is secret in combat), finishing moves use an assumed
  combo point count (Settings > Target), and the table of raid boss resistances by NPC ID is gone (unit
  identity is secret inside instances, where those bosses are). Target level and creature type are still read
  when available, and the default level difference applies otherwise.
- **Weapon damage and speed** come from `C_TooltipInfo.GetItemByID` instead of scanning a hidden tooltip.
- **Action bar text** sits on its own overlay frame above the button's cooldown swipe (text drawn on the
  button itself is hidden by the swipe), and Settings > Actionbar adds an anchor point with x/y pixel
  offsets, thick outline styles and a drop shadow. The old "percent of button height" position migrates to
  the bottom anchor with a matching offset. The stock action bars 6–8 (slots 145–180) get values too, and so
  do ElvUI's bars 13–15, which use the same slots.
- **Talents** are read from the trait system (`C_SpecializationInfo` / `C_ClassTalents` + `C_Traits`), which is how
  Forever stores its classic-style trees. Talent data is keyed by the rank-1 spell ID of each talent
  (`spellId` in `data/forever/classes/*_talents.lua`) instead of tree/tier/column.
- **Weapon skill** is resolved from the equipped weapon's skill line via `C_SkillInfo.GetSkillLineInfoByID`,
  mirroring Forever's own character sheet, because `UnitAttackBothHands` no longer exists.
- **Combat restrictions.** Aura data and player stats become secret values in combat, and can under the
  other addon restrictions (encounters, Mythic+ runs, PvP matches, restricted maps), even out of combat. The
  aura API then raises an error rather than returning secrets. What each restriction hides is not
  documented, and one can last a whole raid, so a reported restriction
  (`C_RestrictedActions.IsAddOnRestrictionActive`) is no reason to skip a read: `system/combat.lua` has
  every read tried when its event fires, with errors caught, and only what comes back secret or is refused
  keeps its last value instead of turning into 0. Auras are not asked for while
  `C_Secrets.ShouldAurasBeSecret()` is true. Everything that was skipped is read again on
  `PLAYER_REGEN_ENABLED`, on `ADDON_RESTRICTION_STATE_CHANGED` when a restriction lifts, and every 5
  seconds out of combat. Tooltips and action-bar numbers show the last state that could be read.
  After a UI reload or a login where the game hides stats, talents or buffs there is no such state: the
  numbers are calculated without them until the read works, and the tooltip says in red what is not counted.
  (The addon used to skip every read while any restriction was reported. A UI reload inside a raid then left
  it without spell power and talents until the restriction lifted: Renew rank 9 showed its base value, 670.)
  `/sc secrets` prints what the game hides at the moment.
  Target identity that comes back secret (inside instances, and in combat) is treated as unknown: no class or
  creature type, and the default level difference instead of the target's level. A target that came back
  secret in combat is read again when combat ends.
- **Low ranks get less from spell power.** Forever's spell data carries the full coefficient on every rank
  (Classic's cut for spells learned below level 20 is gone; Renew rank 1 has 20% per tick where Classic Era's
  data had 11%), and the client cuts the bonus of a rank you have outleveled instead. The addon uses Wrath's
  rule with ten more levels of grace and a floor: a rank keeps (32 + its max level − your level) / 20 of its
  spell power bonus, never more than all of it and never less than 10%. The max level is the one in the spell
  data, usually 5 above the level the rank is learned at, so a rank keeps everything for 17 levels and then
  loses 5% per level. Blizzard has published no numbers; this is fitted to tooltip measurements from the
  beta at levels 18 to 30 ([foreverchanges.pro](https://foreverchanges.pro/downranking)), which give the same
  slope keyed to the level a rank is learned at. Keyed to the max level instead, the rule also matches the two
  ranks that measured 5 points lower (Healing Touch and Holy Light rank 1, whose max level is only 4 above
  their level). On a priest in the high 50s with 653 healing power, a Renew rank 1 that the addon showed as
  838 read 133 in the game's tooltip, which is the 10% floor. Only the spell power part is cut, not attack
  power, and the tooltip's Bonus line gets a "Low rank" line below it with the share. The seals are not cut.
- **Percentage spell modifiers multiply.** Several talents, buffs or set bonuses that raise the same thing on
  the same spell by a percentage (damage or healing, periodic effects, effect values, critical damage, the
  spell power coefficient, chain jumps) multiply with each other, as in the modern client; upstream summed
  them, which is Classic's rule. Measured on that priest: Spiritual Healing 10%, Improved Renew 5% and Twin
  Disciplines 5% make Renew rank 9 read 1604 in the game, (670 + 653) × 1.10 × 1.05 × 1.05, where the sum
  (20%) gives 1588. The game's tooltip rounds down; the addon rounds to the nearest number, so it can show 1
  more. Flat modifiers still add, and so do the bonuses that are not spell modifiers (healing done, damage
  against a creature type, debuffs on the target).
- **Items that heal, restore mana or deal damage** (potions, healthstones, bandages, drinks, explosives,
  trinkets such as Blessed Prayer Beads) get values too: `data/forever/itemSpells.lua` holds their use spells
  and an item -> spell map, item
  actions on the bars resolve to that spell, and Item tooltips show the same lines as a spell tooltip. One effect
  per use spell is calculated (a heal before a mana restore before damage); per-second values of off-GCD items
  are per 1.5 s. Drinks are shown per 2-second regen tick.
- **Paladin seals** follow Forever's tooltips, per swing; Seal of Righteousness and Seal of Fury without crits.
  Seal of Righteousness deals the rank's base points / 100 × the weapon's own speed × 0.85 with a one-hander
  (× 1.2 with a two-hander), plus 7.65% (12%) of spell power. Upstream used Wrath's formula, which has no base
  damage and showed 0 without spell power. Seal of Fury, Forever's tanking seal, deals its proc's base damage
  plus 8.2% of spell power on every swing, whatever the weapon, and Judgement with it up is Judgement of Fury.
  Seal of Command adds its proc's 29% spell power bonus to 70% of a weapon hit and shows its critical strike
  range and chance. Improved Seals applies to the Seal of Righteousness and Seal of Fury procs, which deal the
  damage.
- **Druid.** Feral abilities don't add spell power: the client data carries a default coefficient of 1 on
  every physical ability, which the generator drops. Ferocious Bite gets 3% of attack power per combo point and
  Rip 1% per tick, as in Classic Era. Lacerate's bleed ignores armor, and its weapon damage (20% per
  application already on the target) is shown for a full stack of 5, like the "Sustained 5 Stacks" numbers.
  Swiftmend heals for every tick of the highest Rejuvenation or Regrowth you know; the tooltip shows both.
  Your healing bonuses apply to Swiftmend again on top of those in the ticks (Gift of Nature counts twice), the
  target's percentage healing taken (Mortal Strike) once. Its flat healing taken (Amplify Magic, Dampen Magic,
  Wound Poison) goes through a heal's spell power coefficient, and Swiftmend has none in the data, so it adds
  nothing. Frenzied Regeneration is not calculated, its heal depends on the rage spent.
  Ferocious Bite is shown at its energy cost: the damage it converts from extra energy is not calculated.
- **Mage.** Arcane Wrath gains 5% of maximum mana as spell power. Frost Ward absorbs 10% of Frost spell power
  on top of its base, like Ice Barrier, and Frost Warding adds 10% per rank to both. Mana Shield drains 2 mana
  per point absorbed (the value in the data; the calculator used 1.5), less with Arcane Shielding. Mage Armor
  keeps 50% of the mana regeneration while casting. Winter's Chill adds 7% of spell power per application to
  Cone of Cold besides the 20% damage. Three bonuses depend on the target and are assumed in Settings > Target
  Auras: "Frozen target" makes Ice Lance deal 300% more damage and adds Shatter's critical strike chance to
  every spell; "Your Fire effects on the target" (0–4) gives Fire spells the Fire Power talent's bonus per
  effect. Fingers of Frost procs are not tracked; select "Frozen target" to see those numbers. Ice Lance has no
  spell power coefficient in the client data, so none is added. Missile Barrage's shorter channel is not
  calculated. Frostfire Bolt counts as Fire and Frost: it gets the larger spell power, damage bonus and damage
  taken (Fire Vulnerability, for one) of the two schools, and the lower resistance.
- **Paladin.** Consecration is shown for one of the first 4 enemies that enter it: its tick has a part every
  enemy takes (12 at rank 5, no spell power) and a part only those first enemies take (27 plus 4.2% of spell
  power), added together. Later enemies take the first part only. Templar's Bulwark absorbs your maximum health.
  Hammer of the Righteous deals 3 times the main hand's damage per second (average hit over the current attack
  speed). Light's Vigil shows the heal each party member gets from the Holy Shock that sets it off. Judgement of
  Command shows the half damage it deals to a target that is not stunned. The Exorcist passive replaces every
  rank of Exorcism with a spell that can be cast on any target and always crits Undead and Demons; the addon
  calculates the replacement, also when the client reports the rank that was learned
  (`C_Spell.GetOverrideSpell`). The crit bonus needs a target whose creature type can be read. Talents: Holy
  Power raises critical heals from 150% to 175% at 5/5, Two-Handed Weapon Specialization adds its bonus to Holy
  damage as well while a two-hander is equipped, Boundless Light adds its critical strike chance to Holy
  Shock's heal. Assumed in Settings > Target Auras: "Oath of Light" on the heal target adds 600 / 350 / 600
  (at level 60) to Holy Light, Flash of Light and Holy Shock and switches Boundless Light off;
  "Stunned or incapacitated target" doubles Judgement of Command; "One of the first enemies in your
  Consecration" gives Holy damage the Consecrated Ground bonus (Consecration itself always has it).
  Not calculated: Seal of Light, Judgement of Light and Lay on Hands (their tooltips already give the amount,
  nothing scales), Seal of Fury's absorb shield, the mana returns of Sanctified Judgement and Shield
  Specialization, and the items that raise Judgement of the Crusader's Holy damage (Libram of Fervor,
  Knight-Lieutenant's Lamellar Gauntlets, Marshal's Lamellar Gloves): the assumed "Judgement of the Crusader"
  is the spell's own +161. The Vengeance buff counts 3% per application, the value of 3/3. Swift Judgement
  shows the active seal's judgement like Judgement does, with Judgement's mana cost: that it costs nothing is
  not calculated.
- **Priest.** Every rank of Penance is calculated (upstream's table only knew rank 1): 3 volleys of the heal
  or the damage its tooltip names. Power Word: Shield scales with healing power again (the generated flag for
  it was no longer read). Contingency Plan shows the periodic heal and the absorb it sets off, and Dark
  Sacrifice the mana it gives, Spirit included. Divine Aegis adds its share of a critical heal to the average
  (the cap per level is not modelled). Improved Mind Flay makes each tick larger than the one before; the tick
  shown is the average, so the total is right. Spirit Tap lets half the mana regeneration continue while
  casting. Three talents depend on the target and are assumed in Settings > Target Auras: "Weakened Soul" on
  the heal target gives Renewed Hope's critical strike chance to Flash Heal, Lesser Heal, Heal, Greater Heal
  and Penance; "Your Holy Fire or Shadow Word: Pain on the target" gives Smite and Penance the Power in Light
  bonus; "Target at or below 20% health" gives Shadow Word: Death the critical strike chance of Early Demise.
  Not calculated: Lightwell and Mana Burn (nothing scales, their tooltips give the amounts), Vampiric Embrace,
  Holy Binding's heal on the priest, and Litany of Light's mana return.
- **Shaman.** Healing Stream Totem heals for its totem aura's own value (11 plus 2.2% of healing power every 2
  seconds at rank 5, for 5 minutes); upstream showed the totem's 5 health as the heal. Restorative Totems
  modifies that aura and now applies. Fire Nova shows the damage its tooltip names, with Trial by Fire.
  Lightning Overload adds the expected half-damage second cast to Lightning Bolt and Chain Lightning. "Riptide"
  under Settings > Target Auras (your own, on the heal target) adds its 50% to Chain Heal. The Improved
  Stormstrike buff lets half the mana regeneration continue while casting. Maelstrom Weapon's buff adds 3% per
  talent rank to Lightning Bolt for each application while it is up; the buff spell carries 15%, the value of
  5/5, and the talent's own effect the rank's value (the server's hotfixes). Not calculated: the weapon imbues
  (Rockbiter, Flametongue, Frostbrand, Windfury) and Elemental Weapons, and Mana Spring and Mana Tide Totem
  (their tooltips give the amounts). Water Shield's mana is an estimate of one globe every 50 seconds, whatever
  the number of globes, so Totem of Sustaining's extra globe changes nothing.
- **Warlock.** Life Tap shows the mana it gives: its base value plus your Spirit, more with Improved Life Tap.
  Health Funnel no longer lists its health cost as a second damage effect. Several talents put a buff or debuff
  with one spell for every rank, so the aura data only knows one value; these now use the rank's own value:
  Improved Shadow Bolt's Shadow Vulnerability (4% per rank; it was 4% at every rank), Master Demonologist (2%
  per rank; it was always 10%), Shadow and Flame (4% per rank; it was always 10%) and Soul Harvest's
  regeneration while casting. Amplify Curse adds its 50% to Bane of Agony. Assumed in Settings > Target Auras:
  "Immolate" gives Incinerate its 25%; "Target below 35% health" gives Shadow Bolt and Searing Pain the
  Decimation bonus, which was applied all the time before; "Your Corruption, Siphon Life and Bane of Agony on
  the target" (0–3) gives Drain Life, Drain Soul and Wrack the Soul Siphon bonus per effect; "Shadow
  Vulnerability" does nothing without Improved Shadow Bolt. Not calculated: Drain Mana, Wrack's faster ticking
  of your other periodic effects, pet abilities and the talents that improve them, Bane of Havoc, and critical
  ticks of periodic effects (launch check 18), so Pandemic changes nothing.
- **Area spells that tick through an area trigger** (Hurricane, Blizzard, Rain of Fire, the burn of
  Flamestrike, Consecration) only create the trigger on Forever. The generator takes the damage of a tick from
  the spell the tooltip names, one tick per period.
- Settings open through the Settings API (`Settings.OpenToCategory`); Ace3 updated to r1386.

## Needs verification at launch

Nothing here has run on a live Forever client (the beta closed before this port was written). Check first:

1. Secret values: which stat and aura APIs are secret, and only in combat or also elsewhere. Known so far:
   `GetAuraDataByIndex` raises an error for addons while auras are secret, which happened at least once
   outside `InCombatLockdown()`. Target identity (`UnitCreatureType`, `UnitLevel`, ...) is secret in combat.
   Whether `GetWeaponEnchantInfo`, `GetActionInfo` and the equipment reads (`GetInventoryItemID`, its link and
   durability) ever are is unknown; all are guarded. So are spell costs
   (`C_Spell.GetSpellPowerCost`: a secret cost keeps the one last read) and cast times (`C_Spell.GetSpellInfo`).
   `/sc secrets` prints the active restrictions and whether spell power, healing, crit, mana, buffs and
   talents can be read: run it in a raid out of combat, in a boss fight, and in combat in the open world.
   Seen in a raid: after a UI reload out of combat, spell power, healing and talents are read (Renew rank 9
   at 1604, the game's number), so a raid does not hide them between pulls. Which restriction the raid
   reports and what a boss fight hides is still open. The last readable state is not saved across UI
   reloads, so a reload during a fight shows bare numbers, with the red line, until the fight ends.
2. Talent reading: tree IDs and ranks from `C_Traits` (`/sc debugtalents` also prints which API returned the
   config ID). The config comes from `C_SpecializationInfo.GetCombatConfigIDForSpecGroup`, as in StatLogic and
   RatingBuster on Forever, with `C_ClassTalents.GetActiveConfigID` as a fallback.
3. Weapon skill values from `C_SkillInfo` (`/sc info` shows attack values).
4. Low ranks: the addon cuts the spell power bonus of an outleveled rank to (32 + max level − your level) / 20,
   at least 10% (see *What the Forever port changed*). Compare the game's tooltip with the addon's for a rank
   in the sloped part (at level 60 a rank learned at 26 to 42, such as Flash Heal rank 4 at 75%) and for one
   at the floor, with a heal and with a damage spell. The rule is fitted to heal tooltips from levels 18 to 30
   and one reading at the floor (Renew rank 1 on a priest in the high 50s); the slope above level 30 and damage
   spells are assumed to follow it. Percentage modifiers multiplying is measured for three talents on Renew
   only; check a damage spell with two percentage talents of the same kind, and a critical damage bonus.
5. Events: unknown events are skipped with a warning in chat; check for warnings after login. Spell crit and
   healing power are read on `PLAYER_DAMAGE_DONE_MODS` and `UNIT_STATS`: with `/etrace` open, take Arcane
   Intellect and put on a +healing item out of combat, and check `/sc info` follows the character sheet.
6. Action bar support: stock bars use `MainActionBar` paging; Bartender4, Dominos and ElvUI need their Forever builds.
   Check the value stays visible during a cooldown swipe and doesn't sit over the hotkey or stack count.
7. Mana regen: Forever stores mp5 as an item stat, so mp5 has to show up in `GetManaRegen`. The addon treats
   whatever `GetManaRegen` reports above its spirit formula as mp5 and uses the larger of that and the mp5 it
   knows from aura data, so mp5 is not counted twice. Spirit regen uses 0.125 mana per spirit per second for
   every caster, as StatLogic's Forever tables do. Compare `/sc info` ("Spirit/Int base regen", "Mp5 from API")
   with the character sheet. The mana oils (5/10/15 mp5 on Forever) are tracked through
   `data/forever/enchants.lua` in case `GetManaRegen` leaves temporary enchants out; the larger-value rule
   covers them too. They are read again on `WEAPON_ENCHANT_CHANGED`, `UNIT_INVENTORY_CHANGED` and `UNIT_AURA`;
   with `/etrace` open, apply an oil out of combat and let one run out, and see which of them the client fires.
8. Conditional talents (Eclipse's faster Starfires, other procs and target-state bonuses) are listed in
   `generation_report.txt` and have no effect in the calculator, same as upstream, unless a target aura in the
   settings stands for their condition (Shadow Weaving, Fire Power, Shatter). Their parts that always apply
   count: Eclipse's critical strike chance on Wrath (7/13/20%) and Maelstrom Weapon's spell hit (1/3/5/7/9%),
   both added by the server's hotfixes. Active talents (Arcane Power, Inner Focus, ...) only count while their
   buff is up, and so does the damage Maelstrom Weapon's buff adds to Lightning Bolt (launch check 16).
9. Target auras: if aura data on the target turns out to be readable in combat (in the open world, say), the
   removed target scan is in the git history (`system/unitAuras.lua` before the assumed target auras).
   Also check the "from caster" debuffs (aura types 270 and 271) really only boost their caster's damage.
10. Hotfixes: launch-day hotfixes can add items and sets and change spells and talents. After logging in on
    launch day, run `npm run update-hotfixes-forever` and regenerate (see *Regenerating data*). Check a tier 0
    set's bonus shows up (`/sc debug` prints "Add set bonus" when the pieces go on), and a spell the server
    changed against its tooltip (Holy Shock, Penance, Power Word: Shield and Riptide all differ from the
    table export). The item, spell and talent snapshots are from client build 71542, the tables from
    1.60.1.71037: a spell the server did not hotfix has the older build's values wherever the two builds differ,
    and an item the newer build added counts only if the older tables have its row (4 of the snapshot's 7977
    items have none). Sayge's Dark
    Fortune of Damage (Darkmoon Faire): the hotfix turned its 10% damage into a dummy effect and flagged the
    buff as having no effect in raid instances, while its text still says "Increases damage by 10%", so the
    addon leaves it out everywhere. Outside a raid, compare a hit with and without the buff: if it deals 10%
    more, the generator should keep the 10% (`spellDataFixes.ts`), and the addon does not tell a raid instance
    from the open world.
11. Seal of Righteousness: the per-swing formula combines Forever's tooltip (its range runs from a fast one-hander
    to a slow two-hander) with Classic Era's weapon speed formula. The bar value matched combat log hits at low
    level without spell power. Still to check: the spell power part (7.65% with a one-hander, 12% with a
    two-hander) once gear has spell power, with both weapon types.
12. Druid: compare a feral ability's bar value with the combat log while wearing spell power gear (the addon
    assumes spell power adds nothing). Ferocious Bite and Rip use Classic Era's attack power parts, 3% and 1%
    per combo point; check both at 5 points, and Rip at 4 points too: the addon gives a 5-point Rip tick 5% of
    attack power; if it carries only 4%, Rip's attack power part stops at 4 points. Check Lacerate's hit on a
    target with 5 applications, and Swiftmend against the Rejuvenation it consumes, with and without Gift of
    Nature (the addon applies the talent to both, so Swiftmend heals for more than the Rejuvenation), and on a
    target with Amplify Magic (the addon adds nothing of its healing taken to Swiftmend).
13. Mage: Ice Lance has no spell power coefficient in the client data; compare its bar value with the combat
    log once gear has spell power, and on a frozen target with "Frozen target" selected (4 times the damage is
    assumed). Arcane Wrath against the combat log (5% of maximum mana at a coefficient of 1). Fire Power: which
    of your effects count (Fireball's and Pyroblast's burn, Ignite, Fire Vulnerability?) and whether its bonus
    multiplies with other damage bonuses, as assumed. Its text says "Effects which mix multiple schools of magic
    do not qualify": the addon gives Frostfire Bolt (Fire and Frost) the bonus; compare Frostfire Bolt hits with
    4 of your Fire effects on a target dummy against hits with none, and check whether a Frostfire Bolt on the
    target counts as one of the Fire effects for Fireball. Whether a Fire-only and a Frost-only bonus both count
    on Frostfire Bolt (the addon takes the larger). Frost Ward's and Ice Barrier's tooltips against the
    addon with and without Frost Warding. A Flamestrike burn tick against the tooltip's "over 8 sec" total / 4.
14. Paladin: does Exorcism show the addon's lines at all, and with which base damage (the Exorcist ranks have
    more than the plain ones; `/sc debug` prints the spell ID that is calculated)? A Consecration tick on a
    single target against the combat log, with and without Consecrated Ground. Hammer of the Righteous against
    the combat log (3 times the character sheet's damage per second is assumed, without further spell power).
    Judgement of Command on a stunned and an unstunned target: the addon halves the spell power part too.
    Holy Light on an Oath of Light target with and without Healing Light: the addon adds the Oath's amount
    before the talent's percentage. A critical heal with Holy Power (175% at 5/5 assumed). Templar's Bulwark's
    tooltip against the addon. Illumination names Light's Vigil, but the addon gives it no mana back: the heal
    that can crit is a triggered spell with no cost of its own. With Illumination 5/5, set Light's Vigil off
    with Holy Shock and look in the combat log for Illumination's mana after a critical party heal: none, a
    share of Light's Vigil's cost or of something else, and once per critical heal or once per cast.
15. Priest: Power Word: Shield's tooltip against the addon in gear with more healing than spell damage (the
    addon uses healing power). The three ticks of Mind Flay with Improved Mind Flay in the combat log: the addon
    assumes each is 18% or 35% larger than the one before, compounding. A Divine Aegis shield against 15% of
    the critical heal that made it. Dark Sacrifice's mana against 5 ticks plus Spirit. Penance at rank 2 and
    above against the combat log. Power Infusion cast on yourself: the hotfixed spell gives its 20% to the
    target and to the priest as separate effects, and the addon counts it once; check whether the game gives
    44% then. Contingency Plan's absorb with and without Spiritual Healing and Twin Disciplines: the addon
    gives it neither talent's percentage, as for Power Word: Shield.
16. Shaman: a Healing Stream Totem tick in the combat log against the addon, with and without Restorative
    Totems (the data gives 10% per rank for Healing Stream, 5% for Mana Spring). Fire Nova against the combat
    log. Whether Riptide's bonus applies to every jump of a Chain Heal cast on its target, as assumed, or only
    to the first heal. Searing Totem's attack: the data gives it 1.7% of spell power. Maelstrom Weapon's buff
    at a talent rank below 5: the addon adds 3% per rank and application to Lightning Bolt (6% per application
    at 2/5); compare the buff's tooltip and a Lightning Bolt in the combat log.
17. Warlock: Life Tap's mana against the addon (base value plus Spirit, times Improved Life Tap). With 5 pieces of
    Demonheart Raiment (20% more mana) and Improved Life Tap 2/2 the addon multiplies the two: 1.44 times base
    value plus Spirit; 1.40 times means the game adds them. The Shadow Vulnerability debuff's tooltip on the
    target at a talent rank below 5, and the "Shadow" and "Flame" buffs of Shadow and Flame and the Master
    Demonologist buff at partial ranks: the addon takes the percentage from the talent, the buffs' tooltips show
    what the game uses. Whether Decimation's damage bonus really only applies below 35% health. Bane of Doom: the
    data gives it 400% of spell power.
18. Periodic crits: damage and heals over time never crit in the addon, as in Classic Era. Forever's spell data
    marks nearly every one of them (Corruption, Immolate, Shadow Word: Pain, Renew, Rejuvenation, Moonfire,
    Fireball's burn) as able to crit (`SpellMisc.Attributes_8` 0x200, which the generator does not read), and
    Pandemic raises the critical damage bonus of warlock spells that only deal periodic damage. Look for a
    critical Corruption tick and a critical Renew tick in the combat log. If they crit, the generator should
    emit that flag and the periodic handlers count crits like direct ones; then also check whether Ignite and
    Divine Aegis follow a critical tick.
19. The casters' tier 1 sets (Grovekeeper Eclipse, Manaflare Regalia, Raiments of Conviction, The Spiritcaller's
    Storm, Demonheart Raiment): their 4-piece bonus uses the aura type of flat damage against a creature type, but
    its text says "damage done by your spells and effects by up to 21", so the addon counts it as 21 spell power
    against that type. With 4 pieces, compare a Corruption, Shadow Word: Pain or Insect Swarm tick in the combat
    log on a matching creature with one on another creature: 3 to 5 more per tick means spell power, 21 or more
    means flat damage.
20. Attack power against a creature type (Seal of the Dawn, the melee tier 1 sets): the game's weapon damage is
    read without a target and can't contain it, so the addon adds it to weapon hits itself, as attack power / 14 ×
    the weapon's own speed (1.0 in Cat Form, 2.5 in the bear forms, half for the off hand), before an ability's
    weapon damage percentage. Compare average white hits on an Undead with ones on another creature of the same
    level and armor: Seal of the Dawn's 78 should add 19 per swing of a 3.40 speed two-hander before armor. For
    the percentage compare Ravage in Cat Form with that trinket: 24 more before armor means the 435% applies to
    the bonus, 6 more means it is added after it.
21. Hit from gear: hit is an item stat on Forever, one hit rating for melee, ranged attacks and spells, 10 for 1%
    according to the client data. The addon reads it with `GetCombatRatingBonus`, or as `GetCombatRating` / 10 where
    the first returns 0. Neither call has been seen working on Forever: if both return 0 there, hit from gear still
    counts for nothing. Out of combat, without hit talents or buffs, put on one item with "Improves your chance to
    hit by 1.0%" and run
    `/dump GetCombatRating(6), GetCombatRatingBonus(6), GetCombatRating(8), GetCombatRatingBonus(8), GetHitModifier(), GetSpellHitModifier()`.
    The first four should be 10, 1, 10, 1. Take the item off: they should fall to 0, and `/etrace` shows whether
    `COMBAT_RATING_UPDATE` fires. Wear two pieces of Devilsaur Armor (2% hit) or take a hit talent:
    `GetCombatRatingBonus` must not move, because the addon adds those itself and would count them twice. Repeat the
    `/dump` in combat to see whether the values are secret. "Spell +hit" and "Melee/Ranged +hit" in `/sc info` should
    be the hit chances of the character sheet.

## Regenerating data

`tools/spelldata_creator` builds everything under `data/forever` (and the variable sets at the end of
`system/variableScaling.lua`) from wago.tools CSV exports of the Forever client database. It needs Node.js
18 or newer:

```bash
cd tools/spelldata_creator
npm install
npm run update-tables-forever   # downloads the tables of the newest wago.tools "wowf" build into data/forever/dbc
npm start                       # writes data/forever/* and data/forever/generation_report.txt
```

`npm run update-tables-forever -- 1.60.1.70532` pins a build. Every generated file carries the build it was
made from in its first line.

The wago.tools tables are the DB2 files as shipped in the client build, without the rows the server pushes as
hotfixes. Forever adds and reworks a lot of items that way (the tier 0 sets among them), so their detail row is
missing from the export, just like the rows of items Forever removed. `data/forever/hotfixItems.json` tells the
two apart. It is a committed snapshot of the item rows in the client's hotfix cache, with their names and the
classes that can use them. Spells and talents are hotfixed as well: base points, coefficients, costs, flags and
class masks of many class spells (Holy Shock, Penance, Power Word: Shield, Riptide, ...) and the ranks and rank
values of talents differ from the export, and rows are added and deleted. `data/forever/hotfixSpells.json` is a
committed snapshot of those rows for the spell tables the generator reads (`SpellEffect`, `SpellMisc`,
`SpellPower`, `SpellClassOptions`, `Spell`, `SpellName`, `SpellDuration`, `SpellCategories`,
`SpellCooldowns`, `SpellAuraOptions`, `SpellLevels`, `SpellEquippedItems`), for the talent tables (`TraitNode`,
`TraitNodeEntry`, `TraitDefinition`, `TraitNodeXTraitNodeEntry`, `TraitDefinitionEffectPoints`, `CurvePoint`)
and for the tables that link items and item sets to their spells (`ItemEffect`, `ItemXItemEffect`,
`ItemSetSpell`), decoded into the columns of the exported CSVs. The generator lays it over the export: a hotfixed
row replaces the exported row with its ID or adds one, a deleted row is dropped. Hotfixed rows of `Item` (type
and slot of an item) and `ItemSet` (the items of a set) are not in the snapshots. To refresh both snapshots, log
in to the Forever client once, then run:

```bash
npm run update-hotfixes-forever -- "C:/Program Files (x86)/World of Warcraft/_forever_"
```

The path is the client folder (or `DBCache.bin` itself); that folder is also the default. The report warns when
a snapshot's build differs from the tables'. The rows are decoded in the column order of each table's CSV, so
refresh the snapshots after updating the tables; the script stops when a row doesn't decode to exactly its
bytes, a table's reference row (`HotfixSnapshot.ts`) to its known values, or the items' allowed classes to those
in the export, which means the client changed that table's layout.

What the generator does differently from upstream, because of the Forever (Mainline-style) database:

- **Spell values** come from `SpellEffect.EffectBasePointsF` and `Variance` (low = base·(1−v/2),
  high = base·(1+v/2)) instead of base points + die sides.
- **Class spell lists** are no longer hand-maintained: a class gets every learnable spell of its skill lines
  (`SkillLineAbility`, acquire method 3 = unobtainable Season of Discovery runes excluded), plus the spells of
  its talent tree, plus the few extras in `data/forever/class_spells/<class>.json`. Hundreds of skill line
  entries point at spells Forever removed (old ranks, Fire Nova Totem, racial priest spells); they are skipped.
- **Talents** come from the trait tables. Each talent is one spell (`TraitDefinition.SpellID`) whose effects hold
  the max-rank values; `TraitDefinitionEffectPoints` → `Curve` → `CurvePoint` give the value per rank. The
  generator runs the aura handlers once per rank and emits `perPoint` when the values are linear, otherwise a
  `values` list. All passive talents of a tree are processed; active ones (Arcane Power, Combustion, ...) are
  skipped because their buffs are handled as auras. Weapon specializations get a weapon requirement
  (`neededWeaponMask`); weapon-restricted bonuses to magic schools (Wand Specialization) are dropped because
  they only apply to the weapon's own damage. The handful that need hand-written definitions (Ignite,
  Illumination, Master of Elements, Arcane Concentration, Elemental Focus) live in `modules/talentDummies.ts`
  and take their numbers from the client data.
- **Mana gains.** A spell's own mana gain (periodic energize and mana auras) is only shown for the spells cast to
  gain mana, through per-spell handlers: Dark Sacrifice and Life Tap (`MANA_GAIN_AURAS_WITH_HANDLER` in
  `ClassSpellLists.ts`); Innervate and Evocation are mana regeneration percent auras on Forever and calculated as
  such. Other spells with these effects (Blessing of Wisdom, Enrage, Water Shield's mana proc) get no value of
  their own. As buffs on the player (`auras.lua`), periodic energize and power regeneration auras count as mp5
  when the power is mana (Enrage's and Bloodrage's rage do not), and auras that let mana regeneration continue
  while casting (Innervate, Dreamstate, Aura of the Blue Dragon) count for the regeneration while casting.
  Innervate's 400% more regeneration is not in the aura data.
- **Item effects** are linked through `ItemXItemEffect`. Forever turned most "Equip: +X" spell bonuses into
  plain item stats (which the addon reads from the API, hit as a rating: launch check 21), so `itemEffects.lua`
  only lists the remaining spell modifiers and procs. Left out: effects that need a bow, gun or crossbow
  (Forever's ranged hit on hunter items), hit chance for off-hand attacks only (Vaelorian's Clutches), which the
  off-hand line of an auto attack then lacks, and effects that only work in some zones ("In a Forest or Grassland
  area", Royal Seal of Eldre'Thalas in Haunted areas), because the export has no zone data; they are not calculated
  even in those zones. Blackthorne Boots' 6% critical strike or heal chance against targets below 25% health is not
  calculated either. Permanent enchants are not read: the stats they add show in the API, but Presence of Sight (a
  mage's head or leg enchant) gives its 1% spell hit through an aura instead of the rating, and that 1% is not counted.
- **Items and sets from hotfixes.** An item counts when it has a detail row in the export or in the hotfix
  snapshot; the rest of `Item.csv` (removed items, most of them Season of Discovery leftovers) is skipped. The
  allowed classes of its detail row, the hotfix one if there is one, say which class files an item or set goes
  to. When a hotfix-only item is for every class, its effect or bonus spells do: the class whose spells they
  modify, if they all agree. Otherwise it goes to the class-neutral file, which every class loads. That is where
  the tier 0 sets end up, because their bonuses are stats and procs.
- **Target auras** come from the curated list in `data/forever/targetAuras.json`: the generator picks the
  highest rank of each entry and converts its effects, including Forever's "damage taken from caster" (270,
  271) and armor reduction (674) aura types. The bleed mechanic list and the full target aura dump are gone.
- **Level scaling variables** (`$<power>` style formulas) are only attached to a spell whose description
  really references them. No learnable Forever spell does; the sets still get emitted for completeness.
- Nothing aborts the run any more: everything the generator cannot interpret (dummy auras of new talents and
  set bonuses, removed spells, unhandled spell modifier types) is listed in
  `tools/spelldata_creator/data/forever/generation_report.txt` for review.

## Testing without the game

`tools/loadtest` checks the addon without a WoW client (Node.js 18 or newer):

```bash
cd tools/loadtest
npm install
npm test
```

- `syntax.js` parses every Lua file of the addon and its libraries as Lua 5.1 (no `goto`). It also rejects
  `Unsecret(f(...))` in the addon's own files. When the only argument is a call, the call's second return
  value becomes the fallback, and that value is just as secret as the first.
- `run.js` loads the addon in TOC order, libraries included, into a Lua VM ([fengari](https://github.com/fengari-lua/fengari))
  on a stubbed WoW API (`wow_env.lua`), once per supported class. `driver.lua` then fires the login events and
  calculates every spell in the generated data, with no talents, with every talent at max rank (through a
  simulated trait API), and with a sample of buffs from `auras.lua`. It runs the spell tooltip hook for each
  spell too. It applies every player aura in the data in batches and checks for Lua errors and that removing
  them restores the numbers. It then enables every target aura offered in the settings through the real
  settings options, checks they have spell names and change the numbers, and checks that clearing them
  restores the previous numbers; a target aura whose spell the client doesn't know must not be offered. Warrior,
  hunter and rogue are loaded too, to check the tooltip hook copes with a class that has no data. It puts
  spells on the stock action bars (6–8 included) and checks their values show, sit above the cooldown frame,
  and follow every anchor, outline and shadow setting. It checks macro slots and Macro tooltips show the
  macro's current spell, including after the spell switches. For a paladin it checks the seals: Seal of
  Righteousness at level 1 and 60 with a one-handed and a two-handed weapon (bar value included), Seal of Fury,
  Seal of Command, Improved Seals, and Judgement with Seal of Fury up. For a druid it checks feral abilities
  ignore spell power, Ferocious Bite's attack power, Lacerate and Swiftmend; for druid, mage and warlock the
  channelled area spell. For a mage it checks Arcane Wrath's mana scaling, Flamestrike's burn, Frost Ward, Ice
  Barrier and Frost Warding, Mana Shield's drain with and without Arcane Shielding, Mage Armor, Ice Lance and
  Shatter on a frozen target, Fire Power, and Winter's Chill on Cone of Cold. For a paladin it also checks
  Consecration's ticks, Templar's Bulwark, Hammer of the Righteous, Judgement of Command on a stunned target,
  Light's Vigil, the Exorcism that Exorcist puts in place (a spell override in the stub, and an Undead target),
  Holy Power, Two-Handed Weapon Specialization with and without a two-hander, Oath of Light, Boundless Light
  and Consecrated Ground. For a priest it checks Penance at every rank, Contingency Plan, Dark Sacrifice,
  Power Word: Shield's healing power, Divine Aegis, Improved Mind Flay, Spirit Tap, and Renewed Hope, Power in
  Light and Early Demise with and without their target state. For a shaman it checks Healing Stream Totem with
  Restorative Totems, Fire Nova with Trial by Fire, Lightning Overload, Riptide's Chain Heal bonus and the
  Improved Stormstrike buff. For a warlock it checks Health Funnel, Life Tap with Improved Life Tap,
  Incinerate against Immolate, Decimation, Soul Siphon, and that Shadow Vulnerability, Master Demonologist,
  Shadow and Flame and Soul Harvest follow the talent's rank. It checks outleveled ranks: none is cut at level
  1 and some are at 60; for a druid the share kept at the beta's measured levels (18 to 30) and the 10% floor
  at 60; for a priest Renew, Flash Heal, Lesser Heal and Smite ranks at level 60, Renew rank 1's tick and its
  "Low rank" tooltip line, and the readings from the game (133 and 1604 for Renew rank 1 and 9 with 653
  healing power and three talents that multiply). For every class it selects the
  own-damage target auras of the other classes and checks nothing changes. It validates the settings table
  with AceConfig,
  and checks old saved
  settings migrate. Finally it equips the class's tier 0 set (hotfix-only items) and checks its set bonus
  applies, equips every item that has effects in the data, then unequips everything and checks the numbers
  return to what they were. Last, it selects a target, then the same target with every identity value secret
  (the stub's secret values raise an error on arithmetic, `<`, concatenation and indexing, like the client's;
  plain Lua can't trap `==` or an `if` on one), and checks the secret one is
  treated as unknown and no secret value is stored. Then it simulates a Mythic+ restriction outside combat.
  Stats and the weapon enchant (a mana oil whose mp5 comes from `data/forever/enchants.lua`) turn secret,
  the aura API raises errors, and the buffs and the oil run out meanwhile. It checks the numbers stay as they
  were, then resync without them once the restriction lifts. Last, the
  stat APIs return secret values while no restriction is reported: the stored stats must keep their values
  and be re-read once a restriction state clears. A priest is then loaded twice more, as after a UI reload
  inside a raid. Where a restriction is reported but nothing is hidden, stats and talents must be read
  (Renew rank 9 at 1604, the game's number). Where stats, talents and buffs are hidden, Renew rank 9 is its
  base value and the tooltip must say what is not counted; when the fight ends everything must be read,
  with the restriction still reported. Throughout, the addon's lookup tables raise an error when
  indexed with a secret value, as they do on the client. Lua errors,
  `NaN` or infinite results, min above max, and talents not read back fail the run.

`node run.js --classes DRUID --dump` prints what the addon shows for the highest rank of every spell (values
and tooltip lines), to read through a class's spell book.

It catches load errors, broken data references and crashes in the calculation and tooltip code. The stub
returns made-up stats, so it cannot tell whether numbers match the game. It also lists the globals the addon
reads that the stubs don't define; most exist in the real client.

## Debug commands

- `/sc debug` toggles debug output.
- `/sc resync` re-reads stats, auras and talents.
- `/sc secrets` prints the active addon restrictions, whether stats, buffs and talents can be read right now,
  and what has not been read since the UI was loaded.
- `/sc debugtalents` prints the tracked talents and their current ranks.
- `/sc info` toggles the stat overview window.
- `/sc cs <spellId>` prints the calculated data for a spell.

## Credits

SpellCalc was written by coolmodi. Feasibility notes for this port are in `FOREVER_FEASIBILITY.md`.
