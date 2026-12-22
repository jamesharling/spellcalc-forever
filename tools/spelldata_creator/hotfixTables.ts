import * as fs from "fs";
import { cfg, getBuildInfo } from "./config";
import type { HotfixSpells } from "./HotfixSnapshot";
import { report, reportSection } from "./report";

let hotfixes: HotfixSpells | undefined;
let loaded = false;

/**
 * The spell, talent and item link table rows the Forever client received as server hotfixes
 * (data/forever/hotfixSpells.json, written by HotfixSnapshot). The CSV export doesn't have them, and the game uses
 * them: many class spells have other base points, coefficients, costs, flags and class masks than in the export,
 * talents other ranks and values, and item sets other bonuses.
 */
function getHotfixes()
{
    if (loaded) return hotfixes;
    loaded = true;

    reportSection("Spell hotfixes");
    const file = cfg.dataDir + "hotfixSpells.json";
    if (!fs.existsSync(file))
    {
        report("No hotfixSpells.json (npm run update-hotfixes-forever): spell, talent and item link rows are the exported ones, without the server's hotfixes");
        return undefined;
    }
    hotfixes = JSON.parse(fs.readFileSync(file, "utf8")) as HotfixSpells;
    const counts = Object.entries(hotfixes.tables).map(([name, table]) => `${name} ${table.rows.length}/${table.deleted.length}`);
    report(`hotfixSpells.json (client build ${hotfixes.build}) applied, hotfixed/deleted rows: ${counts.join(", ")}`);
    if (hotfixes.build !== getBuildInfo().version)
    {
        report(`hotfixSpells.json is from client build ${hotfixes.build}, the tables from ${getBuildInfo().version}: rows without a hotfix are the older build's, update both from the same client`);
    }
    return hotfixes;
}

/**
 * Apply the server's hotfixes to a table read from its CSV export, keyed by ID: a valid hotfix row replaces the
 * exported row with its ID or adds one, a deleted row is removed.
 */
export function applyHotfixes<T extends object>(name: string, rows: Map<number, T>)
{
    const table = getHotfixes()?.tables[name];
    if (!table) return;

    const first = rows.values().next().value;
    if (first && Object.keys(first).join() !== table.columns.join())
    {
        throw new Error(`hotfixSpells.json has other ${name} columns than ${name}.csv, update it (npm run update-hotfixes-forever)`);
    }
    for (const values of table.rows)
    {
        const row: { [column: string]: number | string } = {};
        table.columns.forEach((column, i) => row[column] = values[i]);
        rows.set(row.ID as number, row as T);
    }
    for (const id of table.deleted) rows.delete(id);
}
