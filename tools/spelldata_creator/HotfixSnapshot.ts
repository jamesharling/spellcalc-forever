import { existsSync, readFileSync, statSync, writeFileSync } from "fs";
import path from "path";
import { readDBCSV } from "./CSVReader";
import { cfg, getBuildInfo } from "./config";

/**
 * Snapshots the rows the Forever client received as server hotfixes: items into data/forever/hotfixItems.json,
 * the spell, talent and item link tables into data/forever/hotfixSpells.json.
 *
 * wago.tools exports the DB2 tables as shipped in the client build, without hotfixes. Forever adds and reworks
 * a lot of items through hotfixes (the tier 0 sets among them), so for those items Item.csv has a row but
 * ItemSparse.csv (name, allowed classes) doesn't. Items Forever removed look the same in the export. The client's
 * hotfix cache tells the two apart: it holds every hotfix row the server pushed, with its state.
 * Spells and talents are hotfixed the same way: base points, coefficients, costs, flags and class masks of many
 * class spells and the ranks and rank values of talents differ from the export, and rows are added and deleted.
 * hotfixSpells.json holds those rows decoded into the columns of the exported CSV; the generator lays them over the
 * export (hotfixTables.ts).
 *
 * Log in to the Forever client once (so the cache is current), then run
 *   npm run update-hotfixes-forever -- [client folder or path to DBCache.bin]
 * The snapshots are committed, so generating data doesn't need the client.
 */

const DEFAULT_CLIENT_DIR = "C:/Program Files (x86)/World of Warcraft/_forever_";
const CACHE_PATH = "Cache/ADB/enUS/DBCache.bin";
const OUTPUT_FILE = "hotfixItems.json";
const SPELL_OUTPUT_FILE = "hotfixSpells.json";

/** DB2 table hash of ItemSparse. */
const TABLE_ITEMSPARSE = 0x919BE54E;

/**
 * The part of an ItemSparse row after its leading strings: its length, and the place of AllowableClass (i16) in it.
 * Worked out from the items that are both in the cache and in the export, and checked again on every run.
 */
const ITEMSPARSE_NUMBERS_LENGTH = 302;
const ITEMSPARSE_ALLOWABLE_CLASS_OFFSET = 282;

/** AllowableClass of an item every class can use. */
const EVERY_CLASS = -1;

/** How a column is stored in a hotfix row. */
type ColumnType = "i8" | "u8" | "i16" | "u16" | "i32" | "f32" | "string";

interface TableLayout
{
    /** Table name, and the name of its CSV export in dbc/. */
    name: string,
    /** DB2 table hash. */
    hash: number,
    /** Whether the row holds the ID column (at its place among the columns); otherwise the ID is only the record ID. */
    idInRow: boolean,
    /** Columns that aren't 32-bit integers. */
    types: { [column: string]: ColumnType },
    /** A hotfix row and values it must decode to, to catch a changed row layout. */
    reference: { id: number, values: { [column: string]: number | string } },
}

const F32: ColumnType = "f32";

/**
 * The spell, talent and item link tables the generator reads that the server hotfixes. A hotfix row holds the columns
 * in the order of the table's CSV export, each at its full width, strings inline and null-terminated. The layouts were
 * worked out from the rows that are both in the cache and in the export, and are checked again on every run.
 * Item and ItemSet are hotfixed too, but left out: the rows have columns that are 0 in all of them, so their widths
 * can't be told.
 */
const HOTFIX_TABLES: TableLayout[] = [
    {
        name: "SpellEffect", hash: 0xF04238A5, idInRow: false,
        types: {
            EffectAura: "i16", DifficultyID: "i16", ImplicitTarget_0: "i16", ImplicitTarget_1: "i16",
            EffectAmplitude: F32, EffectBonusCoefficient: F32, EffectChainAmplitude: F32, EffectPointsPerResource: F32,
            EffectPos_facing: F32, EffectRealPointsPerLevel: F32, BonusCoefficientFromAP: F32, PvpMultiplier: F32,
            Coefficient: F32, Variance: F32, ResourceCoefficient: F32, GroupSizeBasePointsCoefficient: F32, EffectBasePointsF: F32,
        },
        // Power Word: Shield (Rank 1)
        reference: { id: 687563, values: { EffectAura: 69, EffectIndex: 0, Effect: 6, EffectChainAmplitude: 1, PvpMultiplier: 1, EffectMiscValue_0: 127, ImplicitTarget_0: 57, SpellID: 17 } },
    },
    {
        name: "SpellMisc", hash: 0xC603EE28, idInRow: false,
        types: {
            DifficultyID: "u16", CastingTimeIndex: "u16", DurationIndex: "u16", PvPDurationIndex: "u16", RangeIndex: "u16",
            SchoolMask: "u8", Speed: F32, LaunchDelay: F32, MinDuration: F32,
        },
        // Riptide
        reference: { id: 698760, values: { Attributes_0: 65536, Attributes_15: 8192, CastingTimeIndex: 1, DurationIndex: 8, RangeIndex: 5, SchoolMask: 8, SpellIconFileDataID: 252995, SpellID: 408521 } },
    },
    {
        name: "SpellPower", hash: 0xA1ACE1DF, idInRow: true,
        types: { OrderIndex: "u8", PowerCostPct: F32, PowerCostMaxPct: F32, OptionalCostPct: F32, PowerPctPerSecond: F32, PowerType: "i8" },
        // Ancestral Spirit (Rank 5)
        reference: { id: 315090, values: { ID: 315090, ManaCost: 0, PowerCostPct: 90, PowerType: 0, SpellID: 1326619 } },
    },
    {
        name: "SpellClassOptions", hash: 0x288EAB81, idInRow: false,
        types: {},
        // Ice Barrier (Rank 1)
        reference: { id: 44399, values: { SpellID: 11426, SpellClassSet: 3, SpellClassMask_0: 524288, SpellClassMask_1: 1 } },
    },
    {
        name: "Spell", hash: 0xE111669E, idInRow: false,
        types: { NameSubtext_lang: "string", Description_lang: "string", AuraDescription_lang: "string" },
        // Pounce (Rank 1)
        reference: { id: 9005, values: { NameSubtext_lang: "Rank 1", AuraDescription_lang: "Stunned." } },
    },
    {
        name: "SpellName", hash: 0x46C66698, idInRow: false,
        types: { Name_lang: "string" },
        reference: { id: 9005, values: { Name_lang: "Pounce" } },
    },
    {
        name: "SpellDuration", hash: 0xB423FA7A, idInRow: false,
        types: {},
        reference: { id: 427, values: { Duration: 60000, DurationPerLevel: 60000, MaxDuration: 600000 } },
    },
    {
        name: "SpellCategories", hash: 0xDBE7F829, idInRow: false,
        types: { DifficultyID: "i16", Category: "i16", DefenseType: "u8", DispelType: "u8", Mechanic: "u8", StartRecoveryCategory: "i16", ChargeCategory: "i16" },
        // Arcane Wrath (Rank 1)
        reference: { id: 190242, values: { Category: 2601, DefenseType: 1, PreventionType: 1, StartRecoveryCategory: 133, SpellID: 1326079 } },
    },
    {
        name: "SpellCooldowns", hash: 0xF9F37C57, idInRow: false,
        types: { DifficultyID: "i16" },
        // Arcane Wrath (Rank 1)
        reference: { id: 102218, values: { CategoryRecoveryTime: 6000, RecoveryTime: 6000, StartRecoveryTime: 1500, SpellID: 1326079 } },
    },
    {
        name: "SpellAuraOptions", hash: 0xF42FC065, idInRow: false,
        types: { DifficultyID: "i16", CumulativeAura: "i16", ProcChance: "u8", SpellProcsPerMinuteID: "i16" },
        // Holy Shield (Rank 3)
        reference: { id: 131453, values: { ProcChance: 100, ProcCharges: 4, ProcTypeMask_0: 131752, SpellID: 20928 } },
    },
    {
        name: "SpellLevels", hash: 0x1DDEC5E6, idInRow: false,
        types: { DifficultyID: "i16", MaxLevel: "i16", MaxPassiveAuraLevel: "u8" },
        // Holy Fire (Rank 1)
        reference: { id: 100095, values: { MaxLevel: 24, BaseLevel: 20, SpellLevel: 20, SpellID: 14914 } },
    },
    {
        name: "SpellEquippedItems", hash: 0xE44ABBD4, idInRow: false,
        types: {},
        // Hack and Slash
        reference: { id: 175323, values: { SpellID: 13709, EquippedItemClass: 2, EquippedItemInvTypes: 0, EquippedItemSubclass: 16 } },
    },
    {
        name: "ItemEffect", hash: 0x4002A5B1, idInRow: false,
        types: { LegacySlotIndex: "u8", TriggerType: "i8", Charges: "i16", SpellCategoryID: "u16", ChrSpecializationID: "u16" },
        // The Hanging Thread
        reference: { id: 236454, values: { LegacySlotIndex: 1, TriggerType: 0, Charges: 0, CoolDownMSec: 180000, CategoryCoolDownMSec: 10000, SpellCategoryID: 2554, SpellID: 17330 } },
    },
    {
        name: "ItemXItemEffect", hash: 0x00CB674F, idInRow: false,
        types: {},
        // Seal of the Dawn
        reference: { id: 172563, values: { ItemEffectID: 240494, ItemID: 13209 } },
    },
    {
        name: "ItemSetSpell", hash: 0x8645BB79, idInRow: false,
        types: { ChrSpecID: "u16", TraitSubTreeID: "u16", Threshold: "u8" },
        // The Spiritcaller's Rage, 4 pieces
        reference: { id: 8479, values: { SpellID: 1335843, Threshold: 4, ItemSetID: 2110 } },
    },
    {
        name: "TraitNode", hash: 0xE1432D63, idInRow: true,
        types: { Type: "u8" },
        reference: { id: 105774, values: { ID: 105774, TraitTreeID: 1112, PosX: 9680, PosY: 2730 } },
    },
    {
        name: "TraitNodeEntry", hash: 0x82E8D5D6, idInRow: true,
        types: { NodeEntryType: "u8" },
        // Improved Starfire
        reference: { id: 129593, values: { ID: 129593, TraitDefinitionID: 134394, NodeEntryType: 1, TraitSubTreeID: 0 } },
    },
    {
        name: "TraitDefinition", hash: 0xB292AC80, idInRow: true,
        types: { OverrideName_lang: "string", OverrideSubtext_lang: "string", OverrideDescription_lang: "string" },
        // Oath of Light
        reference: { id: 134825, values: { ID: 134825, SpellID: 1328548, VisibleSpellID: 0 } },
    },
    {
        name: "TraitNodeXTraitNodeEntry", hash: 0xA4379E4E, idInRow: true,
        types: {},
        reference: { id: 139977, values: { ID: 139977, TraitNodeID: 113629, TraitNodeEntryID: 141291, _Index: 100 } },
    },
    {
        name: "TraitDefinitionEffectPoints", hash: 0x16D47A01, idInRow: true,
        types: {},
        // Eclipse
        reference: { id: 25241, values: { ID: 25241, TraitDefinitionID: 134396, EffectIndex: 4, OperationType: 0, CurveID: 129042 } },
    },
    {
        name: "CurvePoint", hash: 0x700ECA3A, idInRow: true,
        types: { Pos_0: F32, Pos_1: F32, PosPreSquish_0: F32, PosPreSquish_1: F32 },
        // Eclipse, rank 3 of effect 4
        reference: { id: 374359, values: { Pos_0: 3, Pos_1: 20, ID: 374359, CurveID: 129042, OrderIndex: 2 } },
    },
];

/** Hotfix record states in DBCache.bin. */
const enum RecordState
{
    VALID = 1,
    DELETED = 2,
    INVALID = 3,
    NOT_PUBLIC = 4,
}

interface HotfixRecord
{
    table: number,
    recordId: number,
    state: RecordState,
    data: Buffer,
}

export interface HotfixItems
{
    /** Client build the cache was written by. */
    build: string,
    region: number,
    /** Items with a valid hotfix detail row: item ID -> name. */
    items: { [itemId: string]: string },
    /** Allowed-class masks (AllowableClass) of those items: item ID -> mask. An item missing here has -1, every class. */
    classes: { [itemId: string]: number },
    /** Items whose detail row a hotfix deleted. */
    deleted: number[],
}

export interface HotfixTable
{
    /** The columns of the table's CSV export, in order. */
    columns: string[],
    /** IDs of the rows a hotfix deleted. */
    deleted: number[],
    /** Rows with a valid hotfix, values in column order as the CSV export writes them. They replace the exported row with their ID or add one. */
    rows: (number | string)[][],
}

export interface HotfixSpells
{
    /** Client build the cache was written by. */
    build: string,
    region: number,
    tables: { [table: string]: HotfixTable },
}

/**
 * Read DBCache.bin (version 9). Later records of the same table and record ID replace earlier ones.
 */
function readHotfixCache(file: string)
{
    const buf = readFileSync(file);
    if (buf.toString("latin1", 0, 4) !== "XFTH") throw new Error(`${file} is not a hotfix cache`);
    const version = buf.readInt32LE(4);
    if (version !== 9) throw new Error(`Hotfix cache version ${version} is not supported (expected 9)`);
    const build = buf.readUInt32LE(8);

    const records = new Map<string, HotfixRecord>();
    let region = 0;
    let off = 12 + 32; // header + verification hash
    while (off + 32 <= buf.length)
    {
        if (buf.toString("latin1", off, off + 4) !== "XFTH") throw new Error(`Bad record magic at offset ${off}`);
        region = buf.readInt32LE(off + 4);
        // off + 8: push ID, off + 12: unique ID
        const table = buf.readUInt32LE(off + 16);
        const recordId = buf.readUInt32LE(off + 20);
        const size = buf.readInt32LE(off + 24);
        const state = buf[off + 28] as RecordState;
        const data = buf.subarray(off + 32, off + 32 + size);
        records.set(table + ":" + recordId, { table, recordId, state, data });
        off += 32 + size;
    }

    return { build, region, records: [...records.values()] };
}

/** Offset after the first null-terminated strings of a hotfix row, or undefined if it has fewer. */
function skipLeadingStrings(data: Buffer, count: number)
{
    let start = 0;
    for (let i = 0; i < count; i++)
    {
        start = data.indexOf(0, start) + 1;
        if (start === 0) return undefined;
    }
    return start;
}

/**
 * Read the null-terminated string with the given index from the start of a hotfix row.
 * Hotfix rows store strings inline; ItemSparse's string columns come first.
 */
function readLeadingString(data: Buffer, index: number)
{
    const start = skipLeadingStrings(data, index);
    if (start === undefined) return undefined;
    const end = data.indexOf(0, start);
    if (end === -1) return undefined;
    return data.toString("utf8", start, end);
}

const COLUMN_SIZE = { i8: 1, u8: 1, i16: 2, u16: 2, i32: 4, f32: 4 };

/**
 * Decode a hotfix row into the values of the table's CSV columns, written as the export writes them: floats rounded
 * to 11 decimals and then to 14 significant digits (so a row the hotfix left alone equals its exported row) and
 * strings without carriage returns (the CSV reader drops them). Throws when the columns don't take exactly the row's
 * bytes: the row layout changed.
 */
function decodeRow(layout: TableLayout, columns: string[], rec: HotfixRecord)
{
    const data = rec.data;
    const values: (number | string)[] = [];
    let off = 0;
    for (const column of columns)
    {
        if (column === "ID" && !layout.idInRow)
        {
            values.push(rec.recordId);
            continue;
        }
        const type = layout.types[column] ?? "i32";
        if (type === "string")
        {
            const end = data.indexOf(0, off);
            if (end === -1) throw new Error(`${layout.name} row ${rec.recordId}: no end of string column ${column}, the row layout changed`);
            values.push(data.toString("utf8", off, end).replace(/\r/g, ""));
            off = end + 1;
            continue;
        }
        if (off + COLUMN_SIZE[type] > data.length) throw new Error(`${layout.name} row ${rec.recordId} is shorter than its columns, the row layout changed`);
        let value: number;
        switch (type)
        {
            case "i8": value = data.readInt8(off); break;
            case "u8": value = data.readUInt8(off); break;
            case "i16": value = data.readInt16LE(off); break;
            case "u16": value = data.readUInt16LE(off); break;
            case "i32": value = data.readInt32LE(off); break;
            case "f32": value = Number(Number(data.readFloatLE(off).toFixed(11)).toPrecision(14)); break;
        }
        if (!isFinite(value)) throw new Error(`${layout.name} row ${rec.recordId}: column ${column} is ${value}, the row layout changed`);
        values.push(value);
        off += COLUMN_SIZE[type];
    }
    if (off !== data.length) throw new Error(`${layout.name} row ${rec.recordId}: its columns take ${off} of its ${data.length} bytes, the row layout changed`);
    const id = values[columns.indexOf("ID")];
    if (id !== rec.recordId) throw new Error(`${layout.name} row ${rec.recordId} decodes to ID ${id}, the row layout changed`);
    return values;
}

/** JSON with one row per line, so that a new snapshot diffs row by row. */
function formatSpellSnapshot(snapshot: HotfixSpells)
{
    const tables = Object.entries(snapshot.tables).map(([name, table]) => `        ${JSON.stringify(name)}: {\n`
        + `            "columns": ${JSON.stringify(table.columns)},\n`
        + `            "deleted": ${JSON.stringify(table.deleted)},\n`
        + `            "rows": [\n${table.rows.map(row => "                " + JSON.stringify(row)).join(",\n")}\n            ]\n`
        + `        }`);
    return `{\n    "build": ${JSON.stringify(snapshot.build)},\n    "region": ${snapshot.region},\n    "tables": {\n${tables.join(",\n")}\n    }\n}\n`;
}

/**
 * Decode the hotfix rows of the spell, talent and item link tables into hotfixSpells.json. The layouts are checked
 * three ways: every row must decode to exactly its bytes, each table's reference row to its known values (both throw),
 * and the rows that are also in the export should mostly agree with it column by column (warns).
 */
function snapshotSpellTables(records: HotfixRecord[], build: string, region: number)
{
    const snapshot: HotfixSpells = { build, region, tables: {} };
    for (const layout of HOTFIX_TABLES)
    {
        const csvFile = cfg.dataDir + "dbc/" + layout.name + ".csv";
        const csv = readFileSync(csvFile, "utf8");
        const columns = csv.slice(0, csv.indexOf("\n")).trim().split(",");
        const idIndex = columns.indexOf("ID");
        if (idIndex === -1) throw new Error(`${layout.name}.csv has no ID column`);
        for (const column in layout.types)
        {
            if (!columns.includes(column)) throw new Error(`${layout.name}.csv has no column ${column}, the table changed`);
        }

        const table: HotfixTable = { columns, deleted: [], rows: [] };
        for (const rec of records)
        {
            if (rec.table !== layout.hash) continue;
            if (rec.state === RecordState.DELETED) table.deleted.push(rec.recordId);
            else if (rec.state === RecordState.VALID) table.rows.push(decodeRow(layout, columns, rec));
        }
        table.deleted.sort((a, b) => a - b);
        table.rows.sort((a, b) => (a[idIndex] as number) - (b[idIndex] as number));

        const reference = table.rows.find(row => row[idIndex] === layout.reference.id);
        if (!reference)
        {
            console.warn(`Warning: ${layout.name} has no hotfix row ${layout.reference.id} any more to check the row layout with, pick another reference row`);
        }
        else
        {
            for (const column in layout.reference.values)
            {
                const value = reference[columns.indexOf(column)];
                if (value !== layout.reference.values[column])
                {
                    throw new Error(`${layout.name} row ${layout.reference.id}: ${column} decodes to ${value}, expected ${layout.reference.values[column]}. The row layout changed`);
                }
            }
        }

        const exported = readDBCSV<{ [column: string]: number | string }>(csvFile, "ID");
        const agreeing = columns.map(() => 0);
        let shared = 0;
        let changed = 0;
        for (const row of table.rows)
        {
            const exportedRow = exported[row[idIndex]];
            if (!exportedRow) continue;
            shared++;
            let same = true;
            columns.forEach((column, i) =>
            {
                if (String(row[i]) === String(exportedRow[column])) agreeing[i]++;
                else same = false;
            });
            if (!same) changed++;
        }
        columns.forEach((column, i) =>
        {
            if (shared >= 20 && agreeing[i] < shared / 2)
            {
                console.warn(`Warning: ${layout.name} column ${column} differs from the export in ${shared - agreeing[i]} of ${shared} rows, check the row layout`);
            }
        });
        console.log(`${layout.name}: ${table.rows.length} hotfixed rows (${changed} differ from the export, ${table.rows.length - shared} not in it), ${table.deleted.length} deleted`);
        snapshot.tables[layout.name] = table;
    }

    const outFile = cfg.dataDir + SPELL_OUTPUT_FILE;
    writeFileSync(outFile, formatSpellSnapshot(snapshot));
    console.log(`${outFile}: spell, talent and item link tables, build ${build}`);
}

function main()
{
    let cacheFile = process.argv[2] ?? process.env.WOWF_CLIENT_DIR ?? DEFAULT_CLIENT_DIR;
    if (existsSync(cacheFile) && statSync(cacheFile).isDirectory()) cacheFile = path.join(cacheFile, CACHE_PATH);
    if (!existsSync(cacheFile))
    {
        console.error(`No hotfix cache at ${cacheFile}. Pass the Forever client folder or the path to DBCache.bin.`);
        process.exit(1);
    }

    const tableVersion = getBuildInfo().version;
    const cache = readHotfixCache(cacheFile);
    const build = tableVersion.endsWith("." + cache.build) ? tableVersion : String(cache.build);
    if (build !== tableVersion)
    {
        console.warn(`Warning: the cache is from client build ${cache.build}, the tables in ${cfg.dataDir}dbc from ${tableVersion}.`);
    }

    // The name's position among ItemSparse's leading string columns, from the export of the same build.
    const sparseCsv = readFileSync(cfg.dataDir + "dbc/ItemSparse.csv", "utf8");
    const columns = sparseCsv.slice(0, sparseCsv.indexOf("\n")).trim().split(",").slice(1); // ID isn't part of the row data
    const nameIndex = columns.indexOf("Display_lang");
    if (nameIndex === -1 || !columns.slice(0, nameIndex + 1).every(c => c.endsWith("_lang")))
    {
        throw new Error("ItemSparse.csv doesn't start with its string columns, the row layout changed");
    }
    const stringCount = columns.findIndex(c => !c.endsWith("_lang"));

    const snapshot: HotfixItems = { build, region: cache.region, items: {}, classes: {}, deleted: [] };
    for (const rec of cache.records)
    {
        if (rec.table !== TABLE_ITEMSPARSE) continue;
        if (rec.state === RecordState.DELETED)
        {
            snapshot.deleted.push(rec.recordId);
        }
        else if (rec.state === RecordState.VALID)
        {
            const name = readLeadingString(rec.data, nameIndex);
            if (name === undefined) throw new Error(`Hotfix row of item ${rec.recordId} has no name`);
            snapshot.items[rec.recordId] = name;

            const numbers = skipLeadingStrings(rec.data, stringCount);
            if (numbers === undefined || rec.data.length - numbers !== ITEMSPARSE_NUMBERS_LENGTH)
            {
                throw new Error(`Hotfix row of item ${rec.recordId} doesn't have ${ITEMSPARSE_NUMBERS_LENGTH} bytes after its strings, the row layout changed`);
            }
            const mask = rec.data.readInt16LE(numbers + ITEMSPARSE_ALLOWABLE_CLASS_OFFSET);
            if (mask !== EVERY_CLASS) snapshot.classes[rec.recordId] = mask;
        }
    }
    snapshot.deleted.sort((a, b) => a - b);

    // Items that have both an exported and a hotfix row check the offsets of the name and the allowed classes.
    const sparse = readDBCSV<{ ID: number, Display_lang: string, AllowableClass: number }>(cfg.dataDir + "dbc/ItemSparse.csv", "ID");
    let compared = 0;
    let otherClasses = 0;
    for (const id in snapshot.items)
    {
        if (!sparse[id]) continue;
        compared++;
        if (String(sparse[id].Display_lang) !== snapshot.items[id])
        {
            console.warn(`Item ${id}: hotfix name '${snapshot.items[id]}', exported name '${sparse[id].Display_lang}'`);
        }
        const mask = snapshot.classes[id] ?? EVERY_CLASS;
        if (mask !== sparse[id].AllowableClass)
        {
            otherClasses++;
            console.warn(`Item ${id}: hotfix class mask ${mask}, exported class mask ${sparse[id].AllowableClass}`);
        }
    }
    if (otherClasses > compared / 100)
    {
        throw new Error(`${otherClasses} of ${compared} items have other allowed classes than in the export, the row layout changed`);
    }

    const outFile = cfg.dataDir + OUTPUT_FILE;
    writeFileSync(outFile, JSON.stringify(snapshot, null, 4) + "\n");
    const hotfixOnly = Object.keys(snapshot.items).filter(id => !sparse[id]).length;
    console.log(`${outFile}: ${Object.keys(snapshot.items).length} hotfixed items (${hotfixOnly} not in the export, `
        + `${compared} checked against it), ${snapshot.deleted.length} deleted, build ${build}`);

    snapshotSpellTables(cache.records, build, cache.region);
}

main();
